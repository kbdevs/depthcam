import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

/// How the rendered frame relates to the source photo.
struct LensFrame: Sendable, Equatable {
    /// Normalised source rectangle that fills the output (before lens distortion).
    let crop: CGRect
    let outputSize: CGSize
    /// Crop factor applied to match the lens's field of view (1 = no crop).
    var cropFactor: Double { 1 / max(crop.width, 1e-6) }

    func sourcePoint(fromOutput point: CGPoint) -> CGPoint {
        CGPoint(x: crop.minX + point.x * crop.width, y: crop.minY + point.y * crop.height)
    }

    func outputPoint(fromSource point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - crop.minX) / max(crop.width, 1e-9), y: (point.y - crop.minY) / max(crop.height, 1e-9))
    }

    static func identity(size: CGSize) -> LensFrame {
        LensFrame(crop: CGRect(x: 0, y: 0, width: 1, height: 1), outputSize: size)
    }
}

struct LensRenderResult: @unchecked Sendable {
    let image: CGImage
    let frame: LensFrame
    /// The zoom window this image shows, in the request's `view` coordinates.
    var view = LensRenderRequest.wholeFrame
    let focusDistance: Double
    let optics: LensOptics?
}

struct LensRenderRequest: Sendable, Equatable {
    var lensID: String
    var aperture: Double
    var focus: CGPoint
    var matchFieldOfView: Bool
    /// Centre of the lens's view in normalised source coordinates.
    var frameCenter = CGPoint(x: 0.5, y: 0.5)
    /// Setting of the lens's mechanical control, -1...1.
    var control = 0.0
    /// A film preset on the developed photo, or nil for the photo as the iPhone made it.
    var film: FilmSettings?
    /// Zoom and crop: the part of the lens's frame to render, in normalised frame coordinates.
    /// The picture is the same as a crop of the whole frame, only sharper.
    var view = LensRenderRequest.wholeFrame

    static let wholeFrame = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// A zoom window that keeps the frame's shape (square in normalised units), zooms in at
    /// most `maxZoom` times and stays inside the frame.
    static func clampedView(_ view: CGRect, maxZoom: Double = 8) -> CGRect {
        let side = min(max(Double(min(view.width, view.height)), 1 / max(maxZoom, 1)), 1)
        let x = min(max(Double(view.minX), 0), 1 - side)
        let y = min(max(Double(view.minY), 0), 1 - side)
        return CGRect(x: x, y: y, width: side, height: side)
    }
}

struct FilmSettings: Sendable, Equatable {
    var presetID: String
    /// 0 is the plain developed photo; 1 is the full preset.
    var strength: Double
    /// Grain, glow and corners to use instead of the preset's own, when they've been adjusted.
    var effects: FilmEffects? = nil
}

actor LensRenderer {
    enum Quality { case preview, export }

    private let injectedLibrary: MTLLibrary?
    private var gpu: LensGPU?
    private var systems: [String: OpticalSystem] = [:]
    private var opticsKey: String?
    private var cachedOptics: LensOptics?
    private var sourceTexture: MTLTexture?
    private var sourceID: UUID?
    private var developedTexture: MTLTexture?
    private var developedID: UUID?
    private var imageContext: CIContext?
    private var lutTextures: [String: MTLTexture] = [:]
    private var placeholders: (flat: MTLTexture, cube: MTLTexture, plate: MTLTexture)?
    private var grainPlate: MTLTexture?

    init() { injectedLibrary = nil }
    init(library: MTLLibrary) { injectedLibrary = library }

    enum RenderError: LocalizedError {
        case invalidInput, unknownLens, export
        var errorDescription: String? {
            switch self {
            case .invalidInput: "The depth map or lens settings are invalid."
            case .unknownLens: "That lens is not in the catalogue."
            case .export: "Depth Lens could not export this photo."
            }
        }
    }

    // MARK: - Public

    static func frame(photo: LensPhoto, lens: LensSpec, matchFieldOfView: Bool,
                      center: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> (frame: CGRect, fieldScale: Double, mmPerSourcePixel: Double) {
        let width = Double(photo.image.width), height = Double(photo.image.height)
        let halfDiagonalPixels = hypot(width, height) / 2
        let tanPhoto = hypot(36, 24) / 2 / photo.captureFocalLength
        let tanLens = lens.sensor.diagonal / 2 / lens.focalLength
        var cropHalf = halfDiagonalPixels
        var fieldScale = 1.0
        var mmPerPixel: Double
        if matchFieldOfView {
            if tanLens < tanPhoto {
                cropHalf = halfDiagonalPixels * tanLens / tanPhoto
            } else {
                fieldScale = tanPhoto / tanLens
            }
            mmPerPixel = lens.sensor.diagonal / 2 * fieldScale / cropHalf
        } else {
            mmPerPixel = lens.focalLength * tanPhoto / halfDiagonalPixels
        }
        let scale = cropHalf / halfDiagonalPixels
        let cx = min(max(center.x, scale / 2), 1 - scale / 2)
        let cy = min(max(center.y, scale / 2), 1 - scale / 2)
        let rect = CGRect(x: cx - scale / 2, y: cy - scale / 2, width: scale, height: scale)
        return (rect, fieldScale, mmPerPixel)
    }

    func render(photo: LensPhoto, depthMap: DepthMap, metricScale: Double, lens: LensSpec,
                request: LensRenderRequest, quality: Quality) throws -> LensRenderResult {
        try Task.checkCancellation()
        guard depthMap.width > 1, depthMap.height > 1, metricScale.isFinite, metricScale > 0 else {
            throw RenderError.invalidInput
        }
        let gpu = try context()
        // A film preset works on the developed photo's linear light; otherwise the iPhone's photo.
        let film: (settings: FilmSettings, preset: FilmPreset, developed: DevelopedPhoto)? = request.film.flatMap { settings in
            guard let preset = FilmPresets.preset(id: settings.presetID), let developed = photo.developed else { return nil }
            return (settings, preset, developed)
        }
        let filmEffects = film.map { $0.settings.effects ?? $0.preset.effects } ?? .none
        let source = try film.map { try developedTexture(for: photo, developed: $0.developed, gpu: gpu) }
            ?? texture(for: photo, gpu: gpu)
        let highlightGain = film?.developed.highlightGain ?? Self.highlightGain
        let system = try opticalSystem(for: lens, control: request.control)
        let geometry = Self.frame(photo: photo, lens: lens, matchFieldOfView: request.matchFieldOfView, center: request.frameCenter)
        let sourceWidth = Double(photo.image.width), sourceHeight = Double(photo.image.height)
        let crop = geometry.frame
        let cropPixels = CGSize(width: crop.width * sourceWidth, height: crop.height * sourceHeight)

        // Output and working resolutions. Zoomed in, the output covers only the view, at up to
        // the same number of pixels, so the zoomed picture is sharper rather than just bigger.
        let view = LensRenderRequest.clampedView(request.view)
        let viewPixels = CGSize(width: cropPixels.width * view.width, height: cropPixels.height * view.height)
        let maxOutput = quality == .preview ? 2048.0 : 6048.0
        let cropLong = max(cropPixels.width, cropPixels.height)
        let outputScale = min(1, maxOutput / max(viewPixels.width, viewPixels.height))
        let outWidth = max(64, Int((viewPixels.width * outputScale).rounded()))
        let outHeight = max(64, Int((viewPixels.height * outputScale).rounded()))
        // The whole frame at the output's scale. Everything laid out across the frame (field
        // position, vignetting, grain) is placed as if the whole frame were rendered.
        let fullWidth = Double(outWidth) / Double(view.width), fullHeight = Double(outHeight) / Double(view.height)

        // Focus and scene depth range.
        let focusInverse = Double(depthMap.inverseDepth(at: request.focus))
        let focusDistance = focusInverse > 1e-9 ? min(metricScale / focusInverse, 60_000) : 60_000
        let vergence = Self.sceneVergence(depthMap: depthMap, region: crop, metricScale: metricScale)
        try Task.checkCancellation()

        let key = "\(lens.id)|\(request.control)|\(request.aperture)|\(String(format: "%.4f", focusDistance))|\(String(format: "%.3f-%.3f", vergence.lowerBound, vergence.upperBound))"
        let optics: LensOptics
        if key == opticsKey, let cachedOptics {
            optics = cachedOptics
        } else {
            optics = try PSFBaker.bake(system: system, fNumber: request.aperture, focusDistance: focusDistance,
                                       sceneVergence: vergence, gpu: gpu, gridSize: quality == .preview ? 80 : 112)
            opticsKey = key
            cachedOptics = optics
        }
        try Task.checkCancellation()

        // Working region: the crop plus room for distortion and blur near the edges.
        var maxRatio = 1.0
        for l in 0..<LensOptics.lutSize {
            let rho = Double(l) / Double(LensOptics.lutSize - 1) * LensOptics.lutMaxField
            guard rho <= geometry.fieldScale * 1.01 else { break }
            let v = optics.lut[l]
            maxRatio = max(maxRatio, Double(max(v.x, v.y, v.z)))
        }
        // Barrel distortion samples beyond the crop. When the crop already reaches the photo's
        // edges, zoom in just enough that every output pixel still has source data.
        let availableX = Double(min(crop.midX, 1 - crop.midX) / (crop.width / 2))
        let availableY = Double(min(crop.midY, 1 - crop.midY) / (crop.height / 2))
        let available = min(availableX, availableY)
        let zoom = maxRatio > available ? available / maxRatio : 1
        let margin = min(maxRatio, 1.12) * 1.04
        let centerX = Double(crop.midX) * sourceWidth, centerY = Double(crop.midY) * sourceHeight
        let halfW = cropPixels.width / 2 * margin + 0.03 * cropLong
        let halfH = cropPixels.height / 2 * margin + 0.03 * cropLong
        let region = CGRect(x: max(0, centerX - halfW), y: max(0, centerY - halfH),
                            width: min(sourceWidth, centerX + halfW) - max(0, centerX - halfW),
                            height: min(sourceHeight, centerY + halfH) - max(0, centerY - halfH))
        let workLong = quality == .preview ? 1024.0 : 1600.0
        let workScale = min(1, workLong / max(region.width, region.height))
        let workWidth = max(32, Int((region.width * workScale).rounded()))
        let workHeight = max(32, Int((region.height * workScale).rounded()))
        let sourcePerWorkX = region.width / Double(workWidth)
        let sourcePerWorkY = region.height / Double(workHeight)

        let fieldPerSourcePixel = geometry.fieldScale / (hypot(cropPixels.width, cropPixels.height) / 2)
        let anamorphic = Float(lens.character?.anamorphic ?? 1)
        var uniforms = RenderUniforms(
            workWidth: UInt32(workWidth), workHeight: UInt32(workHeight),
            depthWidth: UInt32(depthMap.width), depthHeight: UInt32(depthMap.height),
            tilesX: UInt32((workWidth + 15) / 16), tilesY: UInt32((workHeight + 15) / 16),
            sampleCount: quality == .preview ? 112 : 224, fieldCount: UInt32(LensOptics.fields.count),
            depthCount: UInt32(LensOptics.depthCount), binCount: UInt32(LensOptics.binCount),
            spriteCapacity: UInt32(Self.spriteCapacity), tileSize: 16,
            metricScale: Float(metricScale), focusVergence: Float(optics.focusVergence),
            farSpan: Float(optics.farSpan), nearSpan: Float(optics.nearSpan),
            halfSteps: Float(LensOptics.halfSteps),
            mmPerPixel: Float(geometry.mmPerSourcePixel * sourcePerWorkX),
            fieldPerPixel: Float(fieldPerSourcePixel * sourcePerWorkX),
            centerX: Float((centerX - region.minX) / sourcePerWorkX), centerY: Float((centerY - region.minY) / sourcePerWorkY),
            depthOriginX: Float(region.minX * Double(depthMap.width) / sourceWidth),
            depthOriginY: Float(region.minY * Double(depthMap.height) / sourceHeight),
            depthScaleX: Float(sourcePerWorkX * Double(depthMap.width) / sourceWidth),
            depthScaleY: Float(sourcePerWorkY * Double(depthMap.height) / sourceHeight),
            highlightThreshold: 0.45, highlightGain: highlightGain,
            maxReach: Float(min(0.12 * Double(max(workWidth, workHeight)), 180)),
            depthMargin: 0.04, anamorphic: anamorphic, pad0: 0, pad1: 0
        )

        let device = gpu.device
        func makeTexture(_ format: MTLPixelFormat, _ w: Int, _ h: Int, mipmapped: Bool = false,
                         usage: MTLTextureUsage = [.shaderRead, .shaderWrite]) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: mipmapped)
            d.usage = usage
            d.storageMode = .private
            guard let t = device.makeTexture(descriptor: d) else { throw LensGPU.GPUError.unavailable }
            return t
        }
        let hdr = try makeTexture(.rgba16Float, workWidth, workHeight, mipmapped: true)
        let gatherColor = try makeTexture(.rgba16Float, workWidth, workHeight, mipmapped: true)
        let info = try makeTexture(.rgba16Float, workWidth, workHeight)
        let tiles = try makeTexture(.r16Float, Int(uniforms.tilesX), Int(uniforms.tilesY))
        let dilated = try makeTexture(.r16Float, Int(uniforms.tilesX), Int(uniforms.tilesY))
        let gathered = try makeTexture(.rgba16Float, workWidth, workHeight)
        // Blurred light from things in front of each pixel (premultiplied), raw and smoothed.
        let front = try makeTexture(.rgba16Float, workWidth, workHeight)
        let frontSmooth = try makeTexture(.rgba16Float, workWidth, workHeight)
        let spriteBackground = try makeTexture(.rgba16Float, workWidth, workHeight, usage: [.shaderRead, .renderTarget])
        let spriteForeground = try makeTexture(.rgba16Float, workWidth, workHeight, usage: [.shaderRead, .renderTarget])
        let combined = try makeTexture(.rgba16Float, workWidth, workHeight)
        let glowA = try makeTexture(.rgba16Float, workWidth, workHeight)
        let glowB = try makeTexture(.rgba16Float, workWidth, workHeight)
        let depthDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: depthMap.width,
                                                                       height: depthMap.height, mipmapped: false)
        depthDescriptor.usage = .shaderRead
        depthDescriptor.storageMode = .shared
        guard let depthTexture = device.makeTexture(descriptor: depthDescriptor) else { throw LensGPU.GPUError.unavailable }
        depthMap.inverseDepth.withUnsafeBytes { bytes in
            depthTexture.replace(region: MTLRegionMake2D(0, 0, depthMap.width, depthMap.height), mipmapLevel: 0,
                                 withBytes: bytes.baseAddress!, bytesPerRow: depthMap.width * 4)
        }
        guard let metaBuffer = device.makeBuffer(bytes: optics.meta, length: optics.meta.count * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared),
              let fieldBuffer = device.makeBuffer(bytes: LensOptics.fields, length: LensOptics.fields.count * 4, options: .storageModeShared),
              let sprites = device.makeBuffer(length: Self.spriteCapacity * 32, options: .storageModePrivate),
              let counter = device.makeBuffer(length: 4, options: .storageModeShared) else {
            throw LensGPU.GPUError.unavailable
        }
        memset(counter.contents(), 0, 4)
        var regionUV = SIMD4<Float>(Float(region.minX / sourceWidth), Float(region.minY / sourceHeight),
                                    Float(region.width / sourceWidth), Float(region.height / sourceHeight))

        // Pass 1: HDR working image, depth info, tiles, highlights.
        guard let first = gpu.queue.makeCommandBuffer() else { throw LensGPU.GPUError.unavailable }
        if let e = first.makeComputeCommandEncoder() {
            e.setTexture(source, index: 0)
            e.setTexture(hdr, index: 1)
            e.setBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 0)
            e.setBytes(&regionUV, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            gpu.dispatch(e, gpu.expand, width: workWidth, height: workHeight)
            e.endEncoding()
        }
        first.makeBlitCommandEncoder().map { $0.generateMipmaps(for: hdr); $0.endEncoding() }
        if let e = first.makeComputeCommandEncoder() {
            e.setBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 0)
            e.setBuffer(metaBuffer, offset: 0, index: 1)
            e.setBuffer(fieldBuffer, offset: 0, index: 2)
            e.setTexture(depthTexture, index: 0)
            e.setTexture(info, index: 1)
            e.setTexture(hdr, index: 2)
            gpu.dispatch(e, gpu.prepare, width: workWidth, height: workHeight)
            e.setTexture(info, index: 0)
            e.setTexture(tiles, index: 1)
            gpu.dispatch(e, gpu.tileReach, width: Int(uniforms.tilesX), height: Int(uniforms.tilesY))
            e.setTexture(tiles, index: 0)
            e.setTexture(dilated, index: 1)
            gpu.dispatch(e, gpu.tileDilate, width: Int(uniforms.tilesX), height: Int(uniforms.tilesY))
            e.setTexture(hdr, index: 0)
            e.setTexture(info, index: 1)
            e.setTexture(gatherColor, index: 2)
            e.setBuffer(sprites, offset: 0, index: 1)
            e.setBuffer(counter, offset: 0, index: 2)
            gpu.dispatch(e, gpu.highlights, width: workWidth, height: workHeight)
            e.endEncoding()
        }
        first.makeBlitCommandEncoder().map { $0.generateMipmaps(for: gatherColor); $0.endEncoding() }
        first.commit()
        first.waitUntilCompleted()
        guard first.status == .completed else { throw LensGPU.GPUError.failed }
        try Task.checkCancellation()
        let spriteCount = min(Int(counter.contents().load(as: UInt32.self)), Self.spriteCapacity)

        // Pass 2: gather, highlight sprites, combine, glow, composite.
        guard let second = gpu.queue.makeCommandBuffer() else { throw LensGPU.GPUError.unavailable }
        if let e = second.makeComputeCommandEncoder() {
            e.setTexture(gatherColor, index: 0)
            e.setTexture(info, index: 1)
            e.setTexture(dilated, index: 2)
            e.setTexture(optics.psf, index: 3)
            e.setTexture(gathered, index: 4)
            e.setTexture(front, index: 5)
            e.setBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 0)
            e.setBuffer(metaBuffer, offset: 0, index: 1)
            e.setBuffer(fieldBuffer, offset: 0, index: 2)
            gpu.dispatch(e, gpu.gather, width: workWidth, height: workHeight)
            e.endEncoding()
        }
        let pass = MTLRenderPassDescriptor()
        for (index, target) in [spriteBackground, spriteForeground].enumerated() {
            pass.colorAttachments[index].texture = target
            pass.colorAttachments[index].loadAction = .clear
            pass.colorAttachments[index].storeAction = .store
            pass.colorAttachments[index].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        }
        if let r = second.makeRenderCommandEncoder(descriptor: pass) {
            if spriteCount > 0 {
                r.setRenderPipelineState(gpu.sprites)
                r.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 0)
                r.setVertexBuffer(sprites, offset: 0, index: 1)
                r.setVertexTexture(info, index: 0)
                r.setFragmentBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 0)
                r.setFragmentBuffer(sprites, offset: 0, index: 1)
                r.setFragmentBuffer(metaBuffer, offset: 0, index: 2)
                r.setFragmentBuffer(fieldBuffer, offset: 0, index: 3)
                r.setFragmentTexture(info, index: 0)
                r.setFragmentTexture(optics.psf, index: 1)
                r.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: spriteCount)
            }
            r.endEncoding()
        }
        var glowSigma = Float(optics.glowSigma / (geometry.mmPerSourcePixel * sourcePerWorkX))
        let useGlow = glowSigma > 0.25
        glowSigma = min(max(glowSigma, 0.3), 12)
        if let e = second.makeComputeCommandEncoder() {
            e.setTexture(gathered, index: 0)
            e.setTexture(front, index: 1)
            e.setTexture(spriteBackground, index: 2)
            e.setTexture(spriteForeground, index: 3)
            e.setTexture(combined, index: 4)
            e.setTexture(info, index: 5)
            e.setTexture(frontSmooth, index: 6)
            e.setBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 0)
            gpu.dispatch(e, gpu.combine, width: workWidth, height: workHeight)
            if useGlow {
                var horizontal: UInt32 = 1
                e.setBytes(&glowSigma, length: 4, index: 0)
                e.setTexture(hdr, index: 0)
                e.setTexture(glowA, index: 1)
                e.setBytes(&horizontal, length: 4, index: 1)
                gpu.dispatch(e, gpu.glow, width: workWidth, height: workHeight)
                horizontal = 0
                e.setTexture(glowA, index: 0)
                e.setTexture(glowB, index: 1)
                e.setBytes(&horizontal, length: 4, index: 1)
                gpu.dispatch(e, gpu.glow, width: workWidth, height: workHeight)
            }
            e.endEncoding()
        }
        // Film: bloom and halation layers from the bright parts of the finished blur, at quarter
        // resolution since both are soft.
        let placeholders = try placeholderTextures(gpu: gpu)
        var bloomLayer = placeholders.flat, halationLayer = placeholders.flat
        if film != nil, filmEffects.bloom > 0 || filmEffects.halation > 0 {
            let quarterWidth = max(8, (workWidth + 3) / 4), quarterHeight = max(8, (workHeight + 3) / 4)
            let bloomA = try makeTexture(.rgba16Float, quarterWidth, quarterHeight)
            let bloomB = try makeTexture(.rgba16Float, quarterWidth, quarterHeight)
            let halationA = try makeTexture(.rgba16Float, quarterWidth, quarterHeight)
            let halationB = try makeTexture(.rgba16Float, quarterWidth, quarterHeight)
            let quarterLong = Float(max(quarterWidth, quarterHeight))
            // Photos without HDR light top out at white, so their highlights start lower.
            var bright = highlightGain > 0
                ? BrightUniforms(highlightGain: highlightGain, bloomLow: 0.3, bloomHigh: 1.0, halationLow: 0.35, halationHigh: 0.9)
                : BrightUniforms(highlightGain: 0, bloomLow: 0.45, bloomHigh: 2.5, halationLow: 0.6, halationHigh: 2.0)
            if let e = second.makeComputeCommandEncoder() {
                e.setTexture(combined, index: 0)
                e.setTexture(bloomA, index: 1)
                e.setTexture(halationA, index: 2)
                e.setBytes(&bright, length: MemoryLayout<BrightUniforms>.stride, index: 0)
                gpu.dispatch(e, gpu.filmBright, width: quarterWidth, height: quarterHeight)
                // Bloom spreads wide; halation hugs the light that causes it.
                for (layer, scratch, reach) in [(bloomA, bloomB, Float(0.035)), (halationA, halationB, Float(0.007))] {
                    var sigma = max(0.8, quarterLong * reach)
                    for horizontal: UInt32 in [1, 0] {
                        var direction = horizontal
                        e.setTexture(horizontal == 1 ? layer : scratch, index: 0)
                        e.setTexture(horizontal == 1 ? scratch : layer, index: 1)
                        e.setBytes(&sigma, length: 4, index: 0)
                        e.setBytes(&direction, length: 4, index: 1)
                        gpu.dispatch(e, gpu.glow, width: quarterWidth, height: quarterHeight)
                    }
                }
                e.endEncoding()
            }
            bloomLayer = bloomA
            halationLayer = halationA
        }
        var filmUniforms = FilmUniforms.off
        var colorCube = placeholders.cube
        var plate = placeholders.plate
        if let film {
            let effects = filmEffects
            let tone = film.developed.tone
            var cubeSize: UInt32 = 0
            if let texture = try colorCubeTexture(for: film.preset, gpu: gpu) {
                colorCube = texture
                cubeSize = UInt32(texture.width)
            }
            if effects.grain > 0 { plate = try grainPlateTexture(gpu: gpu) }
            filmUniforms = FilmUniforms(
                mode: 1, lutSize: cubeSize, mono: film.preset.isMonochrome ? 1 : 0, seed: 7,
                strength: Float(min(max(film.settings.strength, 0), 1)),
                grain: Float(effects.grain),
                // Grain clumps keep the same size relative to the frame at every resolution, and
                // a zoomed view shows the same grain as the whole frame, magnified.
                grainCell: Float(max(fullWidth, fullHeight) * effects.grainSize / 1600),
                halation: Float(effects.halation), bloom: Float(effects.bloom), vignette: Float(effects.vignette),
                contrastShadows: Float(tone.contrastShadows), contrastHighlights: Float(tone.contrastHighlights),
                saturation: Float(tone.saturation), knee: Float(tone.knee),
                grainOffsetX: Float(Double(view.minX) * fullWidth), grainOffsetY: Float(Double(view.minY) * fullHeight)
            )
        }
        let outputDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: outWidth, height: outHeight, mipmapped: false)
        outputDescriptor.usage = [.shaderWrite, .shaderRead]
        outputDescriptor.storageMode = .shared
        guard let output = device.makeTexture(descriptor: outputDescriptor) else { throw LensGPU.GPUError.unavailable }
        let outHalfDiagonal = hypot(fullWidth, fullHeight) / 2
        let cropHalfDiagonal = hypot(cropPixels.width, cropPixels.height) / 2 * zoom
        var composite = CompositeUniforms(
            outWidth: UInt32(outWidth), outHeight: UInt32(outHeight), lutSize: UInt32(LensOptics.lutSize), pad0: 0,
            // The frame's centre, which lies outside the output when zoomed in off-centre.
            outCenterX: Float((0.5 - Double(view.minX)) * fullWidth), outCenterY: Float((0.5 - Double(view.minY)) * fullHeight),
            outHalfDiagonal: Float(outHalfDiagonal), fieldScale: Float(geometry.fieldScale * zoom),
            sourceCenterX: Float(crop.midX), sourceCenterY: Float(crop.midY),
            sourcePerOutputX: Float(cropHalfDiagonal / outHalfDiagonal / sourceWidth),
            sourcePerOutputY: Float(cropHalfDiagonal / outHalfDiagonal / sourceHeight),
            workOriginX: Float(region.minX / sourceWidth), workOriginY: Float(region.minY / sourceHeight),
            workSizeX: Float(region.width / sourceWidth), workSizeY: Float(region.height / sourceHeight),
            workPixelsPerOutput: Float(cropHalfDiagonal / outHalfDiagonal / sourcePerWorkX),
            glare: Float(lens.character?.glare ?? 0), glareLevel: 0.16,
            lutMaxField: Float(LensOptics.lutMaxField), glowStrength: useGlow ? 1 : 0,
            highlightGain: highlightGain, pad1: 0, pad2: 0
        )
        if let e = second.makeComputeCommandEncoder() {
            e.setTexture(source, index: 0)
            e.setTexture(combined, index: 1)
            e.setTexture(info, index: 2)
            e.setTexture(useGlow ? glowB : hdr, index: 3)
            e.setTexture(output, index: 4)
            e.setTexture(hdr, index: 5)
            e.setTexture(frontSmooth, index: 6)
            e.setTexture(bloomLayer, index: 7)
            e.setTexture(halationLayer, index: 8)
            e.setTexture(colorCube, index: 9)
            e.setTexture(plate, index: 10)
            e.setBytes(&composite, length: MemoryLayout<CompositeUniforms>.stride, index: 0)
            e.setBytes(optics.lut, length: optics.lut.count * MemoryLayout<SIMD4<Float>>.stride, index: 1)
            e.setBytes(&filmUniforms, length: MemoryLayout<FilmUniforms>.stride, index: 2)
            gpu.dispatch(e, gpu.composite, width: outWidth, height: outHeight)
            e.endEncoding()
        }
        second.commit()
        second.waitUntilCompleted()
        guard second.status == .completed else { throw LensGPU.GPUError.failed }
        try Task.checkCancellation()

        let image = try Self.makeImage(output, width: outWidth, height: outHeight)
        let shown = CGRect(x: crop.midX - crop.width * zoom / 2, y: crop.midY - crop.height * zoom / 2,
                           width: crop.width * zoom, height: crop.height * zoom)
        let visible = CGRect(x: shown.minX + view.minX * shown.width, y: shown.minY + view.minY * shown.height,
                             width: shown.width * view.width, height: shown.height * view.height)
        let frame = LensFrame(crop: visible, outputSize: CGSize(width: outWidth, height: outHeight))
        return LensRenderResult(image: image, frame: frame, view: view, focusDistance: optics.focusDistance, optics: optics)
    }

    static func jpegData(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw RenderError.export
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw RenderError.export }
        return data as Data
    }

    // MARK: - Helpers

    static let spriteCapacity = 48_000
    static let highlightGain: Float = 6

    private func context() throws -> LensGPU {
        if let gpu { return gpu }
        let created = try LensGPU(library: injectedLibrary)
        gpu = created
        return created
    }

    private func opticalSystem(for lens: LensSpec, control: Double) throws -> OpticalSystem {
        let key = "\(lens.id)|\(control)"
        if let system = systems[key] { return system }
        let system = try OpticalSystem(spec: lens, control: control)
        if systems.count > 24 { systems.removeAll() }
        systems[key] = system
        return system
    }

    /// Uploads the photo as sRGB RGBA8. Drawing through Core Graphics fixes the channel order
    /// and converts wide-gamut (Display P3) photos to sRGB.
    private func texture(for photo: LensPhoto, gpu: LensGPU) throws -> MTLTexture {
        if photo.id == sourceID, let sourceTexture { return sourceTexture }
        sourceTexture = nil
        let image = photo.image
        let width = image.width, height = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data else { throw LensGPU.GPUError.unavailable }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = gpu.device.makeTexture(descriptor: descriptor) else { throw LensGPU.GPUError.unavailable }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: width * 4)
        sourceTexture = texture
        sourceID = photo.id
        return texture
    }

    /// Renders the developed photo's linear light into a half-float texture the size of the
    /// processed photo, so both line up pixel for pixel with the depth map.
    private func developedTexture(for photo: LensPhoto, developed: DevelopedPhoto, gpu: LensGPU) throws -> MTLTexture {
        if photo.id == developedID, let developedTexture { return developedTexture }
        developedTexture = nil
        let width = photo.image.width, height = photo.image.height
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        descriptor.storageMode = .private
        guard let texture = gpu.device.makeTexture(descriptor: descriptor),
              let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
              let commandBuffer = gpu.queue.makeCommandBuffer() else { throw LensGPU.GPUError.unavailable }
        let context = imageContext ?? CIContext(mtlCommandQueue: gpu.queue, options: [
            .workingColorSpace: space, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false
        ])
        imageContext = context
        let extent = developed.image.extent
        let image = developed.image
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(width) / extent.width, y: CGFloat(height) / extent.height))
        let destination = CIRenderDestination(mtlTexture: texture, commandBuffer: commandBuffer)
        destination.colorSpace = space
        // Core Image counts rows from the bottom; Metal textures from the top.
        destination.isFlipped = true
        try context.startTask(toRender: image, to: destination)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed else { throw LensGPU.GPUError.failed }
        developedTexture = texture
        developedID = photo.id
        return texture
    }

    private func colorCubeTexture(for preset: FilmPreset, gpu: LensGPU) throws -> MTLTexture? {
        guard let name = preset.lut else { return nil }
        if let texture = lutTextures[name] { return texture }
        guard let cube = FilmPresets.cube(for: preset) else { return nil }
        let texture = try Self.cubeTexture(size: cube.size, values: cube.values, device: gpu.device)
        if lutTextures.count > 16 { lutTextures.removeAll() }
        lutTextures[name] = texture
        return texture
    }

    private static func cubeTexture(size: Int, values: [SIMD3<Float>], device: MTLDevice) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = size
        descriptor.height = size
        descriptor.depth = size
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw LensGPU.GPUError.unavailable }
        var halves = [Float16](repeating: 1, count: values.count * 4)
        for (index, value) in values.enumerated() {
            halves[index * 4] = Float16(value.x)
            halves[index * 4 + 1] = Float16(value.y)
            halves[index * 4 + 2] = Float16(value.z)
        }
        halves.withUnsafeBytes { bytes in
            texture.replace(region: MTLRegionMake3D(0, 0, 0, size, size, size), mipmapLevel: 0, slice: 0,
                            withBytes: bytes.baseAddress!, bytesPerRow: size * 8, bytesPerImage: size * size * 8)
        }
        return texture
    }

    /// Stand-ins bound when there is no bloom, halation, colour table or grain.
    private func placeholderTextures(gpu: LensGPU) throws -> (flat: MTLTexture, cube: MTLTexture, plate: MTLTexture) {
        if let placeholders { return placeholders }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let flat = gpu.device.makeTexture(descriptor: descriptor) else { throw LensGPU.GPUError.unavailable }
        var zero = [Float16](repeating: 0, count: 4)
        zero.withUnsafeMutableBytes { flat.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 8) }
        var identity: [SIMD3<Float>] = []
        for b in 0..<2 { for g in 0..<2 { for r in 0..<2 { identity.append(SIMD3(Float(r), Float(g), Float(b))) } } }
        let plateDescriptor = MTLTextureDescriptor()
        plateDescriptor.textureType = .type2DArray
        plateDescriptor.pixelFormat = .r8Snorm
        plateDescriptor.usage = .shaderRead
        plateDescriptor.storageMode = .shared
        guard let plate = gpu.device.makeTexture(descriptor: plateDescriptor) else { throw LensGPU.GPUError.unavailable }
        let made = (flat: flat, cube: try Self.cubeTexture(size: 2, values: identity, device: gpu.device), plate: plate)
        placeholders = made
        return made
    }

    /// Matches kGrainPlateCells * kGrainTexels and kGrainLevels in LensKernel.metal.
    private static let grainPlateSize = 768, grainPlateLevels = 12

    /// The film grain plate: dye clouds at every developed share, with mipmaps. Built on the GPU
    /// the first time a film with grain is rendered, then kept (about 9 MB).
    private func grainPlateTexture(gpu: LensGPU) throws -> MTLTexture {
        if let grainPlate { return grainPlate }
        let size = Self.grainPlateSize
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type2DArray
        descriptor.pixelFormat = .r8Snorm
        descriptor.width = size
        descriptor.height = size
        descriptor.arrayLength = Self.grainPlateLevels
        descriptor.mipmapLevelCount = Int(log2(Double(size))) + 1
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = gpu.device.makeTexture(descriptor: descriptor),
              let commands = gpu.queue.makeCommandBuffer(),
              let encoder = commands.makeComputeCommandEncoder() else { throw LensGPU.GPUError.unavailable }
        encoder.setTexture(texture, index: 0)
        gpu.dispatch(encoder, gpu.grainPlate, width: size, height: size)
        encoder.endEncoding()
        guard let blit = commands.makeBlitCommandEncoder() else { throw LensGPU.GPUError.unavailable }
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else { throw LensGPU.GPUError.failed }
        grainPlate = texture
        return texture
    }

    /// Range of object vergence (1/m) in the visible part of the scene, ignoring outliers.
    static func sceneVergence(depthMap: DepthMap, region: CGRect, metricScale: Double) -> ClosedRange<Double> {
        var values: [Double] = []
        let steps = 48
        for row in 0..<steps {
            for column in 0..<steps {
                let point = CGPoint(x: region.minX + (Double(column) + 0.5) / Double(steps) * region.width,
                                    y: region.minY + (Double(row) + 0.5) / Double(steps) * region.height)
                values.append(max(Double(depthMap.inverseDepth(at: point)), 0) / metricScale)
            }
        }
        values.sort()
        let low = values[Int(Double(values.count) * 0.005)]
        let high = values[min(values.count - 1, Int(Double(values.count) * 0.995))]
        return max(low, 0)...max(high, low + 1e-4)
    }

    private static func makeImage(_ texture: MTLTexture, width: Int, height: Int) throws -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!, bytesPerRow: width * 4,
                                                         from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0) }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw LensGPU.GPUError.failed
        }
        return image
    }
}

struct RenderUniforms {
    var workWidth: UInt32
    var workHeight: UInt32
    var depthWidth: UInt32
    var depthHeight: UInt32
    var tilesX: UInt32
    var tilesY: UInt32
    var sampleCount: UInt32
    var fieldCount: UInt32
    var depthCount: UInt32
    var binCount: UInt32
    var spriteCapacity: UInt32
    var tileSize: UInt32
    var metricScale: Float
    var focusVergence: Float
    var farSpan: Float
    var nearSpan: Float
    var halfSteps: Float
    var mmPerPixel: Float
    var fieldPerPixel: Float
    var centerX: Float
    var centerY: Float
    var depthOriginX: Float
    var depthOriginY: Float
    var depthScaleX: Float
    var depthScaleY: Float
    var highlightThreshold: Float
    var highlightGain: Float
    var maxReach: Float
    var depthMargin: Float
    var anamorphic: Float
    var pad0: Float
    var pad1: Float
}

/// Matches `BrightUniforms` in LensKernel.metal.
struct BrightUniforms {
    var highlightGain: Float
    var bloomLow: Float
    var bloomHigh: Float
    var halationLow: Float
    var halationHigh: Float
    var pad0: Float = 0
    var pad1: Float = 0
    var pad2: Float = 0
}

/// Matches `FilmUniforms` in LensKernel.metal.
struct FilmUniforms {
    var mode: UInt32
    var lutSize: UInt32
    var mono: UInt32
    var seed: UInt32
    var strength: Float
    var grain: Float
    var grainCell: Float
    var halation: Float
    var bloom: Float
    var vignette: Float
    var contrastShadows: Float
    var contrastHighlights: Float
    var saturation: Float
    var knee: Float
    /// Where the output's top-left corner sits in the whole frame, in output pixels.
    var grainOffsetX: Float
    var grainOffsetY: Float

    static let off = FilmUniforms(mode: 0, lutSize: 0, mono: 0, seed: 0, strength: 0, grain: 0, grainCell: 1,
                                  halation: 0, bloom: 0, vignette: 0, contrastShadows: 1, contrastHighlights: 1,
                                  saturation: 1, knee: 1, grainOffsetX: 0, grainOffsetY: 0)
}

struct CompositeUniforms {
    var outWidth: UInt32
    var outHeight: UInt32
    var lutSize: UInt32
    var pad0: UInt32
    var outCenterX: Float
    var outCenterY: Float
    var outHalfDiagonal: Float
    var fieldScale: Float
    var sourceCenterX: Float
    var sourceCenterY: Float
    var sourcePerOutputX: Float
    var sourcePerOutputY: Float
    var workOriginX: Float
    var workOriginY: Float
    var workSizeX: Float
    var workSizeY: Float
    var workPixelsPerOutput: Float
    var glare: Float
    var glareLevel: Float
    var lutMaxField: Float
    var glowStrength: Float
    var highlightGain: Float
    var pad1: Float
    var pad2: Float
}
