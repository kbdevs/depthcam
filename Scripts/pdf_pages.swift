// Renders PDF pages to PNG files so patent tables can be read as images.
// Usage: swift Scripts/pdf_pages.swift <input.pdf> <output-dir> [first-page] [last-page] [dpi]
import AppKit
import PDFKit

let arguments = CommandLine.arguments
guard arguments.count >= 3, let document = PDFDocument(url: URL(fileURLWithPath: arguments[1])) else {
    FileHandle.standardError.write("usage: pdf_pages <input.pdf> <output-dir> [first] [last] [dpi]\n".data(using: .utf8)!)
    exit(2)
}
let output = URL(fileURLWithPath: arguments[2], isDirectory: true)
try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let first = max(1, arguments.count > 3 ? Int(arguments[3]) ?? 1 : 1)
let last = min(document.pageCount, arguments.count > 4 ? Int(arguments[4]) ?? document.pageCount : document.pageCount)
let dpi = arguments.count > 5 ? Double(arguments[5]) ?? 200 : 200
print("pages: \(document.pageCount)")
guard first <= last else { exit(0) }
for index in first...last {
    guard let page = document.page(at: index - 1) else { continue }
    let bounds = page.bounds(for: .mediaBox)
    let scale = dpi / 72
    let width = Int(bounds.width * scale)
    let height = Int(bounds.height * scale)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: rep) else { continue }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let cg = context.cgContext
    cg.setFillColor(NSColor.white.cgColor)
    cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
    cg.scaleBy(x: scale, y: scale)
    page.draw(with: .mediaBox, to: cg)
    NSGraphicsContext.restoreGraphicsState()
    let url = output.appendingPathComponent(String(format: "page-%02d.png", index))
    try rep.representation(using: .png, properties: [:])?.write(to: url)
    print(url.path)
}
