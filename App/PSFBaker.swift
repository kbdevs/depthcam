import Foundation
import Metal

/// Metal device, queue and pipelines shared by the PSF baker and the renderer.
final class LensGPU: @unchecked Sendable {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let trace: MTLComputePipelineState
    let expand: MTLComputePipelineState
    let prepare: MTLComputePipelineState
    let tileReach: MTLComputePipelineState
    let tileDilate: MTLComputePipelineState
    let highlights: MTLComputePipelineState
    let gather: MTLComputePipelineState
    let combine: MTLComputePipelineState
    let glow: MTLComputePipelineState
    let composite: MTLComputePipelineState
    let filmBright: MTLComputePipelineState
    let grainPlate: MTLComputePipelineState
    let sprites: MTLRenderPipelineState

    enum GPUError: LocalizedError {
        case unavailable, failed
        var errorDescription: String? {
            switch self {
            case .unavailable: "Depth Lens could not start its optical renderer."
            case .failed: "Depth Lens could not render this photo."
            }
        }
    }

    init(library injected: MTLLibrary? = nil) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = injected ?? device.makeDefaultLibrary() else { throw GPUError.unavailable }
        self.device = device
        self.queue = queue
        func pipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw GPUError.unavailable }
            return try device.makeComputePipelineState(function: function)
        }
        trace = try pipeline("psfTrace")
        expand = try pipeline("lensExpand")
        prepare = try pipeline("lensPrepare")
        tileReach = try pipeline("lensTileReach")
        tileDilate = try pipeline("lensTileDilate")
        highlights = try pipeline("lensHighlights")
        gather = try pipeline("lensGather")
        combine = try pipeline("lensCombine")
        glow = try pipeline("lensGlow")
        composite = try pipeline("lensComposite")
        filmBright = try pipeline("filmBright")
        grainPlate = try pipeline("grainPlate")
        guard let vertex = library.makeFunction(name: "spriteVertex"),
              let fragment = library.makeFunction(name: "spriteFragment") else { throw GPUError.unavailable }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        for index in 0..<2 {
            let attachment = descriptor.colorAttachments[index]!
            attachment.pixelFormat = .rgba16Float
            attachment.isBlendingEnabled = true
            attachment.rgbBlendOperation = .add
            attachment.alphaBlendOperation = .add
            attachment.sourceRGBBlendFactor = .one
            attachment.destinationRGBBlendFactor = .one
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationAlphaBlendFactor = .one
        }
        sprites = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    func dispatch(_ encoder: MTLComputeCommandEncoder, _ pipeline: MTLComputePipelineState, width: Int, height: Int, depth: Int = 1) {
        encoder.setComputePipelineState(pipeline)
        let w = pipeline.threadExecutionWidth
        let h = max(1, min(pipeline.maxTotalThreadsPerThreadgroup / w, 16))
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: depth),
                                threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
    }
}

/// The traced optics of one lens at one aperture and focus distance: a table of
/// point-spread functions across the frame and through depth, plus distortion,
/// lateral colour, vignetting and in-focus glow curves.
struct LensOptics: @unchecked Sendable {
    static let fields: [Float] = [0, 0.2, 0.4, 0.6, 0.75, 0.88, 1.0]
    static let halfSteps = 7
    static let depthCount = halfSteps * 2 + 1
    static let binCount = 64
    static let lutSize = 64
    static let lutMaxField = 1.08

    let psf: MTLTexture
    /// Per slice (field * depthCount + depth): frame centre (mm), half size (mm), reach (mm), blur radius (mm).
    let meta: [SIMD4<Float>]
    let focusDistance: Double
    let focusVergence: Double
    let farSpan: Double
    let nearSpan: Double
    /// Row 0: source/output radius ratio for R, G, B and relative illumination. Row 1: glow fraction R, G, B and sigma.
    let lut: [SIMD4<Float>]
    let glowSigma: Double
    /// Normalised PSF values (slice, row, column, channel) for the lens profile view.
    let values: [Float]
    let fieldAngles: [Double]
    let relativeIllumination: [Double]
    let distortion: [Double]

    func slice(field: Int, depth: Int) -> Int { field * LensOptics.depthCount + depth }
}

enum PSFBaker {
    static let wavelengthWeights: [SIMD3<Double>] = {
        func gaussian(_ x: Double, _ mean: Double, _ sigma: Double) -> Double { exp(-0.5 * pow((x - mean) / sigma, 2)) }
        let raw = OpticalSystem.wavelengths.map { lambda in
            SIMD3(gaussian(lambda, 603, 32), gaussian(lambda, 535, 38), gaussian(lambda, 455, 28))
        }
        let total = raw.reduce(SIMD3<Double>.zero, +)
        return raw.map { $0 / total }
    }()

    struct Hits {
        var points: [[SIMD2<Double>]] = [[], [], []] // blue, green, red sample wavelengths
    }

    static func bake(system: OpticalSystem, fNumber: Double, focusDistance: Double,
                     sceneVergence: ClosedRange<Double>, gpu: LensGPU, gridSize: Int = 96) throws -> LensOptics {
        let fields = LensOptics.fields
        let fieldCount = fields.count
        let depthCount = LensOptics.depthCount
        let J = LensOptics.halfSteps
        let B = LensOptics.binCount
        let aperture = system.aperture(fNumber: fNumber)

        // Subjects closer than the lens's own close-focus limit still come into focus, as with an
        // extension tube; below 2.5 focal lengths the lens is treated as focused at that limit.
        let closest = system.focalLength * 0.0025
        let focusMetres = max(focusDistance, closest)
        let state = system.focused(objectDistance: focusMetres * 1000, aperture: aperture)
        let vf = 1 / focusMetres
        let farSpan = max(vf - max(sceneVergence.lowerBound, 0), vf * 0.06 + 0.002)
        let nearSpan = max(sceneVergence.upperBound - vf, vf * 0.06 + 0.002)
        var vergences = [Double](repeating: vf, count: depthCount)
        for i in 1...J {
            let t = Double(i) / Double(J)
            vergences[J - i] = max(vf - farSpan * t * t, 0)
            vergences[J + i] = vf + nearSpan * t * t
        }
        let distances = vergences.map { $0 <= 1e-5 ? Double.infinity : 1000 / $0 }
        let fieldAngles = fields.map { atan(Double($0) * system.halfDiagonal / state.effectiveFocal) }

        // 1. Find where each field's beam crosses the entrance-pupil plane. The search grid is
        // sized to the stopped-down iris: sized to the wide-open one, a small stop such as f/11
        // on a fast lens can fall between grid points, and no light is found at all.
        let pupilRadius = aperture.boundingRadius * abs(system.entrancePupilMagnification)
        let openPupilRadius = system.openStopRadius * abs(system.entrancePupilMagnification)
        struct Rect { var x0, y0, w, h: Double; var area: Double; var centre = SIMD2<Double>.zero }
        var rects = [Rect](repeating: Rect(x0: -pupilRadius, y0: -pupilRadius, w: 2 * pupilRadius, h: 2 * pupilRadius, area: 0), count: fieldCount)
        let searchSteps = 30
        let extent = pupilRadius * 2.4
        let openAperture = system.aperture(fNumber: 0)
        let stoppedDown = pupilRadius < openPupilRadius * 0.98
        /// The part of a square grid around `centre` whose rays reach the sensor.
        func search(field f: Int, centre: SIMD2<Double>, extent: Double, steps: Int, open: Bool = false) -> Rect? {
            let aperture = open ? openAperture : aperture
            var minX = Double.infinity, maxX = -Double.infinity, minY = Double.infinity, maxY = -Double.infinity
            var passing = 0.0, sum = SIMD2<Double>.zero
            let cell = 2 * extent / Double(steps)
            for row in 0..<steps {
                for column in 0..<steps {
                    let px = centre.x - extent + (Double(column) + 0.5) * cell
                    let py = centre.y - extent + (Double(row) + 0.5) * cell
                    let ray = system.objectRay(state: state, fieldAngle: fieldAngles[f], pupilX: px, pupilY: py)
                    guard system.traceToSensor(ray, state: state, wavelength: OpticalSystem.greenIndex, aperture: aperture) != nil else { continue }
                    minX = min(minX, px); maxX = max(maxX, px); minY = min(minY, py); maxY = max(maxY, py)
                    passing += 1
                    sum += SIMD2(px, py)
                }
            }
            guard passing > 0 else { return nil }
            let pad = cell * 1.1
            return Rect(x0: minX - pad, y0: minY - pad, w: maxX - minX + 2 * pad, h: maxY - minY + 2 * pad,
                        area: passing * cell * cell, centre: sum / passing)
        }
        nonisolated(unsafe) let rectBuffer = UnsafeMutableBufferPointer<Rect>.allocate(capacity: fieldCount)
        _ = rectBuffer.initialize(from: rects)
        // Each field's beam area wide open, to bound vignetting when stopped down.
        nonisolated(unsafe) let openAreas = UnsafeMutableBufferPointer<Double>.allocate(capacity: fieldCount)
        _ = openAreas.initialize(from: [Double](repeating: 0, count: fieldCount))
        DispatchQueue.concurrentPerform(iterations: fieldCount) { f in
            // Centre the search on the real chief ray, which pupil aberration can move well
            // away from the paraxial pupil centre in lenses whose pupil sits deep inside.
            let aimed = system.aim(state: state, fieldAngle: fieldAngles[f], stopX: 0, stopY: 0) ?? .zero
            if stoppedDown {
                openAreas[f] = search(field: f, centre: aimed, extent: openPupilRadius * 2.4, steps: searchSteps, open: true)?.area ?? 0
            }
            if let found = search(field: f, centre: aimed, extent: extent, steps: searchSteps) {
                rectBuffer[f] = found
                return
            }
            // Stopped down, the aim can miss a small beam entirely. Find it on a fine grid over
            // the whole open pupil, then measure it at the usual resolution where it was found.
            guard pupilRadius < openPupilRadius * 0.98 else { return }
            for centre in [aimed, .zero] {
                if let located = search(field: f, centre: centre, extent: openPupilRadius * 2.4, steps: 120),
                   let found = search(field: f, centre: located.centre, extent: extent, steps: searchSteps) {
                    rectBuffer[f] = found
                    return
                }
            }
        }
        rects = Array(rectBuffer)
        rectBuffer.deallocate()
        let openArea = Array(openAreas)
        openAreas.deallocate()
        for f in 1..<fieldCount where rects[f].area == 0 { rects[f] = rects[f - 1]; rects[f].area = 0 }

        // 2. Coarse trace of every slice to size its histogram frame.
        let coarse = 14
        let probeWaves = [1, OpticalSystem.greenIndex, 7]
        let rectList = rects
        nonisolated(unsafe) let buffer = UnsafeMutableBufferPointer<Hits>.allocate(capacity: fieldCount * depthCount)
        _ = buffer.initialize(from: [Hits](repeating: Hits(), count: fieldCount * depthCount))
        do {
            DispatchQueue.concurrentPerform(iterations: fieldCount * depthCount) { index in
                let f = index / depthCount, j = index % depthCount
                var sliceState = state
                sliceState.objectDistance = distances[j]
                let rect = rectList[f]
                var result = Hits()
                for row in 0..<coarse {
                    for column in 0..<coarse {
                        let px = rect.x0 + (Double(column) + 0.5) / Double(coarse) * rect.w
                        let py = rect.y0 + (Double(row) + 0.5) / Double(coarse) * rect.h
                        let ray = system.objectRay(state: sliceState, fieldAngle: fieldAngles[f], pupilX: px, pupilY: py)
                        for (k, wave) in probeWaves.enumerated() {
                            if let p = system.traceToSensor(ray, state: sliceState, wavelength: wave, aperture: aperture) {
                                result.points[k].append(SIMD2(p.x, p.y))
                            }
                        }
                    }
                }
                buffer[index] = result
            }
        }
        let hits = Array(buffer)
        buffer.deinitialize()
        buffer.deallocate()
        // Each field's PSFs are measured from the green chief ray's image point.
        var referenceY = [Double](repeating: 0, count: fieldCount)
        for f in 0..<fieldCount {
            if let y = system.chiefRayHeight(state: state, fieldAngle: fieldAngles[f], wavelength: OpticalSystem.greenIndex) {
                referenceY[f] = y
            } else {
                let green = hits[f * depthCount + J].points[1]
                referenceY[f] = green.isEmpty ? state.effectiveFocal * tan(fieldAngles[f])
                    : green.reduce(0) { $0 + $1.y } / Double(green.count)
            }
        }
        var centers = [Double](repeating: 0, count: fieldCount * depthCount)
        var halves = [Double](repeating: 0.01, count: fieldCount * depthCount)
        for index in 0..<(fieldCount * depthCount) {
            let f = index / depthCount
            let all = hits[index].points.flatMap { $0 }
            guard !all.isEmpty else { halves[index] = -1; continue }
            let green = hits[index].points[1].isEmpty ? all : hits[index].points[1]
            let cu = green.reduce(0) { $0 + ($1.y - referenceY[f]) } / Double(green.count)
            var extent = 0.0
            for p in all { extent = max(extent, abs(p.y - referenceY[f] - cu), abs(p.x)) }
            centers[index] = cu
            halves[index] = max(extent * (1.06 + 4 / Double(B)), 0.0025)
        }
        // Fully vignetted slices borrow their neighbour's frame.
        for index in 0..<(fieldCount * depthCount) where halves[index] < 0 {
            let fallback = index >= depthCount ? index - depthCount : index + 1
            halves[index] = max(halves[min(max(fallback, 0), halves.count - 1)], 0.0025)
            centers[index] = centers[min(max(fallback, 0), centers.count - 1)]
        }

        // 3. Dense spectral trace on the GPU.
        let device = gpu.device
        let slices = fieldCount * depthCount
        let histogramCount = slices * B * B * 3
        guard let histogram = device.makeBuffer(length: histogramCount * MemoryLayout<Float>.stride, options: .storageModeShared) else {
            throw LensGPU.GPUError.unavailable
        }
        memset(histogram.contents(), 0, histogram.length)
        let surfaces = packSurfaces(state.surfaces)
        var jobs: [TraceJob] = []
        jobs.reserveCapacity(slices)
        for f in 0..<fieldCount {
            for j in 0..<depthCount {
                let index = f * depthCount + j
                let rect = rects[f]
                jobs.append(TraceJob(
                    fieldAngle: Float(fieldAngles[f]),
                    objectDistance: distances[j].isFinite ? Float(distances[j]) : -1,
                    pupilX0: Float(rect.x0), pupilY0: Float(rect.y0), pupilWidth: Float(rect.w), pupilHeight: Float(rect.h),
                    referenceY: Float(referenceY[f]), centerU: Float(centers[index]), halfSize: Float(halves[index]),
                    pad0: 0, pad1: 0, pad2: 0
                ))
            }
        }
        var params = TraceParams(
            surfaceCount: UInt32(state.surfaces.count), stopIndex: UInt32(system.stopIndex),
            gridSize: UInt32(gridSize), binCount: UInt32(B), jobCount: UInt32(slices),
            blades: UInt32(aperture.isCircular ? 0 : aperture.blades), seed: 0x9E37_79B9, pad0: 0,
            entrancePupilZ: Float(system.entrancePupilZ), startZ: Float(system.rayStartZ), sensorZ: Float(state.sensorZ),
            openRadius: Float(aperture.openRadius), apothem: Float(aperture.apothem),
            bladeRadius: aperture.bladeRadius.isFinite ? Float(aperture.bladeRadius) : 0,
            rotation: Float(aperture.rotation), apodization: Float(aperture.apodization)
        )
        let weights = wavelengthWeights.flatMap { [Float($0.x), Float($0.y), Float($0.z)] }
        guard let command = gpu.queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
            throw LensGPU.GPUError.unavailable
        }
        encoder.setBytes(&params, length: MemoryLayout<TraceParams>.stride, index: 0)
        encoder.setBytes(surfaces, length: surfaces.count * MemoryLayout<Float>.stride, index: 1)
        let jobBuffer = device.makeBuffer(bytes: jobs, length: jobs.count * MemoryLayout<TraceJob>.stride, options: .storageModeShared)
        encoder.setBuffer(jobBuffer, offset: 0, index: 2)
        encoder.setBytes(weights, length: weights.count * MemoryLayout<Float>.stride, index: 3)
        encoder.setBuffer(histogram, offset: 0, index: 4)
        encoder.setComputePipelineState(gpu.trace)
        encoder.dispatchThreads(MTLSize(width: gridSize, height: gridSize, depth: slices * OpticalSystem.wavelengths.count),
                                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw LensGPU.GPUError.failed }

        // 4. Smooth, normalise and upload; measure blur radius, centroids and glow.
        let raw = histogram.contents().bindMemory(to: Float.self, capacity: histogramCount)
        var values = [Float](repeating: 0, count: histogramCount)
        var meta = [SIMD4<Float>](repeating: .zero, count: slices)
        var centroids = [SIMD3<Double>](repeating: .zero, count: slices)
        var glowFraction = [SIMD3<Double>](repeating: .zero, count: fieldCount)
        var glowSigma = 0.0
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type2DArray
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = B
        descriptor.height = B
        descriptor.arrayLength = slices
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw LensGPU.GPUError.unavailable }
        var staging = [Float16](repeating: 0, count: B * B * 4)
        let kernel: [Float] = [1, 2, 1, 2, 4, 2, 1, 2, 1].map { $0 / 16 }
        for slice in 0..<slices {
            let base = slice * B * B * 3
            let half = halves[slice]
            let binSize = 2 * half / Double(B)
            var sums = SIMD3<Double>.zero
            var smoothed = [Float](repeating: 0, count: B * B * 3)
            for y in 0..<B {
                for x in 0..<B {
                    for c in 0..<3 {
                        var acc: Float = 0
                        for ky in -1...1 {
                            for kx in -1...1 {
                                let sx = x + kx, sy = y + ky
                                guard sx >= 0, sy >= 0, sx < B, sy < B else { continue }
                                acc += raw[base + (sy * B + sx) * 3 + c] * kernel[(ky + 1) * 3 + kx + 1]
                            }
                        }
                        smoothed[(y * B + x) * 3 + c] = acc
                        sums[c] += Double(acc)
                    }
                }
            }
            var centroid = SIMD3<Double>.zero
            var radius2 = 0.0
            for y in 0..<B {
                for x in 0..<B {
                    let u = (Double(x) + 0.5) * binSize - half
                    let v = (Double(y) + 0.5) * binSize - half
                    for c in 0..<3 {
                        let value = sums[c] > 0 ? Double(smoothed[(y * B + x) * 3 + c]) / sums[c] : 0
                        values[base + (y * B + x) * 3 + c] = Float(value)
                        staging[(y * B + x) * 4 + c] = Float16(Float(value))
                        centroid[c] += value * u
                        if c == 1 { radius2 += value * (u * u + v * v) }
                    }
                    staging[(y * B + x) * 4 + 3] = 1
                }
            }
            centroids[slice] = centroid
            let blur = sqrt(max(radius2 - centroid.y * centroid.y, 0)) * 1.41421356
            let reach = abs(centers[slice]) + half * 1.41421356
            meta[slice] = SIMD4(Float(centers[slice]), Float(half), Float(reach), Float(blur))
            staging.withUnsafeBytes { bytes in
                texture.replace(region: MTLRegionMake2D(0, 0, B, B), mipmapLevel: 0, slice: slice,
                                withBytes: bytes.baseAddress!, bytesPerRow: B * 8, bytesPerImage: B * B * 8)
            }
            // In-focus slice: how much light falls outside a sharp core.
            if slice % depthCount == J {
                let f = slice / depthCount
                let core = 0.0055
                var outside = SIMD3<Double>.zero
                var haloMoment = 0.0, haloEnergy = 0.0
                for y in 0..<B {
                    for x in 0..<B {
                        let u = (Double(x) + 0.5) * binSize - half - centroid.y
                        let v = (Double(y) + 0.5) * binSize - half
                        let r = (u * u + v * v).squareRoot()
                        guard r > core else { continue }
                        for c in 0..<3 { outside[c] += Double(values[base + (y * B + x) * 3 + c]) }
                        let g = Double(values[base + (y * B + x) * 3 + 1])
                        haloMoment += g * r * r
                        haloEnergy += g
                    }
                }
                glowFraction[f] = outside
                if f == 0, haloEnergy > 1e-4 { glowSigma = sqrt(haloMoment / haloEnergy) / 1.41421356 }
            }
        }

        // Blend metric: defocus blur only. Each field's in-focus haze is removed in quadrature,
        // because the compositor handles in-focus aberrations with the glow layer.
        for f in 0..<fieldCount {
            let inFocus = meta[f * depthCount + J].w
            for j in 0..<depthCount {
                let w = meta[f * depthCount + j].w
                meta[f * depthCount + j].w = sqrt(max(w * w - inFocus * inFocus, 0))
            }
        }

        // 5. Distortion and lateral colour from chief rays, vignetting and glow curves.
        let halfDiagonal = system.halfDiagonal
        var ideal: [Double] = [0]
        var actual: [[Double]] = [[0], [0], [0]]
        let channelWaves = [6, OpticalSystem.greenIndex, 1]
        for step in 1...44 {
            let rho = Double(step) / 40
            let angle = atan(rho * halfDiagonal / state.effectiveFocal)
            let heights = channelWaves.map { system.chiefRayHeight(state: state, fieldAngle: angle, wavelength: $0) }
            guard heights.allSatisfy({ $0 != nil }) else { break }
            ideal.append(rho)
            for c in 0..<3 { actual[c].append(heights[c]! / halfDiagonal) }
        }
        if ideal.count < 2 {
            ideal = [0, 1]
            actual = [[0, 1], [0, 1], [0, 1]]
        }
        // Bounded so a picture never goes black: no light found on axis means the search failed,
        // not that the lens is dark, so fall back to the cos⁴ law. Stopping down never vignettes
        // more than wide open (a few designs clip a stopped-down beam), and no field drops below
        // about three stops of vignetting.
        let area0 = rects[0].area
        let illumination = (0..<fieldCount).map { f in
            var share = area0 > 0 ? min(rects[f].area / area0, 1.2) : 1
            if openArea[0] > 0 { share = max(share, min(openArea[f] / openArea[0], 1)) }
            return pow(cos(fieldAngles[f]), 4) * max(share, 0.12)
        }
        var lut = [SIMD4<Float>](repeating: SIMD4(1, 1, 1, 1), count: LensOptics.lutSize * 2)
        for l in 0..<LensOptics.lutSize {
            let rhoOut = Double(l) / Double(LensOptics.lutSize - 1) * LensOptics.lutMaxField
            var ratios = SIMD3<Double>(1, 1, 1)
            for c in 0..<3 {
                let rhoIdeal = inverse(curve: actual[c], ideal: ideal, at: max(rhoOut, 1e-4))
                ratios[c] = rhoIdeal / max(rhoOut, 1e-4)
            }
            let ri = interpolate(xs: fields.map(Double.init), ys: illumination, at: rhoOut)
            let glow = (0..<3).map { c in interpolate(xs: fields.map(Double.init), ys: glowFraction.map { $0[c] }, at: rhoOut) }
            lut[l] = SIMD4(Float(ratios[0]), Float(ratios[1]), Float(ratios[2]), Float(max(ri, 0)))
            lut[LensOptics.lutSize + l] = SIMD4(Float(glow[0]), Float(glow[1]), Float(glow[2]), Float(glowSigma))
        }
        let distortion = fields.map { field -> Double in
            guard field > 0 else { return 0 }
            return interpolate(xs: ideal, ys: actual[1], at: Double(field)) / Double(field) - 1
        }
        return LensOptics(
            psf: texture, meta: meta, focusDistance: focusMetres, focusVergence: vf,
            farSpan: farSpan, nearSpan: nearSpan, lut: lut, glowSigma: glowSigma, values: values,
            fieldAngles: fieldAngles, relativeIllumination: illumination, distortion: distortion
        )
    }

    /// Finds the ideal field radius whose image lands at `value` on a monotonic curve.
    private static func inverse(curve: [Double], ideal: [Double], at value: Double) -> Double {
        guard curve.count >= 2 else { return value }
        for i in 0..<(curve.count - 1) {
            let a = curve[i], b = curve[i + 1]
            if value <= b || i == curve.count - 2 {
                let span = b - a
                let t = abs(span) > 1e-12 ? (value - a) / span : 0
                return ideal[i] + t * (ideal[i + 1] - ideal[i])
            }
        }
        return value
    }

    private static func interpolate(xs: [Double], ys: [Double], at x: Double) -> Double {
        guard let first = xs.first, xs.count == ys.count, xs.count >= 2 else { return ys.first ?? 1 }
        if x <= first { return ys[0] }
        for i in 0..<(xs.count - 1) where x <= xs[i + 1] || i == xs.count - 2 {
            let span = xs[i + 1] - xs[i]
            let t = abs(span) > 1e-12 ? (x - xs[i]) / span : 0
            return ys[i] + min(max(t, 0), 1.5) * (ys[i + 1] - ys[i])
        }
        return ys[ys.count - 1]
    }

    /// 40 floats per surface: z, curvature, conic, semi-diameter, flags,
    /// eight refractive indices, twenty aspheric coefficients, absorption, padding.
    static func packSurfaces(_ surfaces: [OpticalSurface]) -> [Float] {
        var packed: [Float] = []
        packed.reserveCapacity(surfaces.count * 40)
        for surface in surfaces {
            var row = [Float](repeating: 0, count: 40)
            row[0] = Float(surface.z)
            row[1] = Float(surface.curvature)
            row[2] = Float(surface.conic)
            row[3] = surface.semiDiameter.isFinite ? Float(surface.semiDiameter) : 1e6
            row[4] = Float((surface.isStop ? 1 : 0) + (surface.hasAspheric ? 2 : 0))
            for (index, lambda) in OpticalSystem.wavelengths.enumerated() {
                row[5 + index] = Float(surface.glass?.index(nanometres: lambda) ?? 1)
            }
            for (index, value) in surface.aspheric.enumerated() where index < 20 {
                row[13 + index] = Float(value)
            }
            row[33] = Float(surface.absorption)
            packed.append(contentsOf: row)
        }
        return packed
    }
}

struct TraceParams {
    var surfaceCount: UInt32
    var stopIndex: UInt32
    var gridSize: UInt32
    var binCount: UInt32
    var jobCount: UInt32
    var blades: UInt32
    var seed: UInt32
    var pad0: UInt32
    var entrancePupilZ: Float
    var startZ: Float
    var sensorZ: Float
    var openRadius: Float
    var apothem: Float
    var bladeRadius: Float
    var rotation: Float
    var apodization: Float
}

struct TraceJob {
    var fieldAngle: Float
    var objectDistance: Float
    var pupilX0: Float
    var pupilY0: Float
    var pupilWidth: Float
    var pupilHeight: Float
    var referenceY: Float
    var centerU: Float
    var halfSize: Float
    var pad0: Float
    var pad1: Float
    var pad2: Float
}
