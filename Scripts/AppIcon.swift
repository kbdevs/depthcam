import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Draws Depth Lens's app icon: a flower in sharp focus inside the app's yellow focus box, with
// night lights melting into bokeh behind it, as in the welcome screen's example.
// Writes AppIcon.png (also used for dark mode), AppIcon-tinted.png (grayscale, for tinted home
// screens) and preview.png (the icon at home-screen sizes).
// Usage: swiftc -O -parse-as-library -o .work/app-icon Scripts/AppIcon.swift && .work/app-icon App/Assets.xcassets/AppIcon.appiconset
@main
struct AppIcon {
    static let side = 1024
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    /// The app's viewfinder yellow (Studio.accent).
    static let accent = RGB(1.0, 0.8, 0.12)

    struct RGB {
        var r, g, b: CGFloat
        init(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) { self.r = r; self.g = g; self.b = b }
        init(hex: UInt32) {
            r = CGFloat((hex >> 16) & 0xff) / 255; g = CGFloat((hex >> 8) & 0xff) / 255; b = CGFloat(hex & 0xff) / 255
        }
        func color(_ alpha: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, alpha])! }
        func scaled(_ k: CGFloat) -> RGB { RGB(min(1, r * k), min(1, g * k), min(1, b * k)) }
        var gray: RGB { let y = 0.2126 * r + 0.7152 * g + 0.0722 * b; return RGB(y, y, y) }
    }

    /// Lights behind the flower: x, y, radius, colour, strength. Big soft ones at the edges for
    /// depth, small ones near the subject, and nothing crowding the focus box.
    static let lights: [(CGFloat, CGFloat, CGFloat, UInt32, CGFloat)] = [
        (120, 130, 178, 0xFFB347, 0.56), (472, 92, 118, 0xFF6B95, 0.44), (830, 118, 192, 0xFF9445, 0.52),
        (990, 470, 138, 0x45C8C2, 0.34), (52, 505, 122, 0xFFD878, 0.4), (292, 268, 66, 0xFFE7A6, 0.3),
        (748, 300, 60, 0xFFC77A, 0.3), (150, 885, 172, 0x6C7DFF, 0.32), (900, 905, 192, 0xFFA347, 0.44),
        (520, 990, 122, 0xFF7A9A, 0.3)
    ]

    static func main() throws {
        guard CommandLine.arguments.count > 1 else { print("usage: app-icon <out-dir>"); exit(2) }
        let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let icon = draw(tinted: false)
        try png(icon).write(to: out.appendingPathComponent("AppIcon.png"))
        try png(icon).write(to: out.appendingPathComponent("AppIcon-dark.png"))
        try png(draw(tinted: true)).write(to: out.appendingPathComponent("AppIcon-tinted.png"))
        try png(previewSheet(icon)).write(to: URL(fileURLWithPath: ".work/app-icon-preview.png"))
        print("wrote AppIcon.png, AppIcon-dark.png, AppIcon-tinted.png to", out.path)
    }

    /// The tinted version is the same picture in grays, with the lights faint, so the box and the
    /// flower carry the shape when iOS colours it.
    static func draw(tinted: Bool) -> CGImage {
        canvas { c in
            let s = CGFloat(side)
            func tone(_ color: RGB) -> RGB { tinted ? color.gray : color }
            linear(c, from: .zero, to: CGPoint(x: 0, y: s),
                   stops: [(0, tone(RGB(hex: 0x1C1613))), (0.55, tone(RGB(hex: 0x0E0B0A))), (1, RGB(hex: 0x050404))])
            for (x, y, r, hex, alpha) in lights {
                bokeh(c, center: CGPoint(x: x, y: y), radius: r, color: tone(RGB(hex: hex)), alpha: tinted ? alpha * 0.3 : min(1, alpha * 1.15))
            }
            // A soft vignette pulls the eye to the middle.
            let vignette = gradient([(0, RGB(0, 0, 0), 0), (0.6, RGB(0, 0, 0), 0), (1, RGB(0, 0, 0), 0.42)])
            c.drawRadialGradient(vignette, startCenter: CGPoint(x: s / 2, y: s / 2), startRadius: 0,
                                 endCenter: CGPoint(x: s / 2, y: s / 2), endRadius: s * 0.74, options: [.drawsAfterEndLocation])

            let center = CGPoint(x: s / 2, y: s / 2 + 6)
            // Light from the flower spills a little warmth around it.
            c.saveGState()
            c.setBlendMode(.screen)
            let spill = gradient([(0, tone(RGB(hex: 0xFF6B95)), 0.3), (1, tone(RGB(hex: 0xFF6B95)), 0)])
            c.drawRadialGradient(spill, startCenter: center, startRadius: 0, endCenter: center, endRadius: 300, options: [])
            c.restoreGState()
            flower(c, center: center, radius: 168, tone: tone)
            focusBox(c, center: center, half: 214, line: 18, color: tinted ? RGB(1, 1, 1) : accent)
        }
    }

    static func flower(_ c: CGContext, center: CGPoint, radius: CGFloat, tone: (RGB) -> RGB) {
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: 12), blur: 36, color: RGB(0, 0, 0).color(0.7))
        c.beginTransparencyLayer(auxiliaryInfo: nil)
        let petals = 12
        let petalGradient = gradient([(0, tone(RGB(hex: 0xFFDCE9)), 1), (0.35, tone(RGB(hex: 0xFF8DB8)), 1),
                                      (1, tone(RGB(hex: 0xFF3D7F)), 1)])
        // Alternate petals sit behind, so the flower has a little depth.
        for layer in 0..<2 {
            for i in 0..<petals where i % 2 == layer {
                let angle = CGFloat(i) / CGFloat(petals) * 2 * .pi + 0.12
                c.saveGState()
                c.translateBy(x: center.x, y: center.y)
                c.rotate(by: angle)
                let width = radius * 0.4
                let petal = CGMutablePath()
                petal.move(to: CGPoint(x: radius * 0.12, y: 0))
                petal.addCurve(to: CGPoint(x: radius, y: 0), control1: CGPoint(x: radius * 0.35, y: -width * 0.75),
                               control2: CGPoint(x: radius * 1.02, y: -width * 0.62))
                petal.addCurve(to: CGPoint(x: radius * 0.12, y: 0), control1: CGPoint(x: radius * 1.02, y: width * 0.62),
                               control2: CGPoint(x: radius * 0.35, y: width * 0.75))
                petal.closeSubpath()
                c.saveGState()
                c.addPath(petal)
                c.clip()
                c.drawLinearGradient(petalGradient, start: CGPoint(x: radius * 0.12, y: 0), end: CGPoint(x: radius, y: 0), options: [])
                c.setStrokeColor(tone(RGB(hex: 0xE8306E)).color(0.32))
                c.setLineWidth(3)
                c.move(to: CGPoint(x: radius * 0.3, y: 0))
                c.addLine(to: CGPoint(x: radius * 0.82, y: 0))
                c.strokePath()
                c.restoreGState()
                c.addPath(petal)
                c.setStrokeColor(tone(RGB(hex: 0xD9285F)).color(layer == 0 ? 0.55 : 0.75))
                c.setLineWidth(2.5)
                c.strokePath()
                c.restoreGState()
            }
        }
        let disc = radius * 0.29
        let rect = CGRect(x: center.x - disc, y: center.y - disc, width: disc * 2, height: disc * 2)
        c.saveGState()
        c.addEllipse(in: rect)
        c.clip()
        let centerGradient = gradient([(0, tone(RGB(hex: 0xFFF1A8)), 1), (0.55, tone(RGB(hex: 0xFFC233)), 1),
                                       (1, tone(RGB(hex: 0xE08A0E)), 1)])
        c.drawRadialGradient(centerGradient, startCenter: CGPoint(x: center.x - disc * 0.3, y: center.y - disc * 0.35),
                             startRadius: 0, endCenter: center, endRadius: disc, options: [])
        c.restoreGState()
        c.setStrokeColor(tone(RGB(hex: 0xB86A06)).color(0.8))
        c.setLineWidth(3)
        c.strokeEllipse(in: rect)
        c.endTransparencyLayer()
        c.restoreGState()
    }

    /// The editor's focus box: a square with a short tick in from the middle of each side.
    static func focusBox(_ c: CGContext, center: CGPoint, half: CGFloat, line: CGFloat, color: RGB) {
        let box = CGRect(x: center.x - half, y: center.y - half, width: half * 2, height: half * 2)
        let tick = half * 0.2
        let path = CGMutablePath()
        path.addRect(box)
        for (dx, dy) in [(0.0, -1.0), (1.0, 0.0), (0.0, 1.0), (-1.0, 0.0)] {
            let edge = CGPoint(x: center.x + CGFloat(dx) * half, y: center.y + CGFloat(dy) * half)
            path.move(to: edge)
            path.addLine(to: CGPoint(x: edge.x - CGFloat(dx) * tick, y: edge.y - CGFloat(dy) * tick))
        }
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: 4), blur: 16, color: RGB(0, 0, 0).color(0.7))
        c.addPath(path)
        c.setStrokeColor(color.color())
        c.setLineWidth(line)
        c.setLineJoin(.miter)
        c.strokePath()
        c.restoreGState()
    }

    // MARK: - Helpers

    static func canvas(_ draw: (CGContext) -> Void) -> CGImage {
        // Opaque, as App Store icons must be.
        let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        // Draw with the origin at the top left, like the app's coordinates.
        c.translateBy(x: 0, y: CGFloat(side))
        c.scaleBy(x: 1, y: -1)
        c.interpolationQuality = .high
        draw(c)
        return c.makeImage()!
    }

    static func gradient(_ stops: [(CGFloat, RGB, CGFloat)]) -> CGGradient {
        var components: [CGFloat] = []
        for (_, color, alpha) in stops { components += [color.r, color.g, color.b, alpha] }
        return CGGradient(colorSpace: space, colorComponents: components, locations: stops.map(\.0), count: stops.count)!
    }

    static func linear(_ c: CGContext, from: CGPoint, to: CGPoint, stops: [(CGFloat, RGB)]) {
        c.drawLinearGradient(gradient(stops.map { ($0.0, $0.1, 1) }), start: from, end: to,
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    /// An out-of-focus light: an even disc with a brighter rim and a soft edge, screened so
    /// overlapping lights glow.
    static func bokeh(_ c: CGContext, center: CGPoint, radius: CGFloat, color: RGB, alpha: CGFloat) {
        let rim = color.scaled(1.25)
        let disc = gradient([(0, color, alpha * 0.56), (0.74, color, alpha * 0.7), (0.9, rim, min(1, alpha * 1.05)),
                             (0.965, rim, alpha * 0.45), (1, color, 0)])
        c.saveGState()
        c.setBlendMode(.screen)
        c.drawRadialGradient(disc, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
        c.restoreGState()
    }

    /// The icon masked like the home screen at several sizes, on a dark and a light wallpaper.
    static func previewSheet(_ icon: CGImage) -> CGImage {
        let sizes: [CGFloat] = [300, 180, 120, 76, 60]
        let width = sizes.reduce(0, +) + CGFloat(sizes.count + 1) * 30, rowHeight: CGFloat = 360
        let c = CGContext(data: nil, width: Int(width), height: Int(rowHeight * 2), bitsPerComponent: 8, bytesPerRow: 0,
                          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.interpolationQuality = .high
        for (row, wallpaper) in [RGB(hex: 0x1F2A44), RGB(hex: 0xE9E4DA)].enumerated() {
            let y = rowHeight * CGFloat(1 - row)
            c.setFillColor(wallpaper.color())
            c.fill(CGRect(x: 0, y: y, width: width, height: rowHeight))
            var x: CGFloat = 30
            for size in sizes {
                let rect = CGRect(x: x, y: y + (rowHeight - size) / 2, width: size, height: size)
                c.saveGState()
                c.addPath(CGPath(roundedRect: rect, cornerWidth: size * 0.2237, cornerHeight: size * 0.2237, transform: nil))
                c.clip()
                c.draw(icon, in: rect)
                c.restoreGState()
                x += size + 30
            }
        }
        return c.makeImage()!
    }

    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }
}
