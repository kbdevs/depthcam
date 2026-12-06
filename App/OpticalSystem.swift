import CoreGraphics
import Foundation

/// Refractive index as a function of wavelength, from the catalogue nd and Abbe number.
/// The F, C and g line indices follow the normal-glass line (with a correction for
/// anomalous low-dispersion glass) and a three-term Cauchy curve is fitted through them.
struct Glass: Sendable, Hashable {
    let nd: Double
    let vd: Double
    private let a: Double
    private let b: Double
    private let c: Double

    init(nd: Double, vd: Double) {
        self.nd = nd
        self.vd = vd
        let delta = (nd - 1) / max(vd, 1)
        let pdC = 0.278 + 0.00046 * vd
        let pgF = 0.6438 - 0.001682 * vd + max(0, vd - 70) * 0.0022
        let nC = nd - pdC * delta
        let nF = nC + delta
        let ng = nF + pgF * delta
        let samples: [(Double, Double)] = [(0.65627, nC), (0.58756, nd), (0.48613, nF), (0.43583, ng)]
        // Least squares for n = a + b / λ² + c / λ⁴.
        var m = [[Double]](repeating: [0, 0, 0], count: 3)
        var r = [0.0, 0.0, 0.0]
        for (lambda, n) in samples {
            let x = 1 / (lambda * lambda)
            let basis = [1, x, x * x]
            for i in 0..<3 {
                for j in 0..<3 { m[i][j] += basis[i] * basis[j] }
                r[i] += basis[i] * n
            }
        }
        let solution = Glass.solve3(m, r)
        a = solution[0]
        b = solution[1]
        c = solution[2]
    }

    func index(nanometres: Double) -> Double {
        let lambda = nanometres / 1000
        let x = 1 / (lambda * lambda)
        return a + b * x + c * x * x
    }

    private static func solve3(_ m: [[Double]], _ r: [Double]) -> [Double] {
        var a = m
        var b = r
        for col in 0..<3 {
            var pivot = col
            for row in col..<3 where abs(a[row][col]) > abs(a[pivot][col]) { pivot = row }
            a.swapAt(col, pivot)
            b.swapAt(col, pivot)
            let p = a[col][col]
            guard abs(p) > 1e-300 else { return [r[1] / 4, 0, 0] }
            for row in 0..<3 where row != col {
                let f = a[row][col] / p
                for k in col..<3 { a[row][k] -= f * a[col][k] }
                b[row] -= f * b[col]
            }
        }
        return (0..<3).map { b[$0] / a[$0][$0] }
    }
}

/// The aperture stop: the barrel opening, iris blades and optional apodization.
struct ApertureShape: Sendable, Hashable {
    var openRadius: Double
    var blades: Int
    /// Distance from the centre to the middle of each blade edge.
    var apothem: Double
    /// Curvature radius of each blade edge; infinite for straight blades.
    var bladeRadius: Double
    var rotation: Double
    var apodization: Double

    var isCircular: Bool { blades < 3 || apothem >= openRadius - 1e-12 }

    /// A circle that contains the opening. Stopped down, straight blades meet at
    /// apothem / cos(π / blades); curved blades stay inside that polygon.
    var boundingRadius: Double {
        guard !isCircular else { return openRadius }
        return min(openRadius, apothem / cos(Double.pi / Double(blades)) * 1.001)
    }

    func transmission(x: Double, y: Double) -> Double {
        let r2 = x * x + y * y
        guard r2 <= openRadius * openRadius else { return 0 }
        if !isCircular {
            let step = 2 * Double.pi / Double(blades)
            for index in 0..<blades {
                let angle = rotation + step * Double(index)
                let nx = cos(angle), ny = sin(angle)
                if bladeRadius.isInfinite {
                    if x * nx + y * ny > apothem { return 0 }
                } else {
                    let cx = -(bladeRadius - apothem) * nx
                    let cy = -(bladeRadius - apothem) * ny
                    let dx = x - cx, dy = y - cy
                    if dx * dx + dy * dy > bladeRadius * bladeRadius { return 0 }
                }
            }
        }
        guard apodization > 0 else { return 1 }
        return exp(-apodization * r2 / (openRadius * openRadius))
    }

    /// Open area found by sampling, used to size the iris for an f-number. The samples cover
    /// only the opening, so a small stop is measured as finely as a wide one.
    func area(samples: Int = 96) -> Double {
        let radius = boundingRadius
        var inside = 0
        let step = 2 * radius / Double(samples)
        for row in 0..<samples {
            let y = -radius + (Double(row) + 0.5) * step
            for column in 0..<samples {
                let x = -radius + (Double(column) + 0.5) * step
                if transmission(x: x, y: y) > 0 { inside += 1 }
            }
        }
        return Double(inside) * step * step
    }
}

struct OpticalSurface: Sendable {
    var z: Double
    var curvature: Double
    var conic: Double
    /// Coefficients for powers 3 through 22 of the radial height (index = power - 3).
    var aspheric: [Double]
    var semiDiameter: Double
    var glass: Glass?
    var isStop: Bool
    var thickness: Double
    /// Absorption per millimetre of the glass after this surface.
    var absorption: Double = 0

    var hasAspheric: Bool { aspheric.contains { $0 != 0 } }

    func sag(_ h: Double) -> Double? {
        var z = 0.0
        if curvature != 0 {
            let argument = 1 - (1 + conic) * curvature * curvature * h * h
            guard argument >= 0 else { return nil }
            z = curvature * h * h / (1 + sqrt(argument))
        }
        if hasAspheric {
            var power = h * h * h
            for coefficient in aspheric {
                z += coefficient * power
                power *= h
            }
        }
        return z
    }

    func sagSlope(_ h: Double) -> Double? {
        var slope = 0.0
        if curvature != 0 {
            let argument = 1 - (1 + conic) * curvature * curvature * h * h
            guard argument > 0 else { return nil }
            slope = curvature * h / sqrt(argument)
        }
        if hasAspheric {
            var power = h * h
            for (index, coefficient) in aspheric.enumerated() {
                slope += Double(index + 3) * coefficient * power
                power *= h
            }
        }
        return slope
    }
}

struct OpticalRay: Sendable {
    var origin: SIMD3<Double>
    var direction: SIMD3<Double>
}

/// A real lens prescription scaled to its production focal length, in millimetres.
/// The optical axis is +z and the first vertex sits at z = 0.
struct OpticalSystem: Sendable {
    static let wavelengths: [Double] = [430, 460, 490, 520, 550, 580, 610, 650]
    static let greenIndex = 4

    let spec: LensSpec
    let scale: Double
    private(set) var surfaces: [OpticalSurface]
    let stopIndex: Int
    private(set) var focalLength: Double
    private(set) var entrancePupilZ: Double
    private(set) var entrancePupilMagnification: Double
    let openStopRadius: Double
    let halfDiagonal: Double
    let maximumFieldAngle: Double

    enum BuildError: LocalizedError {
        case invalidPrescription(String)
        var errorDescription: String? {
            switch self {
            case let .invalidPrescription(id): "The optical design for \(id) is invalid."
            }
        }
    }

    /// - Parameters:
    ///   - formatScale: scales the whole lens and its format.
    ///   - control: setting of the lens's mechanical control (soft focus, defocus control),
    ///     from -1 to 1. The element rims and iris stay those of the normal position.
    init(spec: LensSpec, formatScale: Double = 1, control: Double = 0) throws {
        self.spec = spec
        let design = spec.design.surfaces
        guard design.count >= 2,
              design.filter({ $0.stop == true }).count == 1,
              let stopIndex = design.firstIndex(where: { $0.stop == true }) else {
            throw BuildError.invalidPrescription(spec.id)
        }
        self.stopIndex = stopIndex

        var raw: [OpticalSurface] = []
        var z = 0.0
        for surface in design {
            var aspheric = [Double](repeating: 0, count: 20)
            for (key, value) in surface.a ?? [:] {
                if let power = Int(key), (3...22).contains(power) { aspheric[power - 3] = value }
            }
            let glass = surface.nd.map { Glass(nd: $0, vd: surface.vd ?? 50) }
            raw.append(OpticalSurface(
                z: z, curvature: surface.r == 0 ? 0 : 1 / surface.r, conic: surface.k ?? 0,
                aspheric: aspheric, semiDiameter: surface.sd ?? .infinity, glass: glass,
                isStop: surface.stop == true, thickness: surface.d, absorption: surface.absorb ?? 0
            ))
            z += surface.d
        }
        let designFocal = OpticalSystem.paraxialFocalLength(raw, wavelength: 587.56)
        guard designFocal.isFinite, designFocal > 0 else { throw BuildError.invalidPrescription(spec.id) }
        let targetFocal = spec.focalLength * formatScale
        let s = targetFocal / designFocal
        scale = s
        surfaces = raw.map { surface in
            var scaled = surface
            scaled.z *= s
            scaled.thickness *= s
            scaled.curvature /= s
            scaled.semiDiameter *= s
            scaled.absorption /= s
            // z = Σ A h^p scales as A' = A s^(1-p).
            scaled.aspheric = surface.aspheric.enumerated().map { index, value in
                value == 0 ? 0 : value * pow(s, Double(1 - (index + 3)))
            }
            return scaled
        }
        focalLength = OpticalSystem.paraxialFocalLength(surfaces, wavelength: 587.56)
        let pupil = OpticalSystem.paraxialEntrancePupil(surfaces, stopIndex: stopIndex)
        entrancePupilZ = pupil.z
        entrancePupilMagnification = pupil.magnification
        let pupilRadius = focalLength / (2 * spec.maxAperture)
        openStopRadius = abs(pupilRadius / pupil.magnification)
        surfaces[stopIndex].semiDiameter = openStopRadius
        halfDiagonal = spec.sensor.diagonal / 2 * formatScale
        maximumFieldAngle = atan(halfDiagonal / focalLength)
        if surfaces.contains(where: { $0.semiDiameter.isInfinite }) {
            assignSemiDiameters()
        }
        if control != 0, let lensControl = spec.control {
            let offsets = control > 0 ? lensControl.positive : (lensControl.negative ?? [])
            for offset in offsets where offset.surface >= 1 && offset.surface <= surfaces.count {
                surfaces[offset.surface - 1].thickness = max(0, surfaces[offset.surface - 1].thickness + offset.delta * s * abs(control))
            }
            var position = 0.0
            for index in surfaces.indices {
                surfaces[index].z = position
                position += surfaces[index].thickness
            }
            focalLength = OpticalSystem.paraxialFocalLength(surfaces, wavelength: 587.56)
            let moved = OpticalSystem.paraxialEntrancePupil(surfaces, stopIndex: stopIndex)
            entrancePupilZ = moved.z
            entrancePupilMagnification = moved.magnification
        }
    }

    // MARK: - First-order optics

    static func paraxialFocalLength(_ surfaces: [OpticalSurface], wavelength: Double) -> Double {
        var y = 1.0, u = 0.0, n = 1.0
        var lastU = 0.0
        for surface in surfaces {
            let n2 = surface.glass?.index(nanometres: wavelength) ?? 1
            let u2 = (n * u - y * (n2 - n) * surface.curvature) / n2
            lastU = u2
            y += u2 * surface.thickness
            u = u2
            n = n2
        }
        return -1 / lastU
    }

    /// Paraxial entrance pupil position (from the first vertex) and stop-to-pupil magnification.
    static func paraxialEntrancePupil(_ surfaces: [OpticalSurface], stopIndex: Int) -> (z: Double, magnification: Double) {
        guard stopIndex > 0 else { return (surfaces[0].z, 1) }
        // Trace backward from the stop centre through the front group.
        var y = 0.0
        var u = 0.01
        var n = surfaces[stopIndex - 1].glass?.index(nanometres: 587.56) ?? 1
        y += u * surfaces[stopIndex - 1].thickness
        for index in stride(from: stopIndex - 1, through: 0, by: -1) {
            let surface = surfaces[index]
            let nBefore = index > 0 ? (surfaces[index - 1].glass?.index(nanometres: 587.56) ?? 1) : 1
            // Reversed direction: curvature changes sign.
            let c = -surface.curvature
            let u2 = (n * u - y * (nBefore - n) * c) / nBefore
            if index > 0 { y += u2 * surfaces[index - 1].thickness }
            u = u2
            n = nBefore
        }
        let position = y / u
        return (surfaces[0].z + position, 0.01 / u)
    }

    // MARK: - Aperture

    func aperture(fNumber: Double) -> ApertureShape {
        let blades = spec.blades ?? 9
        let curvature = min(max(spec.bladeCurvature ?? 0.15, 0), 1)
        var shape = ApertureShape(
            openRadius: openStopRadius, blades: blades, apothem: openStopRadius,
            bladeRadius: .infinity, rotation: .pi / 2, apodization: spec.character?.apodization ?? 0
        )
        guard fNumber > spec.maxAperture * 1.01, blades >= 3 else { return shape }
        let target = Double.pi * pow(openStopRadius * spec.maxAperture / fNumber, 2)
        var low = 0.0, high = openStopRadius
        for _ in 0..<28 {
            let mid = (low + high) / 2
            shape.apothem = mid
            shape.bladeRadius = curvature > 0.001 ? mid / curvature : .infinity
            if shape.area(samples: 72) > target { high = mid } else { low = mid }
        }
        shape.apothem = (low + high) / 2
        shape.bladeRadius = curvature > 0.001 ? shape.apothem / curvature : .infinity
        return shape
    }

    // MARK: - Focus

    struct FocusState: Sendable {
        var surfaces: [OpticalSurface]
        var sensorZ: Double
        /// Object distance from the entrance pupil, mm.
        var objectDistance: Double
        /// Paraxial magnification scale: image height = effectiveFocal * tan(field angle).
        var effectiveFocal: Double
    }

    /// Focuses on `objectDistance` (mm from the entrance pupil). Unit-focusing lenses move the
    /// whole optical block, so the sensor distance changes. Lenses with tabulated focus gaps
    /// keep the sensor fixed behind the rear group and move their focusing group instead.
    func focused(objectDistance: Double, aperture: ApertureShape) -> FocusState {
        if let gaps = spec.focusGaps, !gaps.isEmpty {
            return focusedInternally(objectDistance: objectDistance, aperture: aperture, gaps: gaps)
        }
        var state = makeState(surfaces: surfaces, objectDistance: objectDistance)
        let last = state.surfaces[state.surfaces.count - 1]
        let exits = axialExits(state: state, aperture: aperture)
        if let rms = leastSquaresFocus(exits, reference: last.z + 1) {
            state.sensorZ = max(last.z + 0.05, rms)
        }
        // Contrast autofocus lands where the most light falls inside a small core, which for
        // lenses with spherical aberration is a sharp centre with a glow around it.
        let start = state.sensorZ
        let step = 0.005 * (spec.maxAperture < 2.5 ? 2 : 1)
        var best = start, bestEnergy = -1.0
        for index in -40...40 {
            let z = start + Double(index) * step
            guard z > last.z + 0.05 else { continue }
            let energy = encircledEnergy(exits, z: z)
            if energy > bestEnergy + 0.5 || (abs(energy - bestEnergy) <= 0.5 && abs(z - start) < abs(best - start)) {
                bestEnergy = energy
                best = z
            }
        }
        if bestEnergy > 0 { state.sensorZ = best }
        return finish(state)
    }

    private func focusedInternally(objectDistance: Double, aperture: ApertureShape, gaps: [LensSpec.FocusGap]) -> FocusState {
        // Gap travel parameter t: 0 at infinity, 1 at the tabulated close distance.
        func state(at t: Double) -> FocusState {
            var adjusted = surfaces
            for gap in gaps where gap.surface >= 1 && gap.surface <= adjusted.count {
                adjusted[gap.surface - 1].thickness = (gap.infinity + (gap.close - gap.infinity) * t) * scale
            }
            var z = 0.0
            for index in adjusted.indices {
                adjusted[index].z = z
                z += adjusted[index].thickness
            }
            var result = makeState(surfaces: adjusted, objectDistance: objectDistance)
            let last = adjusted[adjusted.count - 1]
            result.sensorZ = last.z + last.thickness
            return result
        }
        // Signed focus error at the fixed sensor: positive when the image falls behind it.
        func error(_ t: Double) -> Double? {
            let candidate = state(at: t)
            let last = candidate.surfaces[candidate.surfaces.count - 1]
            guard let rms = leastSquaresFocus(axialExits(state: candidate, aperture: aperture), reference: last.z + 1) else { return nil }
            return rms - candidate.sensorZ
        }
        guard objectDistance.isFinite, objectDistance > 0 else { return finish(state(at: 0)) }
        let maxTravel = 1.6
        let steps = stride(from: 0.0, through: maxTravel, by: 0.1).map { $0 }
        var previous: (t: Double, e: Double)?
        var chosen = maxTravel
        var inRange = false
        for t in steps {
            guard let e = error(t) else { continue }
            if let p = previous, (p.e > 0) != (e > 0) {
                // Secant refinement between the bracketing steps.
                var a = p, b = (t: t, e: e)
                for _ in 0..<6 {
                    let tm = a.t - a.e * (b.t - a.t) / (b.e - a.e)
                    guard let em = error(tm) else { break }
                    if (em > 0) == (a.e > 0) { a = (tm, em) } else { b = (tm, em) }
                    if abs(em) < 1e-4 { break }
                }
                chosen = abs(a.e) < abs(b.e) ? a.t : b.t
                inRange = true
                break
            }
            if t == 0, e <= 0 { chosen = 0; inRange = true; break }
            previous = (t, e)
        }
        var focusedState = state(at: chosen)
        if !inRange {
            // Closer than the focusing group reaches: add extension behind the lens, as an
            // extension tube does, so the chosen subject still comes into focus.
            let last = focusedState.surfaces[focusedState.surfaces.count - 1]
            if let rms = leastSquaresFocus(axialExits(state: focusedState, aperture: aperture), reference: last.z + 1),
               rms > focusedState.sensorZ {
                focusedState.sensorZ = rms
            }
        }
        return finish(focusedState)
    }

    private func makeState(surfaces: [OpticalSurface], objectDistance: Double) -> FocusState {
        let last = surfaces[surfaces.count - 1]
        return FocusState(surfaces: surfaces, sensorZ: last.z + last.thickness,
                          objectDistance: objectDistance, effectiveFocal: focalLength)
    }

    /// Green rays from an on-axis object point across the pupil, after the last surface. The rings
    /// span the stopped-down iris: spanning the open pupil, a small stop let no ring through, the
    /// focus search found nothing and internally focusing lenses ended at the end of their travel.
    private func axialExits(state: FocusState, aperture: ApertureShape) -> [OpticalRay] {
        var exits: [OpticalRay] = []
        let pupilRadius = aperture.boundingRadius * abs(entrancePupilMagnification)
        let rings = 10
        for ring in 0..<rings {
            let r = sqrt((Double(ring) + 0.5) / Double(rings)) * pupilRadius * 0.98
            let spokes = 6 + ring * 2
            for spoke in 0..<spokes {
                let angle = Double(spoke) * 2 * .pi / Double(spokes) + Double(ring) * 0.37
                let ray = objectRay(state: state, fieldAngle: 0, pupilX: r * cos(angle), pupilY: r * sin(angle))
                if let exit = traceToExit(ray, state: state, wavelength: OpticalSystem.greenIndex, aperture: aperture) {
                    exits.append(exit)
                }
            }
        }
        return exits
    }

    private func leastSquaresFocus(_ exits: [OpticalRay], reference: Double) -> Double? {
        var numerator = 0.0, denominator = 0.0
        for exit in exits {
            let d = exit.direction
            let sx = d.x / d.z, sy = d.y / d.z
            let dz = reference - exit.origin.z
            numerator += (exit.origin.x + dz * sx) * sx + (exit.origin.y + dz * sy) * sy
            denominator += sx * sx + sy * sy
        }
        return denominator > 1e-14 ? reference - numerator / denominator : nil
    }

    private func encircledEnergy(_ exits: [OpticalRay], z: Double, core: Double = 0.008) -> Double {
        var energy = 0.0
        for exit in exits {
            let t = (z - exit.origin.z) / exit.direction.z
            let x = exit.origin.x + exit.direction.x * t
            let y = exit.origin.y + exit.direction.y * t
            if x * x + y * y <= core * core { energy += 1 }
        }
        return energy
    }

    /// Effective focal length: image height per unit tan(field angle) for small angles.
    private func finish(_ state: FocusState) -> FocusState {
        var state = state
        let small = 0.004
        if let height = chiefRayHeight(state: state, fieldAngle: small, wavelength: OpticalSystem.greenIndex) {
            let effective = height / tan(small)
            if effective.isFinite, effective > 0 { state.effectiveFocal = effective }
        }
        return state
    }

    // MARK: - Ray tracing

    /// A ray from an object point at `fieldAngle` (below the axis) through the entrance-pupil
    /// plane point (pupilX, pupilY). Infinite distance gives a parallel beam.
    func objectRay(state: FocusState, fieldAngle: Double, pupilX: Double, pupilY: Double) -> OpticalRay {
        let pupil = SIMD3(pupilX, pupilY, entrancePupilZ)
        let start = rayStartZ
        if !state.objectDistance.isFinite || state.objectDistance > 1e7 {
            let direction = SIMD3(0, sin(fieldAngle), cos(fieldAngle))
            let t = (start - pupil.z) / direction.z
            return OpticalRay(origin: pupil + direction * t, direction: direction)
        }
        let s = state.objectDistance
        let object = SIMD3(0, -s * tan(fieldAngle), entrancePupilZ - s)
        let direction = OpticalSystem.normalize(pupil - object)
        let t = (start - object.z) / direction.z
        return OpticalRay(origin: object + direction * max(t, 0), direction: direction)
    }

    /// Plane in front of the first surface where traced rays start.
    var rayStartZ: Double { -max(4, focalLength * 0.3) + min(0, frontSag()) }

    private func frontSag() -> Double {
        let first = surfaces[0]
        let h = min(first.semiDiameter.isFinite ? first.semiDiameter : focalLength * 0.5, focalLength)
        return first.sag(h) ?? 0
    }

    func traceToExit(_ ray: OpticalRay, state: FocusState, wavelength: Int, aperture: ApertureShape?,
                     ignoreSemiDiameters: Bool = false, path: UnsafeMutablePointer<[SIMD3<Double>]>? = nil) -> OpticalRay? {
        var ray = ray
        var n = 1.0
        let lambda = OpticalSystem.wavelengths[wavelength]
        for (index, surface) in state.surfaces.enumerated() {
            guard let hit = OpticalSystem.intersect(ray, surface) else { return nil }
            let h = hypot(hit.point.x, hit.point.y)
            if index == stopIndex {
                if let aperture, aperture.transmission(x: hit.point.x, y: hit.point.y) <= 0 { return nil }
            } else if !ignoreSemiDiameters, h > surface.semiDiameter * 1.0001 {
                return nil
            }
            path?.pointee.append(hit.point)
            let n2 = surface.glass?.index(nanometres: lambda) ?? 1
            guard let direction = OpticalSystem.refract(ray.direction, normal: hit.normal, n1: n, n2: n2) else { return nil }
            ray = OpticalRay(origin: hit.point, direction: direction)
            n = n2
        }
        return ray
    }

    func traceToSensor(_ ray: OpticalRay, state: FocusState, wavelength: Int, aperture: ApertureShape?) -> SIMD3<Double>? {
        guard let exit = traceToExit(ray, state: state, wavelength: wavelength, aperture: aperture) else { return nil }
        let t = (state.sensorZ - exit.origin.z) / exit.direction.z
        guard t.isFinite, t > -1e-9 else { return nil }
        return exit.origin + exit.direction * t
    }

    struct Hit {
        let point: SIMD3<Double>
        let normal: SIMD3<Double>
    }

    static func intersect(_ ray: OpticalRay, _ surface: OpticalSurface) -> Hit? {
        let o = SIMD3(ray.origin.x, ray.origin.y, ray.origin.z - surface.z)
        let d = ray.direction
        let c = surface.curvature
        let k1 = 1 + surface.conic
        // Conic intersection (stable root that stays near the vertex as c -> 0).
        let a = c * (d.x * d.x + d.y * d.y + k1 * d.z * d.z)
        let b = c * (o.x * d.x + o.y * d.y + k1 * o.z * d.z) - d.z
        let cc = c * (o.x * o.x + o.y * o.y + k1 * o.z * o.z) - 2 * o.z
        let discriminant = b * b - a * cc
        guard discriminant >= 0 else { return nil }
        let denominator = -b + sqrt(discriminant)
        guard abs(denominator) > 1e-300 else { return nil }
        var t = cc / denominator
        if surface.hasAspheric {
            // Newton iterations on z - sag(h) = 0, starting from the conic solution.
            for _ in 0..<12 {
                let p = o + d * t
                let h = hypot(p.x, p.y)
                guard let sag = surface.sag(h), let slope = surface.sagSlope(h) else { return nil }
                let f = p.z - sag
                let dh = h > 1e-12 ? (p.x * d.x + p.y * d.y) / h : 0
                let df = d.z - slope * dh
                guard abs(df) > 1e-12 else { return nil }
                let step = f / df
                t -= step
                if abs(step) < 1e-10 { break }
            }
        }
        guard t.isFinite else { return nil }
        let p = o + d * t
        let h = hypot(p.x, p.y)
        guard let slope = surface.sagSlope(h) else { return nil }
        var normal = h > 1e-12 ? SIMD3(-slope * p.x / h, -slope * p.y / h, 1) : SIMD3(0, 0, 1)
        normal = normalize(normal)
        if normal.x * d.x + normal.y * d.y + normal.z * d.z > 0 { normal = -normal }
        return Hit(point: SIMD3(p.x, p.y, p.z + surface.z), normal: normal)
    }

    static func refract(_ d: SIMD3<Double>, normal: SIMD3<Double>, n1: Double, n2: Double) -> SIMD3<Double>? {
        let ratio = n1 / n2
        let cosine = -(normal.x * d.x + normal.y * d.y + normal.z * d.z)
        let k = 1 - ratio * ratio * (1 - cosine * cosine)
        guard k >= 0 else { return nil }
        return normalize(d * ratio + normal * (ratio * cosine - sqrt(k)))
    }

    static func normalize(_ v: SIMD3<Double>) -> SIMD3<Double> {
        let length = (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot()
        return length > 1e-300 ? v / length : SIMD3(0, 0, 1)
    }

    // MARK: - Clear apertures

    /// Fills in semi-diameters the source does not publish, following common design practice:
    /// every surface passes the full axial beam and the corner chief ray; around that chief
    /// ray it keeps a fraction of the corner beam, so fast lenses vignette their corners the
    /// way real ones do (about two stops at f/1.4) while slow lenses barely vignette. Curved
    /// surfaces stop at 87 % of their radius, roughly the 60° edge slope opticians can grind.
    private mutating func assignSemiDiameters() {
        let state = makeState(surfaces: surfaces, objectDistance: .infinity)
        let count = surfaces.count
        var targets: [(Double, Double)] = [(0, 0)]
        for ring in 1...6 {
            let r = openStopRadius * Double(ring) / 6 * 0.999
            let spokes = ring * 8
            for spoke in 0..<spokes {
                let a = 2 * Double.pi * Double(spoke) / Double(spokes)
                targets.append((r * cos(a), r * sin(a)))
            }
        }
        func heights(fieldAngle: Double, target: (Double, Double)) -> [Double]? {
            guard let pupil = aim(state: state, fieldAngle: fieldAngle, stopX: target.0, stopY: target.1) else { return nil }
            var path: [SIMD3<Double>] = []
            let ray = objectRay(state: state, fieldAngle: fieldAngle, pupilX: pupil.x, pupilY: pupil.y)
            guard traceToExit(ray, state: state, wavelength: OpticalSystem.greenIndex, aperture: nil,
                              ignoreSemiDiameters: true, path: &path) != nil, path.count >= count else { return nil }
            return path.prefix(count).map { hypot($0.x, $0.y) }
        }
        var axial = [Double](repeating: 0, count: count)
        for target in targets {
            guard let h = heights(fieldAngle: 0, target: target) else { continue }
            for i in 0..<count { axial[i] = max(axial[i], h[i]) }
        }
        let corner = maximumFieldAngle
        var chief = heights(fieldAngle: corner, target: (0, 0)) ?? [Double](repeating: 0, count: count)
        var outer = chief
        for target in targets {
            guard let h = heights(fieldAngle: corner, target: target) else { continue }
            for i in 0..<count { outer[i] = max(outer[i], h[i]) }
        }
        if chief.allSatisfy({ $0 == 0 }) { chief = outer }
        let keep = min(max(0.1 + (spec.maxAperture - 1.4) * 0.5, 0.1), 1)
        for i in 0..<count where surfaces[i].semiDiameter.isInfinite && !surfaces[i].isStop {
            var sd = chief[i] + keep * max(outer[i] - chief[i], 0)
            let c = abs(surfaces[i].curvature)
            if c > 0 { sd = min(sd, 0.87 / c) }
            sd = max(sd, axial[i] * 1.04)
            surfaces[i].semiDiameter = sd > 0 ? sd : max(openStopRadius, focalLength * 0.25)
        }
    }

    /// Entrance-pupil coordinates of the ray from `fieldAngle` that crosses the stop
    /// plane at (stopX, stopY), found by Newton iteration from the paraxial guess.
    func aim(state: FocusState, fieldAngle: Double, stopX: Double, stopY: Double) -> SIMD2<Double>? {
        let m = entrancePupilMagnification
        var p = SIMD2(stopX * m, stopY * m)
        func stopHit(_ q: SIMD2<Double>) -> SIMD2<Double>? {
            var path: [SIMD3<Double>] = []
            let ray = objectRay(state: state, fieldAngle: fieldAngle, pupilX: q.x, pupilY: q.y)
            _ = traceToExit(ray, state: state, wavelength: OpticalSystem.greenIndex, aperture: nil,
                            ignoreSemiDiameters: true, path: &path)
            guard path.count > stopIndex else { return nil }
            return SIMD2(path[stopIndex].x, path[stopIndex].y)
        }
        let h = max(openStopRadius * 1e-4, 1e-6)
        for _ in 0..<10 {
            guard let hit = stopHit(p) else { return nil }
            let error = hit - SIMD2(stopX, stopY)
            if abs(error.x) + abs(error.y) < openStopRadius * 1e-6 { return p }
            guard let hx = stopHit(p + SIMD2(h, 0)), let hy = stopHit(p + SIMD2(0, h)) else { return nil }
            let j11 = (hx.x - hit.x) / h, j21 = (hx.y - hit.y) / h
            let j12 = (hy.x - hit.x) / h, j22 = (hy.y - hit.y) / h
            let det = j11 * j22 - j12 * j21
            guard abs(det) > 1e-12 else { return nil }
            p -= SIMD2((j22 * error.x - j12 * error.y) / det, (-j21 * error.x + j11 * error.y) / det)
        }
        guard let hit = stopHit(p), abs(hit.x - stopX) + abs(hit.y - stopY) < openStopRadius * 1e-3 else { return nil }
        return p
    }

    /// Height of the green chief ray on the sensor, the reference point for a field.
    func chiefRayHeight(state: FocusState, fieldAngle: Double, wavelength: Int) -> Double? {
        guard let pupil = aim(state: state, fieldAngle: fieldAngle, stopX: 0, stopY: 0) else { return nil }
        let ray = objectRay(state: state, fieldAngle: fieldAngle, pupilX: pupil.x, pupilY: pupil.y)
        guard let exit = traceToExit(ray, state: state, wavelength: wavelength, aperture: nil,
                                     ignoreSemiDiameters: true) else { return nil }
        let t = (state.sensorZ - exit.origin.z) / exit.direction.z
        return exit.origin.y + exit.direction.y * t
    }

    // MARK: - Diagram

    struct Diagram: Sendable {
        let surfaces: [[CGPoint]]
        let rays: [(field: Double, points: [CGPoint])]
        let sensorZ: Double
        let halfDiagonal: Double
    }

    func diagram(state: FocusState, aperture: ApertureShape) -> Diagram {
        let outlines: [[CGPoint]] = state.surfaces.map { surface in
            let limit = surface.isStop ? aperture.openRadius : surface.semiDiameter
            return stride(from: -limit, through: limit, by: max(limit / 12, 1e-3)).compactMap { h in
                guard let sag = surface.sag(abs(h)) else { return nil }
                return CGPoint(x: surface.z + sag, y: h)
            }
        }
        var rays: [(Double, [CGPoint])] = []
        let pupilRadius = openStopRadius * abs(entrancePupilMagnification)
        for field in [0.0, 0.7, 1.0] {
            for sample in stride(from: -0.9, through: 0.9, by: 0.3) {
                var path: [SIMD3<Double>] = []
                let ray = objectRay(state: state, fieldAngle: maximumFieldAngle * field,
                                    pupilX: 0, pupilY: sample * pupilRadius * (field == 0 ? 1 : 1.25))
                path.append(ray.origin)
                guard let exit = traceToExit(ray, state: state, wavelength: OpticalSystem.greenIndex,
                                             aperture: aperture, path: &path) else { continue }
                let t = (state.sensorZ - exit.origin.z) / exit.direction.z
                path.append(exit.origin + exit.direction * t)
                rays.append((field, path.map { CGPoint(x: $0.z, y: $0.y) }))
            }
        }
        return Diagram(surfaces: outlines, rays: rays, sensorZ: state.sensorZ, halfDiagonal: halfDiagonal)
    }
}
