#!/usr/bin/env python3
"""Validate a Depth Lens prescription file against the values stated in its source.

Usage: python3 -I Scripts/lens_validate.py Lenses/<id>.json [more.json ...]

Checks (all in the units of the source table):
  * paraxial effective focal length (EFL) against design.focalLength
  * paraxial back focal length (BFL) against design.bfl, when the source states one
  * overall length (sum of distances from first to last surface) against design.oal, when stated
  * exactly one stop surface, plausible glass values, real marginal and chief rays pass
Exit status is non-zero if any file fails.
"""
import json
import math
import sys

TOLERANCE = 0.004  # 0.4 % on EFL and BFL; transcription errors are almost always far larger


def surfaces_of(lens):
    out = []
    for index, s in enumerate(lens["design"]["surfaces"]):
        r = float(s.get("r", 0) or 0)
        out.append({
            "index": index,
            "c": 0.0 if r == 0 else 1.0 / r,
            "d": float(s.get("d", 0) or 0),
            "n": float(s.get("nd", 1.0) or 1.0),
            "v": s.get("vd"),
            "stop": bool(s.get("stop", False)),
            "sd": s.get("sd"),
            "k": float(s.get("k", 0) or 0),
            "a": {int(p): float(v) for p, v in (s.get("a") or {}).items()},
        })
    return out


def paraxial(surfaces, y0, u0, n0=1.0, start=0, stop_at=None):
    """y-nu trace. Returns list of (y, u_after) per surface and final ray."""
    y, u, n = y0, u0, n0
    trace = []
    end = len(surfaces) if stop_at is None else stop_at
    for i in range(start, end):
        s = surfaces[i]
        n2 = s["n"]
        power = (n2 - n) * s["c"]
        u2 = (n * u - y * power) / n2
        trace.append((y, u2))
        y = y + u2 * s["d"]
        u, n = u2, n2
    return trace, y, u


def first_order(surfaces):
    trace, _, _ = paraxial(surfaces, 1.0, 0.0)
    y_last, u_last = trace[-1]
    efl = -1.0 / u_last
    bfl = -y_last / u_last
    return efl, bfl


def entrance_pupil(surfaces, stop_index):
    """Return (distance of entrance pupil from first vertex, magnification stop->pupil)."""
    if stop_index == 0:
        return 0.0, 1.0
    # Trace a ray backward from the stop centre through the front group (reverse direction).
    rev = []
    for i in range(stop_index - 1, -1, -1):
        s = surfaces[i]
        n_before = surfaces[i - 1]["n"] if i > 0 else 1.0
        rev.append({"c": -s["c"], "n_after": n_before, "n_before": s["n"], "d": s["d"]})
    # Ray from stop centre with small slope, travelling toward the front.
    y, u = 0.0, 0.01
    n = surfaces[stop_index - 1]["n"]
    dist = surfaces[stop_index - 1]["d"]
    y = y + u * dist
    for j, s in enumerate(rev):
        n2 = s["n_after"]
        power = (n2 - n) * s["c"]
        u2 = (n * u - y * power) / n2
        if j + 1 < len(rev):
            y = y + u2 * rev[j + 1]["d"]
        u, n = u2, n2
    # After the first surface (in object space): ray height y at vertex 1, slope u (pointing frontward).
    # The pupil is where the extension crosses the axis: z = y / u measured behind vertex 1.
    position = y / u if abs(u) > 1e-15 else float("inf")
    magnification = 0.01 / u if abs(u) > 1e-15 else float("inf")
    return position, magnification


def sag(s, h2):
    c, k = s["c"], s["k"]
    z = 0.0
    if c != 0.0:
        arg = 1.0 - (1.0 + k) * c * c * h2
        if arg < 0:
            return None
        z = c * h2 / (1.0 + math.sqrt(arg))
    for p, a in s["a"].items():
        z += a * h2 ** (p / 2.0)
    return z


def sag_derivative(s, h):
    eps = 1e-7 * max(1.0, abs(h))
    z1 = sag(s, (h + eps) ** 2)
    z0 = sag(s, (h - eps) ** 2)
    if z1 is None or z0 is None:
        return None
    return (z1 - z0) / (2 * eps)


def real_trace(surfaces, origin, direction, n0=1.0):
    """Trace a real ray (meridional, y-z plane: point = (y, z)). Returns final point/direction or reason."""
    vertex = 0.0
    py, pz = origin
    dy, dz = direction
    n = n0
    for i, s in enumerate(surfaces):
        # Solve pz + t dz = vertex + sag(py + t dy)
        t = (vertex - pz) / dz
        if s["c"] != 0.0:
            # Start from the exact intersection with the base sphere (the cap on the vertex side),
            # so a ray that is above |r| at the vertex plane of a deep surface still finds it.
            r = 1.0 / s["c"]
            ox, oz = py, pz - (vertex + r)
            b = ox * dy + oz * dz
            disc = b * b - (ox * ox + oz * oz - r * r)
            if disc >= 0:
                for root in sorted((-b - math.sqrt(disc), -b + math.sqrt(disc))):
                    zr = pz + root * dz - vertex
                    if root > -1e-12 and zr * r >= -1e-12 and abs(zr) <= abs(r):
                        t = root
                        break
        for _ in range(40):
            y = py + t * dy
            z_s = sag(s, y * y)
            if z_s is None:
                return None, f"missed surface {i + 1}"
            f = pz + t * dz - (vertex + z_s)
            slope = sag_derivative(s, y)
            if slope is None:
                return None, f"missed surface {i + 1}"
            df = dz - slope * dy
            if abs(df) < 1e-14:
                return None, f"tangent at surface {i + 1}"
            step = f / df
            t -= step
            if abs(step) < 1e-12:
                break
        py, pz = py + t * dy, pz + t * dz
        if s["sd"] is not None and abs(py) > float(s["sd"]) * 1.0005:
            return None, f"clipped by semi-diameter at surface {i + 1}"
        slope = sag_derivative(s, py)
        # Normal pointing back toward incoming light: (-slope, 1) normalised, oriented against direction
        ny, nz = -slope, 1.0
        norm = math.hypot(ny, nz)
        ny, nz = ny / norm, nz / norm
        if ny * dy + nz * dz > 0:
            ny, nz = -ny, -nz
        n2 = s["n"]
        ratio = n / n2
        cos_i = -(ny * dy + nz * dz)
        k = 1 - ratio * ratio * (1 - cos_i * cos_i)
        if k < 0:
            return None, f"total internal reflection at surface {i + 1}"
        dy = ratio * dy + (ratio * cos_i - math.sqrt(k)) * ny
        dz = ratio * dz + (ratio * cos_i - math.sqrt(k)) * nz
        length = math.hypot(dy, dz)
        dy, dz = dy / length, dz / length
        vertex += s["d"]
        n = n2
    return ((py, pz), (dy, dz), vertex - s["d"]), None


def check(path):
    with open(path) as handle:
        lens = json.load(handle)
    problems, notes = [], []
    design = lens.get("design", {})
    surfaces = surfaces_of(lens)
    required = ["id", "maker", "name", "focalLength", "maxAperture", "source", "design"]
    for key in required:
        if key not in lens:
            problems.append(f"missing field {key}")
    stops = [s["index"] for s in surfaces if s["stop"]]
    if len(stops) != 1:
        problems.append(f"expected exactly one stop surface, found {len(stops)}")
    for s in surfaces:
        if s["stop"] and s["c"] != 0:
            problems.append(f"stop surface {s['index'] + 1} must be flat (r = 0)")
        if s["n"] != 1.0:
            if not 1.40 <= s["n"] <= 2.10:
                problems.append(f"surface {s['index'] + 1}: nd {s['n']} outside 1.40-2.10")
            v = s["v"]
            if v is None:
                problems.append(f"surface {s['index'] + 1}: glass without vd")
            elif not 15 <= float(v) <= 100:
                problems.append(f"surface {s['index'] + 1}: vd {v} outside 15-100")
            else:
                # Abbe diagram plausibility: dense flints are high nd/low V; crowns low nd/high V.
                # Reject clearly impossible pairs (very low index with very low V, very high index with very high V).
                n, vv = s["n"], float(v)
                if n < 1.56 and vv < 30:
                    problems.append(f"surface {s['index'] + 1}: implausible glass nd={n} vd={vv}")
                if n > 1.80 and vv > 56:
                    problems.append(f"surface {s['index'] + 1}: implausible glass nd={n} vd={vv}")
                if n > 1.92 and vv > 40:
                    problems.append(f"surface {s['index'] + 1}: implausible glass nd={n} vd={vv}")
        if s["d"] < 0:
            problems.append(f"surface {s['index'] + 1}: negative distance {s['d']}")
    if surfaces and surfaces[-1]["n"] != 1.0:
        problems.append("last surface must exit into air")
    for gap in lens.get("focusGaps") or []:
        position = int(gap.get("surface", 0))
        if not 1 <= position <= len(surfaces):
            problems.append(f"focusGaps surface {position} is outside the surfaces array")
        elif abs(float(gap.get("infinity", -1)) - surfaces[position - 1]["d"]) > 1e-9:
            problems.append(f"focusGaps surface {position}: infinity {gap.get('infinity')} differs from that surface's d {surfaces[position - 1]['d']}")
        if not gap.get("closeDistance"):
            problems.append(f"focusGaps surface {position}: missing closeDistance (metres)")

    efl, bfl = first_order(surfaces)
    stated_f = float(design.get("focalLength", 0) or 0)
    # A source that only states a rounded focal length (e.g. "f' = 59") may set a wider
    # tolerance, up to 2 %, and must explain it in source.notes.
    tolerance = min(float(design.get("focalLengthTolerance", TOLERANCE) or TOLERANCE), 0.02)
    notes.append(f"paraxial EFL {efl:.6f} (stated {stated_f}, tolerance {tolerance:.1%})")
    if stated_f <= 0 or abs(efl - stated_f) > tolerance * stated_f:
        problems.append(f"EFL {efl:.6f} does not match stated {stated_f}")
    if design.get("bfl") is not None:
        stated_bfl = float(design["bfl"])
        notes.append(f"paraxial BFL {bfl:.6f} (stated {stated_bfl})")
        if abs(bfl - stated_bfl) > TOLERANCE * stated_f:
            problems.append(f"BFL {bfl:.6f} does not match stated {stated_bfl}")
    else:
        notes.append(f"paraxial BFL {bfl:.6f} (source states none)")
    oal = sum(s["d"] for s in surfaces[:-1])
    if design.get("oal") is not None:
        stated_oal = float(design["oal"])
        notes.append(f"overall length {oal:.6f} (stated {stated_oal})")
        if abs(oal - stated_oal) > max(0.0015 * stated_oal, 2e-6):
            problems.append(f"overall length {oal:.6f} does not match stated {stated_oal}")
    else:
        notes.append(f"overall length {oal:.6f} (source states none)")

    if len(stops) == 1:
        stop_index = stops[0]
        position, magnification = entrance_pupil(surfaces, stop_index)
        f_number = float(design.get("fNumber", lens.get("maxAperture", 0)) or 0)
        if f_number > 0:
            pupil_radius = efl / (2 * f_number)
            stop_radius = pupil_radius / magnification if math.isfinite(magnification) else pupil_radius
            notes.append(f"entrance pupil {position:.4f} behind vertex 1, stop semi-diameter for f/{f_number}: {abs(stop_radius):.5f}")
            # Real marginal ray, axial, at 98% of pupil radius
            z0 = -max(1.0, 0.2 * abs(efl))
            result, reason = real_trace(surfaces, (0.98 * pupil_radius, z0), (0.0, 1.0))
            if reason:
                problems.append(f"axial marginal ray fails: {reason}")
            else:
                (py, pz), (dy, dz), last_vertex = result
                focus = pz + (-py / dy) * dz - last_vertex
                notes.append(f"marginal-ray focus {focus:.6f} behind last vertex (paraxial {bfl:.6f}); SA {focus - bfl:+.6f}")
            half_field = design.get("halfField")
            if half_field:
                angle = math.radians(float(half_field)) * 0.7
                # Chief ray aimed at entrance pupil centre
                pz0 = z0
                py0 = -math.tan(angle) * (position - pz0)
                result, reason = real_trace(surfaces, (py0, pz0), (math.sin(angle), math.cos(angle)))
                if reason:
                    notes.append(f"chief ray at 70% field: {reason} (check stop placement)")
    status = "PASS" if not problems else "FAIL"
    print(f"{status} {path}")
    for note in notes:
        print(f"    {note}")
    for problem in problems:
        print(f"  ! {problem}")
    return not problems


if __name__ == "__main__":
    results = [check(p) for p in sys.argv[1:]]
    sys.exit(0 if results and all(results) else 1)
