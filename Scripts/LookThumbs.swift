import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

// Renders the app's look thumbnails and the welcome screen's before/after image
// from a synthetic scene: a flower at 1.2 m in front of night lights 30 m away.
// Usage: look-thumbs <catalog.json> <lens.metallib> <out-dir>
@main
struct LookThumbs {
    struct Look { let id: String; let lens: String; let control: Double }

    // Keep in step with App/LensLooks.swift.
    static let looks: [Look] = [
        Look(id: "natural", lens: "zeiss-planar-50-f1.4", control: 0),
        Look(id: "portrait", lens: "canon-rf-85-f1.2l", control: 0),
        Look(id: "dreamy", lens: "canon-50-f0.95", control: 0),
        Look(id: "swirl", lens: "helios-44-2-58-f2", control: 0),
        Look(id: "night", lens: "nikon-z-58-f0.95-noct", control: 0),
        Look(id: "silky", lens: "minolta-stf-135-f2.8", control: 0),
        Look(id: "glow", lens: "canon-ef-135-f2.8-soft", control: 0.6),
        Look(id: "movie", lens: "cooke-speed-panchro-75-f2", control: 0),
        Look(id: "vintage", lens: "zeiss-sonnar-50-f1.5", control: 0),
        Look(id: "melt", lens: "canon-ef-200-f1.8l", control: 0),
    ]

    static let width = 2400, height = 1600
    static let flowerCenter = CGPoint(x: 1200, y: 760)

    static func main() async throws {
        let a = CommandLine.arguments
        let lenses = LensCatalog.decode(try Data(contentsOf: URL(fileURLWithPath: a[1])))
        let outDir = URL(fileURLWithPath: a[3], isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let only = a.count > 4 ? Set(a[4].split(separator: ",").map(String.init)) : nil

        let scene = makeScene()
        let depth = makeDepth()
        let photo = LensPhoto(image: scene, focalLength35mm: 35, aperture: nil, developed: nil)
        guard let device = MTLCreateSystemDefaultDevice() else { fatalError("no Metal") }
        let renderer = LensRenderer(library: try device.makeLibrary(URL: URL(fileURLWithPath: a[2])))
        let focus = CGPoint(x: flowerCenter.x / Double(width), y: flowerCenter.y / Double(height))

        // "lenses": one thumbnail per catalogue lens, wide open, for the All lenses list.
        if only?.contains("lenses") == true {
            for lens in lenses {
                let request = LensRenderRequest(lensID: lens.id, aperture: lens.maxAperture, focus: focus,
                                                matchFieldOfView: false, control: 0)
                let result = try await renderer.render(photo: photo, depthMap: depth, metricScale: 1, lens: lens,
                                                       request: request, quality: .preview)
                let image = result.image
                let side = image.height
                let square = image.cropping(to: CGRect(x: (image.width - side) / 2, y: 0, width: side, height: side))!
                try jpeg(resize(square, width: 192, height: 192), quality: 0.84)
                    .write(to: outDir.appendingPathComponent("lens-\(lens.id).jpg"))
                print(lens.id)
            }
            return
        }

        for look in looks where only == nil || only!.contains(look.id) {
            guard let lens = lenses.first(where: { $0.id == look.lens }) else { print("missing \(look.lens)"); continue }
            let request = LensRenderRequest(lensID: lens.id, aperture: lens.maxAperture, focus: focus,
                                            matchFieldOfView: false, control: look.control)
            let start = Date()
            let result = try await renderer.render(photo: photo, depthMap: depth, metricScale: 1, lens: lens,
                                                   request: request, quality: .preview)
            let image = result.image
            // Square around the flower.
            let side = image.height
            let x = (image.width - side) / 2
            let square = image.cropping(to: CGRect(x: x, y: 0, width: side, height: side))!
            try jpeg(resize(square, width: 240, height: 240), quality: 0.84)
                .write(to: outDir.appendingPathComponent("look-\(look.id).jpg"))
            try jpeg(resize(image, width: 1200, height: 800), quality: 0.9)
                .write(to: outDir.appendingPathComponent("full-\(look.id).jpg"))
            print(String(format: "%@ %@ f/%.2f %.0f ms", look.id, lens.id, lens.maxAperture, Date().timeIntervalSince(start) * 1000))
            if look.id == "night" {
                try jpeg(beforeAfter(before: scene, after: image), quality: 0.88)
                    .write(to: outDir.appendingPathComponent("hero.jpg"))
            }
        }
    }

    /// Left half untouched, right half through the lens, with a thin divider.
    static func beforeAfter(before: CGImage, after: CGImage) -> CGImage {
        let w = 1200, h = 800
        let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.interpolationQuality = .high
        context.draw(after, in: CGRect(x: 0, y: 0, width: w, height: h))
        context.saveGState()
        context.clip(to: CGRect(x: 0, y: 0, width: w / 2, height: h))
        context.draw(before, in: CGRect(x: 0, y: 0, width: w, height: h))
        context.restoreGState()
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.9))
        context.fill(CGRect(x: w / 2 - 1, y: 0, width: 3, height: h))
        return context.makeImage()!
    }

    // MARK: - Scene

    static func makeScene() -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        // Top-left origin.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)

        let sky = CGGradient(colorsSpace: space, colors: [
            CGColor(srgbRed: 0.04, green: 0.05, blue: 0.14, alpha: 1),
            CGColor(srgbRed: 0.13, green: 0.08, blue: 0.17, alpha: 1),
            CGColor(srgbRed: 0.09, green: 0.06, blue: 0.09, alpha: 1),
        ] as CFArray, locations: [0, 0.78, 1])!
        context.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: height), options: [])

        var seed: UInt64 = 0x5EED_1234
        func random() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        let warm: [(Double, Double, Double)] = [(1, 0.84, 0.58), (1, 0.74, 0.42), (1, 0.93, 0.78), (1, 0.62, 0.32)]
        let cool: [(Double, Double, Double)] = [(0.62, 0.8, 1), (1, 0.55, 0.72), (0.7, 1, 0.85)]
        // Distant lights: a dense band like a lit street or string lights.
        for index in 0..<420 {
            let x = random() * Double(width)
            let band = random()
            let y = Double(height) * (0.06 + 0.68 * band * band)
            let r = 2.2 + random() * 3.2
            let c = index % 6 == 0 ? cool[Int(random() * Double(cool.count)) % cool.count]
                                   : warm[Int(random() * Double(warm.count)) % warm.count]
            context.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1))
            context.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        }
        drawFlower(in: context, mask: false)
        return context.makeImage()!
    }

    static func drawFlower(in context: CGContext, mask: Bool) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        func fill(_ r: Double, _ g: Double, _ b: Double) {
            if mask { context.setFillColor(gray: 1, alpha: 1) } else { context.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1)) }
        }
        let center = flowerCenter
        // Stem and leaf.
        let stem = CGMutablePath()
        stem.move(to: CGPoint(x: center.x - 6, y: center.y + 40))
        stem.addCurve(to: CGPoint(x: center.x + 40, y: CGFloat(height) + 10),
                      control1: CGPoint(x: center.x - 30, y: center.y + 300),
                      control2: CGPoint(x: center.x + 60, y: center.y + 520))
        context.saveGState()
        context.addPath(stem)
        if mask { context.setStrokeColor(gray: 1, alpha: 1) } else { context.setStrokeColor(CGColor(srgbRed: 0.2, green: 0.42, blue: 0.2, alpha: 1)) }
        context.setLineWidth(18)
        context.setLineCap(.round)
        context.strokePath()
        context.restoreGState()

        context.saveGState()
        context.translateBy(x: center.x + 10, y: center.y + 430)
        context.rotate(by: -0.7)
        fill(0.24, 0.5, 0.24)
        context.fillEllipse(in: CGRect(x: 0, y: -38, width: 230, height: 76))
        context.restoreGState()

        // Petals.
        let petals = 11
        for index in 0..<petals {
            let angle = Double(index) / Double(petals) * 2 * .pi + 0.2
            context.saveGState()
            context.translateBy(x: center.x, y: center.y)
            context.rotate(by: angle)
            let petal = CGRect(x: 40, y: -42, width: 200, height: 84)
            if mask {
                fill(1, 1, 1)
                context.fillEllipse(in: petal)
            } else {
                context.addEllipse(in: petal)
                context.clip()
                let gradient = CGGradient(colorsSpace: space, colors: [
                    CGColor(srgbRed: 1, green: 0.78, blue: 0.86, alpha: 1),
                    CGColor(srgbRed: 0.95, green: 0.42, blue: 0.62, alpha: 1),
                    CGColor(srgbRed: 0.7, green: 0.2, blue: 0.42, alpha: 1),
                ] as CFArray, locations: [0, 0.55, 1])!
                context.drawLinearGradient(gradient, start: CGPoint(x: 40, y: 0), end: CGPoint(x: 240, y: 0), options: [])
            }
            context.restoreGState()
        }
        // Centre disc with a bright highlight that glowing lenses bloom.
        fill(0.95, 0.66, 0.16)
        context.fillEllipse(in: CGRect(x: center.x - 58, y: center.y - 58, width: 116, height: 116))
        if !mask {
            context.setFillColor(CGColor(srgbRed: 1, green: 0.86, blue: 0.4, alpha: 1))
            context.fillEllipse(in: CGRect(x: center.x - 40, y: center.y - 44, width: 70, height: 66))
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 0.95, alpha: 1))
            context.fillEllipse(in: CGRect(x: center.x - 22, y: center.y - 30, width: 18, height: 14))
        }
    }

    /// Inverse depth in 1/m: lights 30 m away, a ground plane, the flower at 1.2 m.
    static func makeDepth() -> DepthMap {
        let dw = 600, dh = 400
        var maskBytes = [UInt8](repeating: 0, count: dw * dh)
        let mask = CGContext(data: &maskBytes, width: dw, height: dh, bitsPerComponent: 8, bytesPerRow: dw,
                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        mask.translateBy(x: 0, y: CGFloat(dh))
        mask.scaleBy(x: CGFloat(dw) / CGFloat(width), y: -CGFloat(dh) / CGFloat(height))
        drawFlower(in: mask, mask: true)
        var inverse = [Float](repeating: 1 / 30, count: dw * dh)
        let horizon = 0.8
        for y in 0..<dh {
            let ny = (Double(y) + 0.5) / Double(dh)
            for x in 0..<dw {
                var value = 1.0 / 30
                if ny > horizon { value += (ny - horizon) / (1 - horizon) * (1 / 3.0 - 1 / 30.0) }
                // Rows in the bitmap run top to bottom.
                if maskBytes[y * dw + x] > 127 { value = 1 / 1.2 }
                inverse[y * dw + x] = Float(value)
            }
        }
        return DepthMap(width: dw, height: dh, inverseDepth: inverse, predictionMilliseconds: 0)
    }

    // MARK: - Output

    static func resize(_ image: CGImage, width: Int, height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    static func jpeg(_ image: CGImage, quality: Double) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }
}
