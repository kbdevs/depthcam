#include <metal_stdlib>
#include <metal_atomic>
using namespace metal;

// ============================================================================
// Point-spread tables: spectral ray tracing through a real lens prescription.
// ============================================================================

constant uint kSurfaceStride = 40;   // floats per surface, see PSFBaker.packSurfaces
constant uint kWaveCount = 8;

struct TraceParams {
    uint surfaceCount;
    uint stopIndex;
    uint gridSize;
    uint binCount;
    uint jobCount;
    uint blades;
    uint seed;
    uint pad0;
    float entrancePupilZ;
    float startZ;
    float sensorZ;
    float openRadius;
    float apothem;
    float bladeRadius;
    float rotation;
    float apodization;
};

struct TraceJob {
    float fieldAngle;
    float objectDistance;   // mm from the entrance pupil; <= 0 means infinity
    float pupilX0;
    float pupilY0;
    float pupilWidth;
    float pupilHeight;
    float referenceY;       // in-focus green image height for this field
    float centerU;          // frame centre along the radial axis, relative to referenceY
    float halfSize;         // frame half width in mm
    float pad0;
    float pad1;
    float pad2;
};

static float hash12(uint3 v) {
    uint h = v.x * 0x8da6b343u ^ v.y * 0xd8163841u ^ v.z * 0xcb1ab31fu;
    h ^= h >> 15; h *= 0x2c1b3c6du; h ^= h >> 12; h *= 0x297a2d39u; h ^= h >> 15;
    return float(h & 0x00ffffffu) / 16777216.0;
}

static float surfaceSag(constant float *s, float h, thread bool &ok) {
    float c = s[1];
    float k = s[2];
    float z = 0.0;
    if (c != 0.0) {
        float arg = 1.0 - (1.0 + k) * c * c * h * h;
        if (arg < 0.0) { ok = false; return 0.0; }
        z = c * h * h / (1.0 + sqrt(arg));
    }
    if (s[4] >= 2.0) {
        float p = h * h * h;
        for (uint i = 0; i < 20; ++i) { z += s[13 + i] * p; p *= h; }
    }
    return z;
}

static float surfaceSlope(constant float *s, float h, thread bool &ok) {
    float c = s[1];
    float k = s[2];
    float slope = 0.0;
    if (c != 0.0) {
        float arg = 1.0 - (1.0 + k) * c * c * h * h;
        if (arg <= 0.0) { ok = false; return 0.0; }
        slope = c * h / sqrt(arg);
    }
    if (s[4] >= 2.0) {
        float p = h * h;
        for (uint i = 0; i < 20; ++i) { slope += float(i + 3) * s[13 + i] * p; p *= h; }
    }
    return slope;
}

static float apertureTransmission(float x, float y, constant TraceParams &p) {
    float r2 = x * x + y * y;
    if (r2 > p.openRadius * p.openRadius) return 0.0;
    if (p.blades >= 3 && p.apothem < p.openRadius - 1e-6) {
        float step = 2.0 * M_PI_F / float(p.blades);
        for (uint i = 0; i < p.blades; ++i) {
            float a = p.rotation + step * float(i);
            float2 n = float2(cos(a), sin(a));
            if (p.bladeRadius <= 0.0) {
                if (dot(float2(x, y), n) > p.apothem) return 0.0;
            } else {
                float2 c = -(p.bladeRadius - p.apothem) * n;
                float2 d = float2(x, y) - c;
                if (dot(d, d) > p.bladeRadius * p.bladeRadius) return 0.0;
            }
        }
    }
    if (p.apodization > 0.0) return exp(-p.apodization * r2 / (p.openRadius * p.openRadius));
    return 1.0;
}

kernel void psfTrace(constant TraceParams &p [[buffer(0)]],
                     constant float *surfaces [[buffer(1)]],
                     constant TraceJob *jobs [[buffer(2)]],
                     constant float *rgbWeights [[buffer(3)]],
                     device atomic_float *histogram [[buffer(4)]],
                     uint3 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.gridSize || gid.y >= p.gridSize || gid.z >= p.jobCount * kWaveCount) return;
    uint jobIndex = gid.z / kWaveCount;
    uint wave = gid.z % kWaveCount;
    constant TraceJob &job = jobs[jobIndex];

    float jx = hash12(uint3(gid.x, gid.y, gid.z ^ p.seed));
    float jy = hash12(uint3(gid.y + 7919u, gid.x + 104729u, gid.z ^ (p.seed * 3u)));
    float px = job.pupilX0 + (float(gid.x) + jx) / float(p.gridSize) * job.pupilWidth;
    float py = job.pupilY0 + (float(gid.y) + jy) / float(p.gridSize) * job.pupilHeight;

    float3 origin;
    float3 dir;
    float3 pupil = float3(px, py, p.entrancePupilZ);
    if (job.objectDistance <= 0.0) {
        dir = float3(0.0, sin(job.fieldAngle), cos(job.fieldAngle));
        origin = pupil + dir * ((p.startZ - pupil.z) / dir.z);
    } else {
        float s = job.objectDistance;
        float3 object = float3(0.0, -s * tan(job.fieldAngle), p.entrancePupilZ - s);
        dir = normalize(pupil - object);
        float t = max((p.startZ - object.z) / dir.z, 0.0);
        origin = object + dir * t;
    }

    float n1 = 1.0;
    float weight = 1.0;
    float absorption = 0.0;
    float3 previous = origin;
    for (uint i = 0; i < p.surfaceCount; ++i) {
        constant float *s = surfaces + i * kSurfaceStride;
        float3 o = float3(origin.x, origin.y, origin.z - s[0]);
        float c = s[1];
        float k1 = 1.0 + s[2];
        float a = c * (dir.x * dir.x + dir.y * dir.y + k1 * dir.z * dir.z);
        float b = c * (o.x * dir.x + o.y * dir.y + k1 * o.z * dir.z) - dir.z;
        float cc = c * (o.x * o.x + o.y * o.y + k1 * o.z * o.z) - 2.0 * o.z;
        float disc = b * b - a * cc;
        if (disc < 0.0) return;
        float denom = -b + sqrt(disc);
        if (abs(denom) < 1e-20) return;
        float t = cc / denom;
        bool ok = true;
        if (s[4] >= 2.0) {
            for (uint it = 0; it < 10; ++it) {
                float3 q = o + dir * t;
                float h = length(q.xy);
                float sag = surfaceSag(s, h, ok);
                float slope = surfaceSlope(s, h, ok);
                if (!ok) return;
                float f = q.z - sag;
                float dh = h > 1e-9 ? dot(q.xy, dir.xy) / h : 0.0;
                float df = dir.z - slope * dh;
                if (abs(df) < 1e-9) return;
                float stepT = f / df;
                t -= stepT;
                if (abs(stepT) < 1e-7) break;
            }
        }
        float3 hit = o + dir * t;
        float h = length(hit.xy);
        float3 world = float3(hit.x, hit.y, hit.z + s[0]);
        // Neutral-density glass (apodization elements) dims rays by their path length in it.
        if (absorption > 0.0) weight *= exp(-absorption * length(world - previous));
        absorption = s[33];
        previous = world;
        if (i == p.stopIndex) {
            float tr = apertureTransmission(hit.x, hit.y, p);
            if (tr <= 0.0) return;
            weight *= tr;
        } else if (h > s[3]) {
            return;
        }
        float slope = surfaceSlope(s, h, ok);
        if (!ok) return;
        float3 normal = h > 1e-9 ? float3(-slope * hit.x / h, -slope * hit.y / h, 1.0) : float3(0.0, 0.0, 1.0);
        normal = normalize(normal);
        if (dot(normal, dir) > 0.0) normal = -normal;
        float n2 = s[5 + wave];
        float ratio = n1 / n2;
        float cosI = -dot(normal, dir);
        float kk = 1.0 - ratio * ratio * (1.0 - cosI * cosI);
        if (kk < 0.0) return;
        dir = normalize(dir * ratio + normal * (ratio * cosI - sqrt(kk)));
        origin = float3(hit.x, hit.y, hit.z + s[0]);
        n1 = n2;
    }
    float t = (p.sensorZ - origin.z) / dir.z;
    float3 sensor = origin + dir * t;
    float u = sensor.y - job.referenceY - job.centerU;
    float v = sensor.x;
    float2 q = float2(u, v) / job.halfSize;
    if (abs(q.x) >= 1.0 || abs(q.y) >= 1.0) return;
    float B = float(p.binCount);
    float2 bin = (q * 0.5 + 0.5) * B - 0.5;
    int2 b0 = int2(floor(bin));
    float2 f = bin - float2(b0);
    float3 rgb = float3(rgbWeights[wave * 3], rgbWeights[wave * 3 + 1], rgbWeights[wave * 3 + 2]) * weight;
    uint base = jobIndex * p.binCount * p.binCount;
    for (int dy = 0; dy < 2; ++dy) {
        for (int dx = 0; dx < 2; ++dx) {
            int2 cell = b0 + int2(dx, dy);
            if (cell.x < 0 || cell.y < 0 || cell.x >= int(p.binCount) || cell.y >= int(p.binCount)) continue;
            float w = (dx == 0 ? 1.0 - f.x : f.x) * (dy == 0 ? 1.0 - f.y : f.y);
            if (w <= 0.0) continue;
            uint index = (base + uint(cell.y) * p.binCount + uint(cell.x)) * 3;
            atomic_fetch_add_explicit(&histogram[index], rgb.r * w, memory_order_relaxed);
            atomic_fetch_add_explicit(&histogram[index + 1], rgb.g * w, memory_order_relaxed);
            atomic_fetch_add_explicit(&histogram[index + 2], rgb.b * w, memory_order_relaxed);
        }
    }
}

// ============================================================================
// Rendering: depth-dependent, field-dependent lens blur with the traced PSFs.
// ============================================================================

constexpr sampler kLinear(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
constexpr sampler kLinearNoMip(coord::normalized, address::clamp_to_edge, filter::linear);

struct RenderUniforms {
    uint workWidth;
    uint workHeight;
    uint depthWidth;
    uint depthHeight;
    uint tilesX;
    uint tilesY;
    uint sampleCount;
    uint fieldCount;
    uint depthCount;
    uint binCount;
    uint spriteCapacity;
    uint tileSize;
    float metricScale;        // metres = metricScale / inverseDepth
    float focusVergence;      // 1 / metres
    float farSpan;            // vergence span behind focus covered by the depth samples
    float nearSpan;           // vergence span in front of focus
    float halfSteps;          // samples on each side of focus
    float mmPerPixel;         // sensor millimetres per working pixel
    float fieldPerPixel;      // normalised field radius per working pixel
    float centerX;            // optical centre, working pixels
    float centerY;
    float depthOriginX;       // working pixel -> depth map pixel: depth = origin + pixel * scale
    float depthOriginY;
    float depthScaleX;
    float depthScaleY;
    float highlightThreshold;
    float highlightGain;
    float maxReach;
    float depthMargin;
    float anamorphic;         // horizontal squeeze of the PSF (1 = spherical lens)
    float pad0;
    float pad1;
};

struct Sprite {
    float x;
    float y;
    float r;
    float g;
    float b;
    float depthIndex;
    float z;
    float front;
};

static float2 fieldFrame(float2 pos, constant RenderUniforms &u, thread float &rho) {
    float2 p = pos - float2(u.centerX, u.centerY);
    float r = length(p);
    rho = r * u.fieldPerPixel;
    return r > 1e-3 ? p / r : float2(1.0, 0.0);
}

// Energy density (per working pixel²) that an emitter at `emitter` with depth index `jf`
// deposits at offset `d` (receiver - emitter).
static float3 psfDensity(texture2d_array<half, access::sample> psf, constant float4 *meta,
                         constant float *fields, float2 emitter, float2 d, float jf,
                         constant RenderUniforms &u) {
    float rho;
    float2 radial = fieldFrame(emitter, u, rho);
    float2 local = float2(dot(d, radial), dot(d, float2(-radial.y, radial.x))) * u.mmPerPixel;
    if (u.anamorphic > 1.0) {
        // An anamorphic lens squeezes the out-of-focus disc horizontally in the frame.
        float2 frame = float2(dot(local, float2(radial.x, -radial.y)), dot(local, float2(radial.y, radial.x)));
        frame.x *= u.anamorphic;
        local = float2(dot(frame, radial), dot(frame, float2(-radial.y, radial.x)));
    }
    uint fc = u.fieldCount;
    uint f0 = 0;
    for (uint i = 0; i + 1 < fc; ++i) { if (rho >= fields[i]) f0 = i; }
    uint f1 = min(f0 + 1, fc - 1);
    float tf = f1 == f0 ? 0.0 : clamp((rho - fields[f0]) / max(fields[f1] - fields[f0], 1e-5), 0.0, 1.0);
    float jc = clamp(jf, 0.0, float(u.depthCount - 1));
    uint j0 = uint(floor(jc));
    uint j1 = min(j0 + 1, u.depthCount - 1);
    float tj = jc - float(j0);
    uint s00 = f0 * u.depthCount + j0, s01 = f0 * u.depthCount + j1;
    uint s10 = f1 * u.depthCount + j0, s11 = f1 * u.depthCount + j1;
    float4 m = mix(mix(meta[s00], meta[s01], tj), mix(meta[s10], meta[s11], tj), tf);
    float2 q = float2(local.x - m.x, local.y) / max(m.y, 1e-6);
    if (abs(q.x) >= 1.0 || abs(q.y) >= 1.0) return float3(0.0);
    float2 uv = q * 0.5 + 0.5;
    float3 a = float3(psf.sample(kLinearNoMip, uv, s00).rgb);
    float3 b = float3(psf.sample(kLinearNoMip, uv, s01).rgb);
    float3 c = float3(psf.sample(kLinearNoMip, uv, s10).rgb);
    float3 e = float3(psf.sample(kLinearNoMip, uv, s11).rgb);
    float3 value = mix(mix(a, b, tj), mix(c, e, tj), tf);
    float B = float(u.binCount);
    float perMM2 = B * B / (4.0 * m.y * m.y);
    float squeeze = max(u.anamorphic, 1.0);
    return value * perMM2 * u.mmPerPixel * u.mmPerPixel * squeeze;
}

[[maybe_unused]] static float depthAt(texture2d<float, access::read> depth, float2 pos, constant RenderUniforms &u) {
    float2 dp = float2(u.depthOriginX, u.depthOriginY) + pos * float2(u.depthScaleX, u.depthScaleY) - 0.5;
    float2 limit = float2(u.depthWidth - 1, u.depthHeight - 1);
    dp = clamp(dp, float2(0.0), limit);
    uint2 lo = uint2(floor(dp));
    uint2 hi = min(lo + 1, uint2(limit));
    float2 f = dp - float2(lo);
    float top = mix(depth.read(lo).r, depth.read(uint2(hi.x, lo.y)).r, f.x);
    float bottom = mix(depth.read(uint2(lo.x, hi.y)).r, depth.read(hi).r, f.x);
    float inverse = mix(top, bottom, f.y);
    return inverse > 1e-6 ? min(u.metricScale / inverse, 60000.0) : 60000.0;
}

static float depthIndexFor(float metres, constant RenderUniforms &u) {
    float v = 1.0 / max(metres, 0.01);
    float dv = v - u.focusVergence;
    float t;
    if (dv <= 0.0) {
        t = -sqrt(clamp(-dv / max(u.farSpan, 1e-6), 0.0, 1.0)) * u.halfSteps;
    } else {
        t = sqrt(clamp(dv / max(u.nearSpan, 1e-6), 0.0, 1.0)) * u.halfSteps;
    }
    return u.halfSteps + t;
}

// Joint bilateral upsampling: the depth map is much coarser than the photo, so each
// working pixel blends nearby depth samples weighted by how closely their colour matches
// its own. Depth edges then follow the photo's edges instead of the coarse grid.
static float guidedDepthAt(texture2d<float, access::read> depth, texture2d<half, access::sample> guide,
                           float2 pos, constant RenderUniforms &u) {
    float2 dp = float2(u.depthOriginX, u.depthOriginY) + pos * float2(u.depthScaleX, u.depthScaleY) - 0.5;
    float2 limit = float2(u.depthWidth - 1, u.depthHeight - 1);
    dp = clamp(dp, float2(0.0), limit);
    float2 size = float2(u.workWidth, u.workHeight);
    float footprint = max(1.0 / max(u.depthScaleX, 1e-6), 1.0);
    float lod = clamp(log2(footprint), 0.0, 6.0);
    float3 own = float3(guide.sample(kLinear, pos / size, level(0.0)).rgb);
    float3 ownLog = log2(max(own, float3(1e-3)) + 0.02);
    int2 base = int2(floor(dp));
    float sum = 0.0, total = 0.0;
    for (int dy = -1; dy <= 2; ++dy) {
        for (int dx = -1; dx <= 2; ++dx) {
            int2 q = clamp(base + int2(dx, dy), int2(0), int2(limit));
            float2 d = float2(q) - dp;
            float spatial = exp(-dot(d, d) / 1.6);
            // Position of this depth sample in working pixels.
            float2 wp = (float2(q) + 0.5 - float2(u.depthOriginX, u.depthOriginY)) / float2(u.depthScaleX, u.depthScaleY);
            float3 c = float3(guide.sample(kLinear, wp / size, level(lod)).rgb);
            float3 diff = log2(max(c, float3(1e-3)) + 0.02) - ownLog;
            float range = exp(-dot(diff, diff) / 0.18);
            float w = spatial * range + 1e-5 * spatial;
            sum += depth.read(uint2(q)).r * w;
            total += w;
        }
    }
    float inverse = sum / max(total, 1e-8);
    return inverse > 1e-6 ? min(u.metricScale / inverse, 60000.0) : 60000.0;
}

// info: x = depth (m), y = depth index, z = reach (px), w = signed blur radius (px, < 0 in front)
kernel void lensPrepare(texture2d<float, access::read> depth [[texture(0)]],
                        texture2d<float, access::write> info [[texture(1)]],
                        texture2d<half, access::sample> guide [[texture(2)]],
                        constant RenderUniforms &u [[buffer(0)]],
                        constant float4 *meta [[buffer(1)]],
                        constant float *fields [[buffer(2)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= u.workWidth || gid.y >= u.workHeight) return;
    float2 pos = float2(gid) + 0.5;
    float z = guidedDepthAt(depth, guide, pos, u);
    float jf = depthIndexFor(z, u);
    float rho;
    fieldFrame(pos, u, rho);
    uint fc = u.fieldCount;
    uint f0 = 0;
    for (uint i = 0; i + 1 < fc; ++i) { if (rho >= fields[i]) f0 = i; }
    uint f1 = min(f0 + 1, fc - 1);
    float tf = f1 == f0 ? 0.0 : clamp((rho - fields[f0]) / max(fields[f1] - fields[f0], 1e-5), 0.0, 1.0);
    float jc = clamp(jf, 0.0, float(u.depthCount - 1));
    uint j0 = uint(floor(jc));
    uint j1 = min(j0 + 1, u.depthCount - 1);
    float tj = jc - float(j0);
    float4 m = mix(mix(meta[f0 * u.depthCount + j0], meta[f0 * u.depthCount + j1], tj),
                   mix(meta[f1 * u.depthCount + j0], meta[f1 * u.depthCount + j1], tj), tf);
    float reach = min(m.z / u.mmPerPixel * max(u.anamorphic, 1.0), u.maxReach);
    float blur = m.w / u.mmPerPixel;
    float signedBlur = jf > u.halfSteps ? -blur : blur;
    info.write(float4(z, jf, reach, signedBlur), gid);
}

kernel void lensTileReach(texture2d<float, access::read> info [[texture(0)]],
                          texture2d<float, access::write> tiles [[texture(1)]],
                          constant RenderUniforms &u [[buffer(0)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= u.tilesX || gid.y >= u.tilesY) return;
    float reach = 0.0;
    uint x0 = gid.x * u.tileSize, y0 = gid.y * u.tileSize;
    for (uint y = y0; y < min(y0 + u.tileSize, u.workHeight); ++y) {
        for (uint x = x0; x < min(x0 + u.tileSize, u.workWidth); ++x) {
            reach = max(reach, info.read(uint2(x, y)).z);
        }
    }
    tiles.write(float4(reach), gid);
}

kernel void lensTileDilate(texture2d<float, access::read> tiles [[texture(0)]],
                           texture2d<float, access::write> dilated [[texture(1)]],
                           constant RenderUniforms &u [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= u.tilesX || gid.y >= u.tilesY) return;
    int window = int(ceil(u.maxReach / float(u.tileSize))) + 1;
    float best = 0.0;
    float ts = float(u.tileSize);
    for (int dy = -window; dy <= window; ++dy) {
        for (int dx = -window; dx <= window; ++dx) {
            int2 t = int2(gid) + int2(dx, dy);
            if (t.x < 0 || t.y < 0 || t.x >= int(u.tilesX) || t.y >= int(u.tilesY)) continue;
            float reach = tiles.read(uint2(t)).r;
            float gap = max(0.0, length(float2(max(abs(dx) - 1, 0), max(abs(dy) - 1, 0))) * ts);
            if (gap <= reach) best = max(best, reach);
        }
    }
    dilated.write(float4(best), gid);
}

// Splits bright, isolated highlights into sprites that stamp the exact lens PSF.
kernel void lensHighlights(texture2d<half, access::sample> hdr [[texture(0)]],
                           texture2d<float, access::read> info [[texture(1)]],
                           texture2d<half, access::write> gatherColor [[texture(2)]],
                           device Sprite *sprites [[buffer(1)]],
                           device atomic_uint *count [[buffer(2)]],
                           constant RenderUniforms &u [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= u.workWidth || gid.y >= u.workHeight) return;
    float2 size = float2(u.workWidth, u.workHeight);
    float2 uv = (float2(gid) + 0.5) / size;
    float3 c = float3(hdr.sample(kLinear, uv, level(0.0)).rgb);
    float4 i = info.read(gid);
    // Blur-weighted colour: sharp pixels barely enter the prefiltered levels, so a focused
    // subject does not bleed into the blurred background around it.
    float weight = clamp(abs(i.w) / 2.0, 0.03, 1.0);
    float peak = max(c.r, max(c.g, c.b));
    float3 local = float3(hdr.sample(kLinear, uv, level(2.0)).rgb);
    float3 near = float3(hdr.sample(kLinear, uv, level(1.0)).rgb);
    float localPeak = max(local.r, max(local.g, local.b));
    float nearPeak = max(near.r, max(near.g, near.b));
    float3 excess = max(c - local, float3(0.0));
    float excessPeak = max(excess.r, max(excess.g, excess.b));
    if (excessPeak > u.highlightThreshold && abs(i.w) > 1.5 && peak > localPeak * 1.5 && peak >= nearPeak * 1.05) {
        uint slot = atomic_fetch_add_explicit(count, 1u, memory_order_relaxed);
        if (slot < u.spriteCapacity) {
            float3 kept = c - excess;
            Sprite s;
            s.x = float(gid.x) + 0.5;
            s.y = float(gid.y) + 0.5;
            s.r = excess.r; s.g = excess.g; s.b = excess.b;
            s.depthIndex = i.y;
            s.z = i.x;
            s.front = i.w < 0.0 ? 1.0 : 0.0;
            sprites[slot] = s;
            gatherColor.write(half4(half3(kept * weight), half(weight)), gid);
            return;
        }
    }
    gatherColor.write(half4(half3(c * weight), half(weight)), gid);
}

kernel void lensGather(texture2d<half, access::sample> color [[texture(0)]],
                       texture2d<float, access::read> info [[texture(1)]],
                       texture2d<float, access::read> tiles [[texture(2)]],
                       texture2d_array<half, access::sample> psf [[texture(3)]],
                       texture2d<half, access::write> outColor [[texture(4)]],
                       texture2d<half, access::write> outFront [[texture(5)]],
                       constant RenderUniforms &u [[buffer(0)]],
                       constant float4 *meta [[buffer(1)]],
                       constant float *fields [[buffer(2)]],
                       uint2 gid [[thread_position_in_grid]]) {
    // outColor: this pixel's own layer (its depth and behind). outFront: light spilled over it by
    // blurred things in front, premultiplied, with their coverage in alpha.
    if (gid.x >= u.workWidth || gid.y >= u.workHeight) return;
    float2 size = float2(u.workWidth, u.workHeight);
    float2 pos = float2(gid) + 0.5;
    float4 ci = info.read(gid);
    float R = tiles.read(gid / u.tileSize).r;
    float4 centerSample = float4(color.sample(kLinear, pos / size, level(0.0)));
    float3 center = centerSample.rgb / max(centerSample.a, 1e-4);
    if (R < 0.75) {
        outColor.write(half4(half3(center), 1.0h), gid);
        outFront.write(half4(0.0h), gid);
        return;
    }
    float zx = ci.x;
    float blurX = abs(ci.w);
    float own = min(1.0, 1.0 / (M_PI_F * max(blurX * blurX, 1e-4)));
    float3 bgSum = center * own;
    float3 bgW = float3(own);
    float3 fgSum = 0.0;
    float3 fgW = 0.0;
    uint N = u.sampleCount;
    float rotation = hash12(uint3(gid, 17u)) * 2.0 * M_PI_F;
    // The reach R covers the widest blur nearby, which can be far wider than this pixel's own.
    // Sample the pixel's own blur disc densely and the rest of the reach separately, so a lightly
    // blurred pixel beside a very blurred one still gets enough samples of its own and does not
    // flicker between sharp and soft from one pixel to the next.
    float inner = min(R, blurX + 1.5);
    uint innerCount = inner >= R - 0.5 ? N : max(N / 3u, 8u);
    uint outerCount = N - innerCount;
    // Sharper things just behind this pixel, inside its own blur. A real lens sees past the soft
    // edge of a blurred object to what is behind it; the photo only shows the object there, so
    // the nearby background stands in for the hidden part.
    float3 fillSum = 0.0;
    float fillCount = 0.0;
    for (uint ring = 0; ring < 2; ++ring) {
        uint count = ring == 0 ? innerCount : outerCount;
        if (count == 0) continue;
        float r0 = ring == 0 ? 0.0 : inner;
        float r1 = ring == 0 ? inner : R;
        float area = M_PI_F * (r1 * r1 - r0 * r0) / float(count);
        float lod = clamp(log2(max(1.0, sqrt(area) * 0.55)), 0.0, 5.0);
        for (uint i = 0; i < count; ++i) {
            float rr = sqrt(r0 * r0 + (r1 * r1 - r0 * r0) * (float(i) + 0.5) / float(count));
            float a = float(i) * 2.39996323 + rotation + float(ring) * 1.3;
            float2 d = rr * float2(cos(a), sin(a));
            float2 ypos = pos + d;
            if (ypos.x < 0.0 || ypos.y < 0.0 || ypos.x >= size.x || ypos.y >= size.y) continue;
            float4 yi = info.read(uint2(ypos));
            float zy = yi.x;
            if (yi.z < rr - 0.75) {
                if (zy > zx * (1.0 + u.depthMargin) && rr <= blurX + 0.5) {
                    float4 cs = float4(color.sample(kLinear, ypos / size, level(lod)));
                    fillSum += cs.rgb / max(cs.a, 1e-4);
                    fillCount += 1.0;
                }
                continue;
            }
            float3 K = psfDensity(psf, meta, fields, ypos, -d, yi.y, u);
            if (K.r + K.g + K.b <= 0.0) continue;
            float3 w = K * area;
            float4 cs = float4(color.sample(kLinear, ypos / size, level(lod)));
            float3 c = cs.rgb / max(cs.a, 1e-4);
            if (zy < zx * (1.0 - u.depthMargin)) {
                fgSum += c * w;
                fgW += w;
            } else if (zy > zx * (1.0 + u.depthMargin) && rr > blurX + 1.0) {
                continue;
            } else {
                bgSum += c * w;
                bgW += w;
            }
        }
    }
    float alpha = clamp((fgW.r + fgW.g + fgW.b) / 3.0, 0.0, 1.0);
    // Light that reaches this pixel from its own layer and from in front adds up to about 1 deep
    // inside an object and to about half at its edge. Near a blurred edge, the shortfall is light
    // from the sharper background showing through.
    float covered = (bgW.r + bgW.g + bgW.b) / 3.0 + alpha;
    if (fillCount > 0.0 && covered < 1.0) {
        float missing = 1.0 - covered;
        bgSum += fillSum / fillCount * missing;
        bgW += missing;
    }
    float3 bg = bgSum / max(bgW, float3(1e-6));
    float3 fg = fgSum / max(fgW, float3(1e-6));
    outColor.write(half4(half3(bg), 1.0h), gid);
    outFront.write(half4(half3(fg * alpha), half(alpha)), gid);
}

struct SpriteVertex {
    float4 position [[position]];
    float2 pixel;
    uint sprite [[flat]];
};

vertex SpriteVertex spriteVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                 device const Sprite *sprites [[buffer(1)]],
                                 constant RenderUniforms &u [[buffer(0)]],
                                 texture2d<float, access::read> info [[texture(0)]]) {
    Sprite s = sprites[iid];
    float reach = info.read(uint2(s.x, s.y)).z + 1.5;
    float2 corner = float2((vid & 1u) ? 1.0 : -1.0, (vid & 2u) ? 1.0 : -1.0);
    float2 pixel = float2(s.x, s.y) + corner * reach;
    float2 ndc = pixel / float2(u.workWidth, u.workHeight) * 2.0 - 1.0;
    SpriteVertex out;
    out.position = float4(ndc.x, -ndc.y, 0.0, 1.0);
    out.pixel = pixel;
    out.sprite = iid;
    return out;
}

struct SpriteOut {
    half4 background [[color(0)]];
    half4 foreground [[color(1)]];
};

fragment SpriteOut spriteFragment(SpriteVertex in [[stage_in]],
                                  device const Sprite *sprites [[buffer(1)]],
                                  constant RenderUniforms &u [[buffer(0)]],
                                  constant float4 *meta [[buffer(2)]],
                                  constant float *fields [[buffer(3)]],
                                  texture2d<float, access::read> info [[texture(0)]],
                                  texture2d_array<half, access::sample> psf [[texture(1)]]) {
    Sprite s = sprites[in.sprite];
    float2 receiver = floor(in.pixel) + 0.5;
    float2 d = receiver - float2(s.x, s.y);
    SpriteOut out;
    out.background = half4(0.0h);
    out.foreground = half4(0.0h);
    uint2 rp = uint2(clamp(receiver, float2(0.0), float2(u.workWidth - 1, u.workHeight - 1)));
    float4 ri = info.read(rp);
    if (s.z > ri.x * (1.0 + u.depthMargin) && length(d) > abs(ri.w) + 1.0) discard_fragment();
    float3 K = psfDensity(psf, meta, fields, float2(s.x, s.y), d, s.depthIndex, u);
    if (K.r + K.g + K.b <= 0.0) discard_fragment();
    half4 value = half4(half3(K * float3(s.r, s.g, s.b)), 0.0h);
    if (s.front > 0.5) out.foreground = value; else out.background = value;
    return out;
}

kernel void lensCombine(texture2d<half, access::read> gathered [[texture(0)]],
                        texture2d<half, access::read> front [[texture(1)]],
                        texture2d<half, access::read> spriteBackground [[texture(2)]],
                        texture2d<half, access::read> spriteForeground [[texture(3)]],
                        texture2d<half, access::write> output [[texture(4)]],
                        texture2d<float, access::read> info [[texture(5)]],
                        texture2d<half, access::write> frontOut [[texture(6)]],
                        constant RenderUniforms &u [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    // output: the whole blurred picture (own layer, spill in front, highlight sprites), alpha =
    // spill coverage. frontOut: the spill alone, premultiplied, for pixels that stay sharp.
    if (gid.x >= u.workWidth || gid.y >= u.workHeight) return;
    float3 g = float3(gathered.read(gid).rgb);
    float blur = abs(info.read(gid).w);
    if (blur > 3.0) {
        // Smooth sampling noise among neighbours with a similar amount of blur.
        float3 sum = g * 4.0;
        float total = 4.0;
        for (int dy = -1; dy <= 1; ++dy) {
            for (int dx = -1; dx <= 1; ++dx) {
                if (dx == 0 && dy == 0) continue;
                int2 p = clamp(int2(gid) + int2(dx, dy), int2(0), int2(u.workWidth - 1, u.workHeight - 1));
                float other = abs(info.read(uint2(p)).w);
                if (abs(other - blur) > 0.3 * blur) continue;
                float w = (dx == 0 || dy == 0) ? 2.0 : 1.0;
                sum += float3(gathered.read(uint2(p)).rgb) * w;
                total += w;
            }
        }
        g = sum / total;
    }
    // Light spilled by blurred things in front is itself out of focus, so it is smooth; a 5x5
    // tent averages away the sampling noise that otherwise shows as dots along depth edges.
    float4 f = 0.0;
    float fw = 0.0;
    for (int dy = -2; dy <= 2; ++dy) {
        for (int dx = -2; dx <= 2; ++dx) {
            int2 p = clamp(int2(gid) + int2(dx, dy), int2(0), int2(u.workWidth - 1, u.workHeight - 1));
            float w = float((3 - abs(dx)) * (3 - abs(dy)));
            f += float4(front.read(uint2(p))) * w;
            fw += w;
        }
    }
    f /= fw;
    float a = clamp(f.a, 0.0, 1.0);
    float3 bg = float3(spriteBackground.read(gid).rgb);
    float3 fg = f.rgb + float3(spriteForeground.read(gid).rgb);
    output.write(half4(half3(g * (1.0 - a) + (1.0 - a) * bg + fg), half(a)), gid);
    frontOut.write(half4(half3(fg), half(a)), gid);
}

// Separable Gaussian for the in-focus glow layer.
kernel void lensGlow(texture2d<half, access::read> input [[texture(0)]],
                     texture2d<half, access::write> output [[texture(1)]],
                     constant float &sigma [[buffer(0)]],
                     constant uint &horizontal [[buffer(1)]],
                     uint2 gid [[thread_position_in_grid]]) {
    uint w = input.get_width(), h = input.get_height();
    if (gid.x >= w || gid.y >= h) return;
    int reach = int(ceil(sigma * 3.0));
    float3 sum = 0.0;
    float total = 0.0;
    for (int i = -reach; i <= reach; ++i) {
        int2 p = int2(gid) + (horizontal != 0 ? int2(i, 0) : int2(0, i));
        p = clamp(p, int2(0), int2(w - 1, h - 1));
        float wgt = exp(-0.5 * float(i * i) / max(sigma * sigma, 1e-4));
        sum += float3(input.read(uint2(p)).rgb) * wgt;
        total += wgt;
    }
    output.write(half4(half3(sum / total), 1.0h), gid);
}

// Guesses the light a clipped highlight really had, so bokeh from it stays bright.
static float3 liftHighlights(float3 c, float gain) {
    float peak = max(c.r, max(c.g, c.b));
    float s = smoothstep(0.78, 1.0, peak);
    return c * (1.0 + gain * s * s * s);
}

// Builds the HDR working image: sRGB decode and highlight expansion.
kernel void lensExpand(texture2d<half, access::sample> source [[texture(0)]],
                       texture2d<half, access::write> output [[texture(1)]],
                       constant RenderUniforms &u [[buffer(0)]],
                       constant float4 &region [[buffer(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= u.workWidth || gid.y >= u.workHeight) return;
    // Average expanded samples over the pixel's footprint so small highlights keep their
    // energy when the photo is reduced to the working resolution.
    float2 cell = region.zw / float2(u.workWidth, u.workHeight);
    float2 origin = region.xy + float2(gid) * cell;
    float2 texel = 1.0 / float2(source.get_width(), source.get_height());
    int taps = int(clamp(ceil(cell.x / texel.x), 1.0, 4.0));
    float3 sum = 0.0;
    for (int ty = 0; ty < taps; ++ty) {
        for (int tx = 0; tx < taps; ++tx) {
            float2 uv = origin + (float2(tx, ty) + 0.5) / float(taps) * cell;
            sum += liftHighlights(float3(source.sample(kLinearNoMip, uv).rgb), u.highlightGain);
        }
    }
    output.write(half4(half3(sum / float(taps * taps)), 1.0h), gid);
}

struct CompositeUniforms {
    uint outWidth;
    uint outHeight;
    uint lutSize;
    uint pad0;
    float outCenterX;
    float outCenterY;
    float outHalfDiagonal;
    float fieldScale;           // field radius (normalised) at the output corner
    float sourceCenterX;        // crop centre, normalised source coordinates
    float sourceCenterY;
    float sourcePerOutputX;     // normalised source units per output pixel
    float sourcePerOutputY;
    float workOriginX;          // working image region in normalised source coordinates
    float workOriginY;
    float workSizeX;
    float workSizeY;
    float workPixelsPerOutput;  // working pixels per output pixel
    float glare;
    float glareLevel;
    float lutMaxField;
    float glowStrength;
    float highlightGain;
    float pad1;
    float pad2;
};

static float3 compressHighlights(float3 c, float gain) {
    // Inverse of lensExpand's highlight expansion, so focused areas keep their tone.
    float peak = max(c.r, max(c.g, c.b));
    if (peak <= 0.78) return c;
    float lo = 0.78, hi = 1.0;
    float target = peak;
    float maxValue = 1.0 + gain;
    if (target >= maxValue) return c / peak;
    for (int i = 0; i < 18; ++i) {
        float mid = 0.5 * (lo + hi);
        float s = smoothstep(0.78, 1.0, mid);
        float e = mid * (1.0 + gain * s * s * s);
        if (e > target) hi = mid; else lo = mid;
    }
    return c * (0.5 * (lo + hi) / peak);
}

static float srgbEncode(float v) {
    v = clamp(v, 0.0, 1.0);
    return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1.0 / 2.4) - 0.055;
}

// MARK: - Film presets

struct FilmUniforms {
    uint mode;                // 0: the photo as the iPhone made it; 1: developed, with a film preset
    uint lutSize;             // edge of the colour table; 0 when the preset has none
    uint mono;                // black-and-white film: grain without colour
    uint seed;
    float strength;           // how much of the preset's colour and effects to apply
    float grain;              // 0...1
    float grainCell;          // grain clump size in output pixels
    float halation;           // 0...1, red glow around bright lights
    float bloom;              // 0...1, soft glow of highlights
    float vignette;           // 0...1, darker corners
    float contrastShadows;    // tone curve slope below middle grey, in stops per stop
    float contrastHighlights; // tone curve slope above middle grey
    float saturation;
    float knee;               // stops above middle grey where highlights start to roll off
    float grainOffsetX;       // the output's top-left corner in the whole frame, in output pixels
    float grainOffsetY;
};

constexpr sampler kLut(coord::normalized, address::clamp_to_edge, filter::linear);

// Develops scene light into a picture: saturation, a contrast curve around middle grey, and a
// soft shoulder that rolls highlights off into white the way film does instead of clipping.
static float3 filmTone(float3 c, constant FilmUniforms &f) {
    const float3 lw = float3(0.2126, 0.7152, 0.0722);
    float luma = dot(c, lw);
    c = luma + (c - luma) * f.saturation;
    // Colours outside the output gamut fade toward grey rather than clipping one channel.
    float low = min(c.r, min(c.g, c.b));
    if (low < 0.0) {
        float l = max(luma, 1e-5);
        c = l + (c - l) * (l / max(l - low, 1e-5));
    }
    const float white = 2.4739312; // log2(1 / 0.18): display white, in stops above middle grey
    float knee = min(f.knee, white - 0.25);
    float3 result;
    for (int i = 0; i < 3; ++i) {
        float x = log2(max(c[i], 1e-6) / 0.18);
        x *= x < 0.0 ? f.contrastShadows : f.contrastHighlights;
        if (x > knee) x = knee + (white - knee) * precise::tanh((x - knee) / (white - knee));
        result[i] = 0.18 * exp2(x);
    }
    return result;
}

// MARK: Film grain
//
// Colour film records each colour in its own layer of silver halide crystals. A crystal that
// catches enough light develops, and the developer forms a soft cloud of dye around it (cyan in
// the red-sensitive layer, magenta in the green, yellow in the blue); the silver is then bleached
// away. So each colour channel gets its own grain, set by how much light its own layer received:
// - The largest crystals are the most sensitive, so dim light develops a few large clouds, and
//   brighter light adds more, smaller ones that overlap into a finer, denser texture.
// - The clouds add density to the negative, which is the same as more exposure, so the
//   development curve decides how they show: hardly at all in deep shadow, most in the midtones,
//   rolled off in the highlights.
// Black-and-white film is a single layer of silver grains, so its grain has no colour.
//
// The clouds are worked out once, into a grain plate: a tile of dye at twelve developed shares,
// from none of the crystals to all of them, with mipmaps so a small output averages the clouds
// under each pixel the way a scan does. Each pixel then reads the plate at its own share.

constant float kCrystalsPerCell = 2.0;   // mean crystals per grain cell in the plate; each layer reads it twice
constant float kCloudSpread = 0.38;      // an average dye cloud's Gaussian spread, in cells
constant float kLargestCrystal = 1.3;    // size of the most sensitive crystals, relative to average
constant float kSmallestCrystal = 0.7;   // and of the least sensitive
constant float kCloudJitter = 0.15;      // random variation in cloud size, either way
constant float kGrainStops = 0.63;       // grain at full strength: exposure shift per standard deviation
constant uint kGrainPlateCells = 192;    // the plate repeats every this many grain cells
constant uint kGrainTexels = 4;          // plate texels per grain cell
constant uint kGrainLevels = 12;         // developed shares 0, 1/11, ... 1
constant float kGrainStore = 8.0;        // the plate holds grain / 8, to fit signed 8-bit texels

static uint grainHash(uint x, uint y, uint s) {
    uint h = (x * 0x8da6b343u) ^ (y * 0xd8163841u) ^ (s * 0xcb1ab31fu);
    h ^= h >> 15; h *= 0x2c1b3c6du;
    h ^= h >> 12; h *= 0x297a2d39u;
    h ^= h >> 15;
    return h;
}

// The number of crystals in one grain cell. A Poisson count keeps them scattered at random,
// with no trace of the grid.
static uint crystalCount(uint h) {
    float u = float(h >> 8) * (1.0 / 16777216.0);
    float p = exp(-kCrystalsPerCell), cdf = p;
    uint n = 0;
    while (u > cdf && n < 15u) {
        n += 1;
        p *= kCrystalsPerCell / float(n);
        cdf += p;
    }
    return n;
}

// Average dye per unit area once the crystals needing no more than `share` of the light have
// developed. Each cloud holds 1.5 pi sigma^2 of dye (the area under its profile).
static float meanDye(float share) {
    float l = kLargestCrystal, s = kSmallestCrystal;
    float sizeThere = l - (l - s) * share;
    float sizeSquared = (l * l * l - sizeThere * sizeThere * sizeThere) / (3.0 * (l - s));
    float jitterSquared = 1.0 + kCloudJitter * kCloudJitter / 3.0;
    return kCrystalsPerCell * 1.5 * M_PI_F * kCloudSpread * kCloudSpread * jitterSquared * sizeSquared;
}

// Builds the grain plate. Each texel holds, for every developed share, the dye from the crystals
// that have developed by then, less its average, in standard deviations at middle grey.
kernel void grainPlate(texture2d_array<half, access::write> plate [[texture(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    const uint size = kGrainPlateCells * kGrainTexels;
    if (gid.x >= size || gid.y >= size) return;
    float2 q = (float2(gid) + 0.5) / float(kGrainTexels);
    // Each cloud is (1 - r^2 / 6 sigma^2)^3: close to a Gaussian, but it ends at 2.45 sigma.
    float reach = 2.45 * kCloudSpread * kLargestCrystal * (1.0 + kCloudJitter);
    int2 lo = int2(floor(q - reach)), hi = int2(floor(q + reach));
    float dye[kGrainLevels];
    for (uint k = 0; k < kGrainLevels; ++k) dye[k] = 0.0;
    for (int cy = lo.y; cy <= hi.y; ++cy) {
        for (int cx = lo.x; cx <= hi.x; ++cx) {
            // Cells wrap around, so the plate tiles without a seam.
            uint h = grainHash(uint(cx + int(kGrainPlateCells)) % kGrainPlateCells,
                               uint(cy + int(kGrainPlateCells)) % kGrainPlateCells, 7u);
            uint count = crystalCount(h);
            for (uint i = 0; i < count; ++i) {
                uint r = grainHash(h, i, 0x9e3779b9u);
                float threshold = (float(r & 0xffu) + 0.5) * (1.0 / 256.0);
                float2 at = float2(cx, cy) + (float2((r >> 8) & 0x3ffu, (r >> 18) & 0x3ffu) + 0.5) * (1.0 / 1024.0);
                float jitter = 1.0 + kCloudJitter * ((float(r >> 28) + 0.5) * 0.125 - 1.0);
                float sigma = kCloudSpread * (kLargestCrystal - (kLargestCrystal - kSmallestCrystal) * threshold) * jitter;
                float2 d = q - at;
                float x = 1.0 - dot(d, d) / (6.0 * sigma * sigma);
                if (x <= 0.0) continue;
                // It develops once the share reaches its threshold, so it counts from that level up.
                uint first = min(uint(ceil(threshold * float(kGrainLevels - 1))), kGrainLevels - 1);
                dye[first] += x * x * x;
            }
        }
    }
    // Shot noise: the variance is 4/7 of the mean for this cloud profile.
    float scale = rsqrt(0.5714 * meanDye(0.45)) / kGrainStore;
    float total = 0.0;
    for (uint k = 0; k < kGrainLevels; ++k) {
        total += dye[k];
        float share = float(k) / float(kGrainLevels - 1);
        plate.write(half4(half((total - meanDye(share)) * scale)), gid, k);
    }
}

constexpr sampler kGrainSampler(coord::normalized, address::repeat, filter::linear, mip_filter::linear);

// One read of the plate at grain-cell position q, turned by `look.xy` (cosine, sine), with clouds
// `look.z` times their plate size and shifted by `look.w`, at the developed share `developed` (in
// plate levels). The mip level averages the clouds under the output pixel.
static float plateGrain(texture2d_array<half, access::sample> plate, float2 q, float developed,
                        float cellPixels, float4 look) {
    float2 turned = float2(dot(q, look.xy), dot(q, float2(-look.y, look.x)));
    float2 uv = turned / (look.z * float(kGrainPlateCells)) + look.w;
    // Half a level sharper than the pixel's size: trilinear reads blur a little more than the
    // pixel's own area, and this keeps the preview's grain matching a scaled-down export.
    float lod = log2(float(kGrainTexels) / (cellPixels * look.z)) - 0.5;
    float k = min(floor(developed), float(kGrainLevels - 2));
    float a = plate.sample(kGrainSampler, uv, uint(k), level(lod)).r;
    float b = plate.sample(kGrainSampler, uv, uint(k) + 1, level(lod)).r;
    return mix(a, b, developed - k);
}

// One layer's grain, in standard deviations at middle grey. Two reads of the plate, turned and
// scaled differently, keep the pattern from ever visibly repeating; together they hold the
// layer's crystals. Between two plate levels the next crystals fade in as the light grows.
static float layerGrain(texture2d_array<half, access::sample> plate, float2 q, float stops,
                        float cellPixels, float4 lookA, float4 lookB) {
    // The share of the layer's crystals that develop: an S curve across the film's latitude,
    // centred half a stop over middle grey.
    float share = 1.0 / (1.0 + exp2(-(stops - 0.5) / 1.6));
    float developed = share * float(kGrainLevels - 1);
    float sum = plateGrain(plate, q, developed, cellPixels, lookA) + plateGrain(plate, q, developed, cellPixels, lookB);
    return sum * (kGrainStore * M_SQRT1_2_F);
}

// How much of the negative's grain a print shows: the paper flattens it in the highlights.
static float printShows(float stops) {
    return 1.0 / (1.0 + exp2((stops - 0.5) / 0.9));
}

// Grain on the light that reaches the film, before it is developed.
static float3 filmGrain(float3 light, uint2 gid, constant FilmUniforms &f,
                        texture2d_array<half, access::sample> plate) {
    float cell = max(f.grainCell, 0.6);
    float2 q = (float2(gid) + 0.5 + float2(f.grainOffsetX, f.grainOffsetY)) / cell;
    float amount = f.grain * f.strength * kGrainStops;
    if (f.mono != 0u) {
        float stops = log2(max(dot(light, float3(0.2126, 0.7152, 0.0722)), 1e-6) / 0.18);
        float g = layerGrain(plate, q, stops, cell, float4(0.62, 0.78, 0.85, 0.13), float4(-0.91, 0.41, 0.96, 0.58));
        return light * exp2(amount * printShows(stops) * g);
    }
    // The red-sensitive layer forms cyan dye, the green magenta and the blue yellow. The blue
    // layer's crystals are the largest and the green's the finest.
    float3 stops = log2(max(light, float3(1e-6)) / 0.18);
    float3 g = float3(layerGrain(plate, q, stops.r, cell, float4(0.83, 0.56, 1.1, 0.71), float4(-0.67, 0.74, 1.24, 0.29)),
                      layerGrain(plate, q, stops.g, cell, float4(1.0, 0.0, 1.0, 0.0), float4(0.36, -0.93, 1.13, 0.47)),
                      layerGrain(plate, q, stops.b, cell, float4(-0.65, -0.76, 1.3, 0.83), float4(0.47, 0.88, 1.47, 0.37)));
    // Each dye also absorbs some of the other colours: cyan some green, magenta a lot of blue.
    float3 shift = float3(dot(g, float3(1.0, 0.08, 0.0)),
                          dot(g, float3(0.3, 1.0, 0.1)),
                          dot(g, float3(0.1, 0.45, 1.0)));
    // Scans and prints soften the colour speckle between the layers; keep 70% of it.
    float common = dot(shift, float3(0.2126, 0.7152, 0.0722));
    shift = common + 0.7 * (shift - common);
    float3 shows = float3(printShows(stops.r), printShows(stops.g), printShows(stops.b));
    return light * exp2(amount * shift * shows);
}

static float3 filmFinish(float3 light, float2 p, uint2 gid, float2 uvG,
                         constant CompositeUniforms &c, constant FilmUniforms &f,
                         texture2d<half, access::sample> bloomLayer,
                         texture2d<half, access::sample> halationLayer,
                         texture3d<half, access::sample> lut,
                         texture2d_array<half, access::sample> grainPlate) {
    const float3 lw = float3(0.2126, 0.7152, 0.0722);
    float s = f.strength;
    // Effects that happen to light, before it is developed: diffusion bloom, halation from the
    // film base, and darker corners.
    if (f.bloom > 0.0) {
        light += float3(bloomLayer.sample(kLinearNoMip, uvG).rgb) * (f.bloom * s * 0.7);
    }
    if (f.halation > 0.0) {
        float h = dot(float3(halationLayer.sample(kLinearNoMip, uvG).rgb), lw);
        light += float3(1.0, 0.3, 0.07) * h * (f.halation * s * 1.8);
    }
    if (f.vignette > 0.0) {
        float r = length(p) / c.outHalfDiagonal;
        float v = smoothstep(0.2, 1.05, r);
        light *= 1.0 - f.vignette * s * 0.85 * v * v;
    }
    // The film's own grain, then development and the film's colour.
    if (f.grain > 0.0 && s > 0.0) light = filmGrain(light, gid, f, grainPlate);
    float3 shown = filmTone(light, f);
    float3 encoded = float3(srgbEncode(shown.r), srgbEncode(shown.g), srgbEncode(shown.b));
    if (f.lutSize > 1u) {
        float n = float(f.lutSize);
        float3 coord = clamp(encoded, 0.0, 1.0) * ((n - 1.0) / n) + 0.5 / n;
        encoded = mix(encoded, float3(lut.sample(kLut, coord).rgb), s);
    }
    return clamp(encoded, 0.0, 1.0);
}

struct BrightUniforms {
    float highlightGain;   // the renderer's highlight guess to take back out, 0 for HDR light
    float bloomLow;        // luminance where bloom starts and reaches full strength
    float bloomHigh;
    float halationLow;
    float halationHigh;
    float pad0;
    float pad1;
    float pad2;
};

// The bright parts of the picture at quarter resolution, as sources for bloom and halation.
kernel void filmBright(texture2d<half, access::sample> image [[texture(0)]],
                       texture2d<half, access::write> bloomOut [[texture(1)]],
                       texture2d<half, access::write> halationOut [[texture(2)]],
                       constant BrightUniforms &b [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    uint w = bloomOut.get_width(), h = bloomOut.get_height();
    if (gid.x >= w || gid.y >= h) return;
    float2 size = float2(w, h);
    float3 sum = 0.0;
    for (int dy = 0; dy < 2; ++dy) {
        for (int dx = 0; dx < 2; ++dx) {
            float2 uv = (float2(gid) + (float2(dx, dy) + 0.5) * 0.5) / size;
            sum += float3(image.sample(kLinearNoMip, uv).rgb);
        }
    }
    float3 c = max(sum * 0.25, float3(0.0));
    if (b.highlightGain > 0.0) c = compressHighlights(c, b.highlightGain);
    float y = dot(c, float3(0.2126, 0.7152, 0.0722));
    // A diffusion filter spreads a little of all the light and much more of the highlights.
    bloomOut.write(half4(half3(c * (0.04 + smoothstep(b.bloomLow, b.bloomHigh, y))), 1.0h), gid);
    halationOut.write(half4(half3(c * smoothstep(b.halationLow, b.halationHigh, y)), 1.0h), gid);
}

kernel void lensComposite(texture2d<half, access::sample> sharp [[texture(0)]],
                          texture2d<half, access::sample> blurred [[texture(1)]],
                          texture2d<float, access::sample> info [[texture(2)]],
                          texture2d<half, access::sample> glow [[texture(3)]],
                          texture2d<half, access::write> output [[texture(4)]],
                          texture2d<half, access::sample> guide [[texture(5)]],
                          texture2d<half, access::sample> front [[texture(6)]],
                          texture2d<half, access::sample> bloomLayer [[texture(7)]],
                          texture2d<half, access::sample> halationLayer [[texture(8)]],
                          texture3d<half, access::sample> filmLut [[texture(9)]],
                          texture2d_array<half, access::sample> grainPlate [[texture(10)]],
                          constant CompositeUniforms &c [[buffer(0)]],
                          constant float4 *lut [[buffer(1)]],
                          constant FilmUniforms &film [[buffer(2)]],
                          uint2 gid [[thread_position_in_grid]]) {
    // guide: the photo at working resolution. front: blurred light from things in front.
    if (gid.x >= c.outWidth || gid.y >= c.outHeight) return;
    float2 p = float2(gid) + 0.5 - float2(c.outCenterX, c.outCenterY);
    float rho = length(p) / c.outHalfDiagonal * c.fieldScale;
    float lu = clamp(rho / c.lutMaxField, 0.0, 1.0) * float(c.lutSize - 1);
    uint l0 = uint(floor(lu));
    uint l1 = min(l0 + 1, c.lutSize - 1);
    float lf = lu - float(l0);
    float4 ratios = mix(lut[l0], lut[l1], lf);
    float4 glowRow = mix(lut[c.lutSize + l0], lut[c.lutSize + l1], lf);
    float3 result;
    float2 sourcePerOut = float2(c.sourcePerOutputX, c.sourcePerOutputY);
    float2 workOrigin = float2(c.workOriginX, c.workOriginY);
    float2 workSize = float2(c.workSizeX, c.workSizeY);
    float3 sharpRGB, blurRGB, glowRGB;
    float2 uvG;
    for (int ch = 0; ch < 3; ++ch) {
        float ratio = ch == 0 ? ratios.r : (ch == 1 ? ratios.g : ratios.b);
        float2 suv = float2(c.sourceCenterX, c.sourceCenterY) + p * ratio * sourcePerOut;
        float2 wuv = (suv - workOrigin) / workSize;
        if (ch == 1) uvG = wuv;
        // The traced PSFs already carry lateral colour for blurred areas, so the blurred
        // and glow layers use the green mapping; only the sharp layer is split by channel.
        float2 greenUV = (float2(c.sourceCenterX, c.sourceCenterY) + p * ratios.g * sourcePerOut - workOrigin) / workSize;
        float4 s = float4(sharp.sample(kLinearNoMip, suv));
        float4 b = float4(blurred.sample(kLinearNoMip, greenUV));
        float4 g = float4(glow.sample(kLinearNoMip, greenUV));
        sharpRGB[ch] = s[ch];
        blurRGB[ch] = b[ch];
        glowRGB[ch] = g[ch];
    }
    // The blur is worked out at a lower resolution than the output. Where something sharp meets
    // something blurred, decide which side each output pixel is on from how closely its colour
    // matches the nearest working pixels on each side (joint bilateral upsampling), so the
    // boundary follows the photo's own edges pixel for pixel instead of the working grid. The
    // blurred colour itself comes only from blurred working pixels, by distance alone, so it stays
    // smooth and the sharp side's colour does not leak into it as a halo.
    float2 workPixels = float2(guide.get_width(), guide.get_height());
    float2 wp = uvG * workPixels - 0.5;
    int2 base = int2(floor(wp));
    int2 limit = int2(workPixels) - 1;
    float3 ownLog = log2(max(sharpRGB, float3(1e-3)) + 0.02);
    float sideSum = 0.0, sideWeight = 0.0;
    float3 blurSum = 0.0;
    float blurWeight = 0.0;
    for (int dy = -1; dy <= 2; ++dy) {
        for (int dx = -1; dx <= 2; ++dx) {
            int2 q = clamp(base + int2(dx, dy), int2(0), limit);
            float2 d = float2(base + int2(dx, dy)) - wp;
            float spatial = exp(-dot(d, d) / 0.9);
            float3 gc = min(float3(guide.read(uint2(q)).rgb), float3(1.0));
            float3 diff = log2(max(gc, float3(1e-3)) + 0.02) - ownLog;
            float w = spatial * (exp(-dot(diff, diff) / 0.12) + 2e-3);
            float blurredSide = smoothstep(0.55, 1.6, abs(info.read(uint2(q)).w));
            sideSum += blurredSide * w;
            sideWeight += w;
            float bw = spatial * (blurredSide + 0.02);
            blurSum += float3(blurred.read(uint2(q)).rgb) * bw;
            blurWeight += bw;
        }
    }
    float beta = sideSum / max(sideWeight, 1e-8);
    blurRGB = blurSum / max(blurWeight, 1e-8);
    float4 fr = float4(front.sample(kLinearNoMip, uvG));
    float spill = clamp(fr.a, 0.0, 1.0);
    float3 aGlow = clamp(glowRow.rgb * c.glowStrength, 0.0, 0.85);
    if (film.mode == 0u) {
        float3 blurSDR = compressHighlights(blurRGB, c.highlightGain);
        float3 glowSDR = compressHighlights(glowRGB, c.highlightGain);
        float3 focused = mix(sharpRGB, glowSDR, aGlow);
        // A sharp area under a blurred foreground keeps the photo's full resolution beneath it.
        float3 focusedUnderSpill = focused * (1.0 - spill) + compressHighlights(fr.rgb, c.highlightGain);
        result = mix(focusedUnderSpill, blurSDR, beta);
        result = result * (1.0 - c.glare) + c.glare * c.glareLevel;
        result *= ratios.a;
        output.write(half4(half(srgbEncode(result.r)), half(srgbEncode(result.g)), half(srgbEncode(result.b)), 1.0h), gid);
        return;
    }
    // Film: the light stays linear until it is developed. Photos with real HDR light keep it
    // unclipped; for the others, the highlight guess that made bokeh bright is taken back out
    // after the blur, as on the iPhone path, so in-focus colours keep their tone.
    bool guessed = c.highlightGain > 0.0;
    float3 blurLight = guessed ? compressHighlights(blurRGB, c.highlightGain) : blurRGB;
    float3 glowLight = guessed ? compressHighlights(glowRGB, c.highlightGain) : glowRGB;
    float3 spillLight = guessed ? compressHighlights(fr.rgb, c.highlightGain) : fr.rgb;
    float3 focused = mix(sharpRGB, glowLight, aGlow);
    float3 focusedUnderSpill = focused * (1.0 - spill) + spillLight;
    result = mix(focusedUnderSpill, blurLight, beta);
    result = result * (1.0 - c.glare) + c.glare * c.glareLevel;
    result *= ratios.a;
    float3 developed = filmFinish(result, p, gid, uvG, c, film, bloomLayer, halationLayer, filmLut, grainPlate);
    output.write(half4(half3(developed), 1.0h), gid);
}
