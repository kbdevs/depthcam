import CoreGraphics
import Foundation
import ImageIO
import simd

/// Effects that come with a film preset. Each runs from 0 (none) to 1, except grain size.
struct FilmEffects: Codable, Hashable, Sendable {
    var grain = 0.0
    /// 1 is 35 mm film at ISO 400; smaller is finer.
    var grainSize = 1.0
    /// Red-orange glow around bright lights, from light bouncing off the film base.
    var halation = 0.0
    /// Soft glow of the highlights, like a diffusion filter.
    var bloom = 0.0
    var vignette = 0.0

    static let none = FilmEffects()
}

enum FilmCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case basics, colorFilm, slideFilm, blackAndWhite, instant, cinema, creative

    var id: String { rawValue }

    var title: String {
        switch self {
        case .basics: "Basics"
        case .colorFilm: "Colour film"
        case .slideFilm: "Slide film"
        case .blackAndWhite: "Black and white"
        case .instant: "Instant"
        case .cinema: "Cinema"
        case .creative: "Creative"
        }
    }
}

/// A one-tap look: a film colour table plus the grain, glow and corners that go with it.
struct FilmPreset: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let category: FilmCategory
    let description: String
    /// Colour table in the Presets folder, or nil for the plain developed photo.
    var lut: String?
    var effects: FilmEffects
    /// Who made the colour table and its licence, shown in the catalogue.
    var credit: String?

    var isMonochrome: Bool { category == .blackAndWhite }
}

/// How a photo is developed before the preset's colour: the iPhone's processed photos are already
/// tone mapped, so they get a gentle curve; raw light gets a proper film curve.
struct FilmTone: Sendable, Equatable {
    var contrastShadows: Double
    var contrastHighlights: Double
    var saturation: Double
    var knee: Double

    static let raw = FilmTone(contrastShadows: 1.2, contrastHighlights: 1.15, saturation: 1.0, knee: 1.0)
    static let processed = FilmTone(contrastShadows: 1.06, contrastHighlights: 1.0, saturation: 0.94, knee: 2.0)
}

/// A 3D colour table for display-referred sRGB: `size`³ entries, red changing fastest.
struct ColorCube: Sendable {
    let size: Int
    let values: [SIMD3<Float>]

    /// Loads a table stored as a PNG strip: blue slices side by side, red across, green down.
    init?(stripURL url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let size = image.height
        guard size >= 2, image.width == size * size,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: size, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data else { return nil }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: size))
        let bytes = data.bindMemory(to: UInt8.self, capacity: image.width * size * 4)
        var values = [SIMD3<Float>](repeating: .zero, count: size * size * size)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let offset = (g * image.width + b * size + r) * 4
                    values[(b * size + g) * size + r] = SIMD3(Float(bytes[offset]), Float(bytes[offset + 1]),
                                                              Float(bytes[offset + 2])) / 255
                }
            }
        }
        self.size = size
        self.values = values
    }

    func apply(_ color: SIMD3<Float>) -> SIMD3<Float> {
        let n = Float(size - 1)
        let p = simd_clamp(color, SIMD3(repeating: 0), SIMD3(repeating: 1)) * n
        let i0 = SIMD3<Int>(Int(min(p.x, n - 1)), Int(min(p.y, n - 1)), Int(min(p.z, n - 1)))
        let f = p - SIMD3<Float>(Float(i0.x), Float(i0.y), Float(i0.z))
        func at(_ r: Int, _ g: Int, _ b: Int) -> SIMD3<Float> { values[(b * size + g) * size + r] }
        let c00 = simd_mix(at(i0.x, i0.y, i0.z), at(i0.x + 1, i0.y, i0.z), SIMD3(repeating: f.x))
        let c10 = simd_mix(at(i0.x, i0.y + 1, i0.z), at(i0.x + 1, i0.y + 1, i0.z), SIMD3(repeating: f.x))
        let c01 = simd_mix(at(i0.x, i0.y, i0.z + 1), at(i0.x + 1, i0.y, i0.z + 1), SIMD3(repeating: f.x))
        let c11 = simd_mix(at(i0.x, i0.y + 1, i0.z + 1), at(i0.x + 1, i0.y + 1, i0.z + 1), SIMD3(repeating: f.x))
        return simd_mix(simd_mix(c00, c10, SIMD3(repeating: f.y)), simd_mix(c01, c11, SIMD3(repeating: f.y)),
                        SIMD3(repeating: f.z))
    }
}

enum FilmPresets {
    private struct Catalog: Decodable {
        let featured: [String]
        let presets: [FilmPreset]
    }

    /// The photo with the iPhone's processing taken off and nothing added.
    static let natural = FilmPreset(id: "natural", name: "Natural", category: .basics,
                                    description: "Your photo without the iPhone's processing: softer highlights, truer colour.",
                                    lut: nil, effects: .none, credit: nil)

    private static let catalog: Catalog = {
        guard let url = folder?.appendingPathComponent("presets.json"),
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(Catalog.self, from: data) else {
            return Catalog(featured: [], presets: [])
        }
        return catalog
    }()

    /// Every preset, Natural first.
    static let all: [FilmPreset] = [natural] + catalog.presets

    /// The presets shown in the strip under the photo; the rest are in the catalogue.
    static let featured: [FilmPreset] = [natural] + catalog.featured.compactMap { id in catalog.presets.first { $0.id == id } }

    static func preset(id: String) -> FilmPreset? { all.first { $0.id == id } }

    /// The Presets folder in the app, or the folder in `DEPTHLENS_PRESETS` for tools run on a Mac.
    static var folder: URL? {
        if let path = ProcessInfo.processInfo.environment["DEPTHLENS_PRESETS"] { return URL(fileURLWithPath: path, isDirectory: true) }
        return Bundle.main.url(forResource: "Presets", withExtension: nil)
    }

    private static let cubes = CubeStore()

    static func cube(for preset: FilmPreset) -> ColorCube? {
        guard let name = preset.lut else { return nil }
        return cubes.cube(named: name)
    }

    private final class CubeStore: @unchecked Sendable {
        private let lock = NSLock()
        private var cache: [String: ColorCube] = [:]

        func cube(named name: String) -> ColorCube? {
            lock.lock()
            defer { lock.unlock() }
            if let cube = cache[name] { return cube }
            guard let url = FilmPresets.folder?.appendingPathComponent("luts").appendingPathComponent(name),
                  let cube = ColorCube(stripURL: url) else { return nil }
            if cache.count > 24 { cache.removeAll() }
            cache[name] = cube
            return cube
        }
    }
}

/// Small linear-light copy of the developed photo, for preset previews.
struct LinearThumbnail: Sendable {
    let width: Int
    let height: Int
    /// Linear light, sRGB primaries, row by row from the top.
    let pixels: [SIMD3<Float>]
}

/// The develop step of the GPU's film path (`filmTone` and `filmFinish` in LensKernel.metal) on
/// the CPU, without bloom, halation and grain, for the preset cards.
enum FilmDeveloper {
    static func tone(_ color: SIMD3<Float>, tone: FilmTone) -> SIMD3<Float> {
        let weights = SIMD3<Float>(0.2126, 0.7152, 0.0722)
        let luma = simd_dot(color, weights)
        var c = luma + (color - luma) * Float(tone.saturation)
        let low = c.min()
        if low < 0 {
            let l = max(luma, 1e-5)
            c = l + (c - l) * (l / max(l - low, 1e-5))
        }
        let white: Float = 2.4739312
        let knee = min(Float(tone.knee), white - 0.25)
        var result = SIMD3<Float>()
        for i in 0..<3 {
            var x = log2(max(c[i], 1e-6) / 0.18)
            x *= x < 0 ? Float(tone.contrastShadows) : Float(tone.contrastHighlights)
            if x > knee { x = knee + (white - knee) * tanh((x - knee) / (white - knee)) }
            result[i] = 0.18 * exp2(x)
        }
        return result
    }

    static func encode(_ v: Float) -> Float {
        let x = min(max(v, 0), 1)
        return x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055
    }

    /// Square previews of the thumbnail through each preset, keyed by preset id.
    static func previews(of thumbnail: LinearThumbnail, tone: FilmTone, presets: [FilmPreset],
                         side: Int = 132) -> [String: CGImage] {
        let crop = min(thumbnail.width, thumbnail.height)
        guard crop > 0 else { return [:] }
        let x0 = (thumbnail.width - crop) / 2, y0 = (thumbnail.height - crop) / 2
        // Develop once, then grade per preset.
        var developed = [SIMD3<Float>](repeating: .zero, count: side * side)
        for y in 0..<side {
            for x in 0..<side {
                let sx = x0 + min(crop - 1, Int((Double(x) + 0.5) * Double(crop) / Double(side)))
                let sy = y0 + min(crop - 1, Int((Double(y) + 0.5) * Double(crop) / Double(side)))
                let shown = FilmDeveloper.tone(thumbnail.pixels[sy * thumbnail.width + sx], tone: tone)
                developed[y * side + x] = SIMD3(encode(shown.x), encode(shown.y), encode(shown.z))
            }
        }
        var previews: [String: CGImage] = [:]
        for preset in presets {
            let cube = FilmPresets.cube(for: preset)
            var bytes = [UInt8](repeating: 255, count: side * side * 4)
            let vignette = Float(preset.effects.vignette)
            for y in 0..<side {
                for x in 0..<side {
                    var c = developed[y * side + x]
                    if vignette > 0 {
                        let dx = (Float(x) + 0.5) / Float(side) * 2 - 1, dy = (Float(y) + 0.5) / Float(side) * 2 - 1
                        let r = (dx * dx + dy * dy).squareRoot() / Float(2).squareRoot()
                        let t = min(max((r - 0.2) / 0.85, 0), 1)
                        let v = t * t * (3 - 2 * t)
                        // The darkening happens to light, before the encode; close enough on encoded values.
                        c *= pow(1 - vignette * 0.85 * v * v, 1 / 2.2)
                    }
                    if let cube { c = cube.apply(c) }
                    let o = (y * side + x) * 4
                    bytes[o] = UInt8(min(max(c.x, 0), 1) * 255 + 0.5)
                    bytes[o + 1] = UInt8(min(max(c.y, 0), 1) * 255 + 0.5)
                    bytes[o + 2] = UInt8(min(max(c.z, 0), 1) * 255 + 0.5)
                }
            }
            if let image = makeImage(bytes, side: side) { previews[preset.id] = image }
        }
        return previews
    }

    private static func makeImage(_ bytes: [UInt8], side: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
