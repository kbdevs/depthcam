import Foundation

/// One real lens: its production specs and the patent prescription it follows.
struct LensSpec: Codable, Identifiable, Hashable, Sendable {
    struct Source: Codable, Hashable, Sendable {
        let patent: String?
        let example: String?
        let url: String?
        let inventors: String?
        let notes: String?
    }

    struct Surface: Codable, Hashable, Sendable {
        let r: Double
        let d: Double
        let nd: Double?
        let vd: Double?
        let stop: Bool?
        let sd: Double?
        let k: Double?
        /// Aspheric coefficients keyed by power of the radial height ("4", "6", ...).
        let a: [String: Double]?
        /// Absorption per unit length of the glass after the surface (apodization elements).
        let absorb: Double?
    }

    struct Design: Codable, Hashable, Sendable {
        let focalLength: Double
        let fNumber: Double?
        let halfField: Double?
        let surfaces: [Surface]
    }

    /// A spacing that changes with focus distance (internal or floating focus).
    struct FocusGap: Codable, Hashable, Sendable {
        let surface: Int
        let infinity: Double
        let close: Double
        let closeDistance: Double
    }

    /// A mechanical control that moves lens groups (soft focus, defocus control).
    struct Control: Codable, Hashable, Sendable {
        struct Offset: Codable, Hashable, Sendable {
            let surface: Int
            let delta: Double
        }
        let name: String
        let lowLabel: String
        let highLabel: String
        let positive: [Offset]
        let negative: [Offset]?

        var isTwoWay: Bool { !(negative ?? []).isEmpty }
    }

    /// Optional rendering traits that a prescription alone does not describe.
    struct Character: Codable, Hashable, Sendable {
        /// Gaussian pupil transmission for apodized lenses: T(r) = exp(-apodization * (r / R)^2).
        let apodization: Double?
        /// Veiling glare as a fraction of mean scene luminance (uncoated lenses scatter more).
        let glare: Double?
        /// Squeeze factor for anamorphic lenses (horizontal compression of the bokeh).
        let anamorphic: Double?
    }

    let id: String
    let maker: String
    let name: String
    let year: Int?
    let category: String
    let format: String
    let focalLength: Double
    let maxAperture: Double
    let minAperture: Double?
    let blades: Int?
    let bladeCurvature: Double?
    let closeFocus: Double?
    let focusing: String?
    let elements: String?
    let look: String?
    let source: Source
    let design: Design
    let focusGaps: [FocusGap]?
    let character: Character?
    let control: Control?

    var displayName: String { "\(maker) \(name)" }

    var sensor: SensorFormat { SensorFormat(id: format) }

    /// Full-stop and third-stop apertures from wide open to the smallest stop.
    var apertures: [Double] {
        let stops: [Double] = [0.95, 1.0, 1.1, 1.2, 1.4, 1.5, 1.7, 1.8, 2.0, 2.2, 2.5, 2.8, 3.2, 3.5, 4.0,
                               4.5, 5.0, 5.6, 6.3, 7.1, 8.0, 9.0, 10, 11, 13, 14, 16, 18, 20, 22]
        let smallest = minAperture ?? 16
        return [maxAperture] + stops.filter { $0 > maxAperture * 1.04 && $0 <= smallest + 0.01 }
    }

    /// The apertures shown as quick choices: wide open and the standard full stops.
    var quickApertures: [Double] {
        let full: [Double] = [1.4, 2.0, 2.8, 4.0, 5.6, 8.0, 11, 16]
        let smallest = minAperture ?? 16
        return [maxAperture] + full.filter { $0 > maxAperture * 1.04 && $0 <= min(smallest, 8.0) + 0.01 }
    }

    var categoryInfo: LensCategory { LensCategory(rawValue: category) ?? .special }

    var focalLabel: String {
        "\(focalLength.formatted(.number.precision(.fractionLength(0...1)))) mm"
    }

    var specLine: String {
        var parts = [focalLabel, LensSpec.apertureLabel(maxAperture)]
        if sensor.id != "35mm" { parts.append(sensor.label) }
        if let year { parts.append(String(year)) }
        return parts.joined(separator: " · ")
    }

    static func apertureLabel(_ aperture: Double) -> String {
        let whole = abs(aperture - aperture.rounded()) < 0.001
        let digits = whole && aperture >= 2 ? 0...0 : 1...2
        return "f/\(aperture.formatted(.number.precision(.fractionLength(digits))))"
    }
}

enum LensCategory: String, CaseIterable, Identifiable, Sendable {
    case normal, wide, portrait, tele, vintage, soft, cine, mediumFormat = "medium-format", special

    var id: String { rawValue }

    var title: String {
        switch self {
        case .normal: "Everyday"
        case .wide: "Wide"
        case .portrait: "Portrait"
        case .tele: "Telephoto"
        case .vintage: "Vintage"
        case .soft: "Soft focus"
        case .cine: "Cinema"
        case .mediumFormat: "Medium format"
        case .special: "Special"
        }
    }
}

struct SensorFormat: Hashable, Sendable {
    let id: String
    let width: Double
    let height: Double
    let label: String

    var diagonal: Double { hypot(width, height) }

    init(id: String) {
        self.id = id
        switch id {
        case "apsc": (width, height, label) = (23.5, 15.6, "APS-C")
        case "44x33": (width, height, label) = (43.8, 32.9, "44 × 33")
        case "645": (width, height, label) = (56, 41.5, "645")
        case "6x6": (width, height, label) = (56, 56, "6 × 6")
        case "6x7": (width, height, label) = (70, 56, "6 × 7")
        case "s35": (width, height, label) = (24.9, 18.7, "Super 35")
        default: (width, height, label) = (36, 24, "35 mm")
        }
    }

    /// Focal length that gives the same diagonal field of view on 35 mm film.
    func equivalentFocalLength(_ focalLength: Double) -> Double {
        focalLength * hypot(36, 24) / diagonal
    }
}

enum LensCatalog {
    static let all: [LensSpec] = load()

    static func lens(id: String) -> LensSpec? { all.first { $0.id == id } }

    static var defaultLens: LensSpec? {
        lens(id: "zeiss-planar-50-f1.4") ?? all.first
    }

    static func load(bundle: Bundle = .main) -> [LensSpec] {
        guard let url = bundle.url(forResource: "LensCatalog", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return decode(data)
    }

    static func decode(_ data: Data) -> [LensSpec] {
        guard let lenses = try? JSONDecoder().decode([LensSpec].self, from: data) else { return [] }
        return lenses.sorted { ($0.category, $0.maker, $0.focalLength, $0.name) < ($1.category, $1.maker, $1.focalLength, $1.name) }
    }
}
