// Builds a labelled contact sheet from JPEGs in a folder.
// Usage: swift Scripts/contact_sheet.swift <folder> <out.jpg> [columns] [tile-width]
import AppKit
import Foundation

let args = CommandLine.arguments
let folder = URL(fileURLWithPath: args[1], isDirectory: true)
let columns = args.count > 3 ? Int(args[3]) ?? 5 : 5
let tileWidth = args.count > 4 ? Int(args[4]) ?? 420 : 420
let files = (try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))
    .filter { $0.pathExtension.lowercased() == "jpg" && $0.lastPathComponent != "scene.jpg" }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
guard let first = files.first, let sample = NSImage(contentsOf: first) else { exit(1) }
let aspect = sample.size.height / sample.size.width
let tileHeight = Int(Double(tileWidth) * aspect)
let label = 26
let rows = (files.count + columns - 1) / columns
let width = columns * tileWidth, height = rows * (tileHeight + label)
let image = NSImage(size: NSSize(width: width, height: height))
image.lockFocus()
NSColor(white: 0.08, alpha: 1).setFill()
NSRect(x: 0, y: 0, width: width, height: height).fill()
for (index, file) in files.enumerated() {
    guard let tile = NSImage(contentsOf: file) else { continue }
    let column = index % columns, row = index / columns
    let x = column * tileWidth
    let y = height - (row + 1) * (tileHeight + label)
    tile.draw(in: NSRect(x: x, y: y + label, width: tileWidth, height: tileHeight))
    let name = file.deletingPathExtension().lastPathComponent
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor(white: 0.85, alpha: 1)]
    (name as NSString).draw(at: NSPoint(x: x + 6, y: y + 5), withAttributes: attributes)
}
image.unlockFocus()
guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
      let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { exit(1) }
try data.write(to: URL(fileURLWithPath: args[2]))
print("wrote \(args[2]) with \(files.count) tiles")
