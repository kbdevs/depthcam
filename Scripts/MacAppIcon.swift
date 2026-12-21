import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Makes the Mac app icon from the iPhone one: the same artwork in the Mac's rounded square, with
// the standard margin and a soft shadow, at every size the Mac asks for, plus Contents.json.
// Usage: swiftc -O -o .work/mac-app-icon Scripts/MacAppIcon.swift && .work/mac-app-icon App/Assets.xcassets/AppIcon.appiconset/AppIcon.png Mac/Assets.xcassets/AppIcon.appiconset

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    print("usage: mac-app-icon <AppIcon.png> <output.appiconset>")
    exit(1)
}
let output = URL(fileURLWithPath: arguments[2])
guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: arguments[1]) as CFURL, nil),
      let artwork = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    print("can't read \(arguments[1])")
    exit(1)
}
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func makeContext(_ side: Int) -> CGContext {
    let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    return context
}

func write(_ image: CGImage, to url: URL) {
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        print("can't write \(url.path)")
        exit(1)
    }
}

// The 1024-pixel master: the artwork in an 824-pixel rounded square, centred, casting a soft shadow.
let master: CGImage = {
    let context = makeContext(1024)
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 22,
                      color: CGColor(colorSpace: space, components: [0, 0, 0, 0.34])!)
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    context.saveGState()
    context.addPath(shape)
    context.clip()
    context.draw(artwork, in: body)
    context.restoreGState()
    context.endTransparencyLayer()
    return context.makeImage()!
}()

try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
var images: [[String: String]] = []
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let pixels = points * scale
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    let context = makeContext(pixels)
    context.draw(master, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    write(context.makeImage()!, to: output.appendingPathComponent(name))
    images.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
let json = try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try! json.write(to: output.appendingPathComponent("Contents.json"))
print("wrote \(images.count) icons to \(output.path)")
