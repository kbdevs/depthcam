import SwiftUI

struct LensProfileView: View {
    let lens: LensSpec
    let aperture: Double
    let focusDistance: Double?
    let optics: LensOptics?

    @Environment(\.dismiss) private var dismiss
    @State private var diagram: OpticalSystem.Diagram?
    @State private var gallery: [[CGImage?]] = []

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(lens.displayName)
                            .font(.title2.weight(.semibold))
                        Text(abs(aperture - lens.maxAperture) < 1e-6 ? lens.specLine : "\(lens.specLine) · set to \(LensSpec.apertureLabel(aperture))")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if let look = lens.look {
                            Text(look)
                                .font(.subheadline)
                        }
                    }

                    if let diagram {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Optical design").font(.headline)
                            rayDiagram(diagram)
                            Text(designCaption)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ProgressView("Tracing rays")
                    }

                    if !gallery.isEmpty {
                        pointSpreadGallery
                    }

                    if let optics {
                        measurements(optics)
                    }

                    if let notes = lens.source.notes, !notes.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Source notes").font(.headline)
                            Text(notes)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let url = lens.source.url.flatMap(URL.init(string:)) {
                        Link(destination: url) {
                            Label("Open the patent", systemImage: "doc.text")
                        }
                    }
                }
                .padding(20)
            }
            .navigationTitle("Lens profile")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task {
            let lens = lens, aperture = aperture
            let focus = (focusDistance ?? 3) * 1000
            let built = await Task.detached(priority: .userInitiated) { () -> OpticalSystem.Diagram? in
                guard let system = try? OpticalSystem(spec: lens) else { return nil }
                let shape = system.aperture(fNumber: aperture)
                let state = system.focused(objectDistance: focus, aperture: shape)
                return system.diagram(state: state, aperture: shape)
            }.value
            diagram = built
            // A fixed test scene, so lenses can be compared: focus at 2 m (or the lens's closest
            // focus), background at infinity, foreground down to 1 m.
            let tiles = await Task.detached(priority: .userInitiated) { () -> [[CGImage?]] in
                guard let system = try? OpticalSystem(spec: lens), let gpu = try? LensGPU() else { return [] }
                let focusMetres = max(2.0, (lens.closeFocus ?? 0.5) * 1.5)
                guard let optics = try? PSFBaker.bake(system: system, fNumber: aperture, focusDistance: focusMetres,
                                                      sceneVergence: 0...1.0, gpu: gpu, gridSize: 96) else { return [] }
                return Self.makeGallery(optics)
            }.value
            gallery = tiles
        }
    }

    private var designCaption: String {
        var parts: [String] = []
        if let elements = lens.elements { parts.append("\(elements.replacingOccurrences(of: "/", with: " elements in ")) groups") }
        if let patent = lens.source.patent {
            parts.append([patent, lens.source.example].compactMap { $0 }.joined(separator: ", "))
        }
        if let inventors = lens.source.inventors { parts.append(inventors) }
        return parts.joined(separator: " · ")
    }

    private func rayDiagram(_ diagram: OpticalSystem.Diagram) -> some View {
        VStack(spacing: 8) {
            Canvas { context, size in
                let points = diagram.surfaces.flatMap { $0 }
                guard let first = points.map(\.x).min(), let last = points.map(\.x).max() else { return }
                let left = first - (last - first) * 0.25
                let right = diagram.sensorZ
                let maxY = max(diagram.halfDiagonal, points.map { abs($0.y) }.max() ?? 1)
                let scale = min(size.width / (right - left), (size.height - 12) / (2 * maxY))
                let originX = (size.width - (right - left) * scale) / 2
                func map(_ p: CGPoint) -> CGPoint {
                    CGPoint(x: originX + (p.x - left) * scale, y: size.height / 2 - p.y * scale)
                }
                func line(_ pts: [CGPoint], _ color: Color, _ width: CGFloat = 1) {
                    var path = Path()
                    path.addLines(pts.map { p in map(CGPoint(x: max(p.x, left), y: p.y)) })
                    context.stroke(path, with: .color(color), lineWidth: width)
                }
                line([CGPoint(x: left, y: 0), CGPoint(x: right, y: 0)], .white.opacity(0.12))
                for ray in diagram.rays {
                    let color: Color = ray.field < 0.01 ? .cyan : ray.field < 0.99 ? .mint : .orange
                    line(ray.points, color.opacity(0.6), 0.8)
                }
                for surface in diagram.surfaces {
                    line(surface, .white.opacity(0.7), 1.2)
                }
                line([CGPoint(x: right, y: -diagram.halfDiagonal), CGPoint(x: right, y: diagram.halfDiagonal)], .white.opacity(0.8), 2)
            }
            .frame(height: 190)
            .accessibilityHidden(true)

            HStack(spacing: 16) {
                legend("On axis", .cyan)
                legend("70 % field", .mint)
                legend("Corner", .orange)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Cross-section of the lens with traced rays")
    }

    private func legend(_ name: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(name)
        }
    }

    nonisolated private static let rows: [(String, Int)] = [("Far behind", 0), ("Behind", 4), ("In focus", LensOptics.halfSteps),
                                                            ("In front", 10), ("Near front", 14)]
    nonisolated private static let columns = [0, 2, 4, 5, 6]

    private var pointSpreadGallery: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Bokeh across the frame").font(.headline)
            Grid(alignment: .center, horizontalSpacing: 5, verticalSpacing: 5) {
                GridRow {
                    Text("")
                    ForEach(Self.columns, id: \.self) { column in
                        Text(Double(LensOptics.fields[column]).formatted(.percent.precision(.fractionLength(0))))
                    }
                }
                ForEach(Self.rows.indices, id: \.self) { row in
                    GridRow {
                        Text(Self.rows[row].0)
                            .fixedSize()
                            .gridColumnAlignment(.leading)
                        ForEach(Self.columns.indices, id: \.self) { column in
                            ZStack {
                                Color.black
                                if row < gallery.count, column < gallery[row].count, let image = gallery[row][column] {
                                    Image(decorative: image, scale: 1)
                                        .resizable()
                                        .interpolation(.medium)
                                        .scaledToFit()
                                }
                            }
                            .aspectRatio(1, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .accessibilityHidden(true)
                        }
                    }
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            Text("Each tile is one point of light traced through the lens at eight wavelengths, with focus at 2 m. Rows run from the far background to 1 m in front; columns run from the centre of the frame to the corner. Tiles in a row share one scale.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func measurements(_ optics: LensOptics) -> some View {
        let corner = optics.relativeIllumination.last ?? 1
        let stops = log2(max(corner, 1e-3))
        let distortion = (optics.distortion.last ?? 0) * 100
        return VStack(alignment: .leading, spacing: 6) {
            Text("At this setting").font(.headline)
            Text("Corner falloff \(stops.formatted(.number.precision(.fractionLength(1)))) EV · distortion at the corner \(distortion.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always()))) %")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    nonisolated static func makeGallery(_ optics: LensOptics) -> [[CGImage?]] {
        let B = LensOptics.binCount
        let D = LensOptics.depthCount
        let size = 72
        return rows.map { row in
            // One geometric scale per row, so cat's-eye clipping and size changes stay visible.
            let extent = columns.map { field -> Float in
                let m = optics.meta[field * D + row.1]
                return abs(m.x) + m.y
            }.max() ?? 1
            return columns.map { field -> CGImage? in
                let slice = field * D + row.1
                let base = slice * B * B * 3
                guard base + B * B * 3 <= optics.values.count else { return nil }
                let m = optics.meta[slice]
                var rgb = [Float](repeating: 0, count: size * size * 3)
                var peak: Float = 1e-12
                for y in 0..<size {
                    for x in 0..<size {
                        let u = (Float(x) + 0.5) / Float(size) * 2 * extent - extent
                        let v = (Float(y) + 0.5) / Float(size) * 2 * extent - extent
                        let qx = (u - m.x) / m.y, qy = v / m.y
                        guard abs(qx) < 1, abs(qy) < 1 else { continue }
                        let bx = (qx * 0.5 + 0.5) * Float(B) - 0.5, by = (qy * 0.5 + 0.5) * Float(B) - 0.5
                        let x0 = max(0, min(B - 1, Int(bx))), y0 = max(0, min(B - 1, Int(by)))
                        let x1 = min(B - 1, x0 + 1), y1 = min(B - 1, y0 + 1)
                        let fx = max(0, min(1, bx - Float(x0))), fy = max(0, min(1, by - Float(y0)))
                        for c in 0..<3 {
                            func value(_ px: Int, _ py: Int) -> Float { optics.values[base + (py * B + px) * 3 + c] }
                            let top = value(x0, y0) * (1 - fx) + value(x1, y0) * fx
                            let bottom = value(x0, y1) * (1 - fx) + value(x1, y1) * fx
                            let sample = (top * (1 - fy) + bottom * fy) / (m.y * m.y)
                            rgb[(y * size + x) * 3 + c] = sample
                            peak = max(peak, sample)
                        }
                    }
                }
                var pixels = [UInt8](repeating: 255, count: size * size * 4)
                for i in 0..<(size * size) {
                    for c in 0..<3 {
                        let value = min(rgb[i * 3 + c] / peak, 1)
                        let s = value <= 0.0031308 ? 12.92 * value : 1.055 * pow(value, 1 / 2.4) - 0.055
                        pixels[i * 4 + c] = UInt8(max(0, min(255, s * 255)))
                    }
                }
                guard let provider = CGDataProvider(data: Data(pixels) as CFData),
                      let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
                return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4, space: space,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                               decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            }
        }
    }
}
