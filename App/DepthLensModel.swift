import Combine
import CoreGraphics
import Foundation
import Photos

@MainActor
final class DepthLensModel: ObservableObject {
    enum Preview: Equatable {
        case edited, original, depth, frame
    }

    enum Phase: Equatable {
        case empty, loading, predicting, rendering, ready, saving, saved
        case failed(String)

        var title: String {
            switch self {
            case .empty: "Choose a photo"
            case .loading: "Opening photo"
            case .predicting: "Working out what's near and far"
            case .rendering: "Adding the lens effect"
            case .ready: "Ready"
            case .saving: "Saving photo"
            case .saved: "Saved to Photos"
            case .failed: "Something went wrong"
            }
        }

        var detail: String? {
            if case let .failed(message) = self { return message }
            return nil
        }
    }

    /// Below this dioptre span (nearest thing about 8 m away) no lens has much to blur.
    static let littleDepthSpan = 0.12

    @Published private(set) var photo: LensPhoto?
    @Published private(set) var result: LensRenderResult?
    @Published private(set) var phase: Phase = .empty
    /// Focus point in normalised coordinates of the source photo.
    @Published private(set) var focusPoint = CGPoint(x: 0.5, y: 0.5)
    /// The named look in use, or nil for a lens picked from the full catalogue.
    @Published private(set) var look: LensLook? = LensLooks.standard
    @Published private(set) var lens: LensSpec? = LensLooks.standard?.lens ?? LensCatalog.defaultLens
    /// Background blur from 0 (least) to 1 (lens wide open).
    @Published private(set) var blur = 1.0
    @Published private(set) var aperture: Double = (LensLooks.standard?.lens ?? LensCatalog.defaultLens)?.maxAperture ?? 1.4
    /// Crop to the field of view the lens would see. Off keeps the photo's framing.
    @Published private(set) var matchFieldOfView = false
    @Published private(set) var preview: Preview = .edited
    @Published private(set) var comparisonImage: CGImage?
    /// Centre of the lens's view in normalised source coordinates.
    @Published private(set) var frameCenter = CGPoint(x: 0.5, y: 0.5)
    /// Setting of the lens's mechanical control (soft focus, defocus control), -1...1.
    @Published private(set) var control = LensLooks.standard?.control ?? 0
    /// Everything in the photo is far away, so the effect can only be small.
    @Published private(set) var hasLittleDepth = false
    /// A film preset on the developed photo, or nil for the photo as the iPhone made it. Kept
    /// from photo to photo, like film loaded in a camera.
    @Published private(set) var film: FilmPreset?
    /// How much of the preset's colour and effects to apply, 0...1.
    @Published private(set) var filmStrength = 1.0
    /// The film's grain, glow and corners when they've been changed from the preset's own (the Mac
    /// app's sliders and saved films); nil uses the preset's.
    @Published private(set) var filmEffects: FilmEffects?
    /// The current photo through each preset, keyed by preset id, plus "iphone" for the photo as shot.
    @Published private(set) var filmPreviews: [String: CGImage] = [:]
    /// Zoom and crop: a window on the lens's frame, normalised and square, so the picture keeps
    /// its shape. What's on screen is what's saved.
    @Published private(set) var view = LensRenderRequest.wholeFrame
    /// The photo at screen size, shown around the edges while a new zoom renders.
    @Published private(set) var underlay: CGImage?
    /// The part of the photo `comparisonImage` shows, in normalised source coordinates.
    private(set) var comparisonCrop = LensRenderRequest.wholeFrame
    /// Looks, lenses and films held down to favourite, newest first. Each row shows them first.
    @Published private(set) var favorites: [String] = UserDefaults.standard.stringArray(forKey: "favorites") ?? []
    /// The photo last saved to the library, so Saved can open it in Photos.
    @Published private(set) var savedAssetID: String?

    private let decoder = ImageDecoder()
    private let estimator = DepthEstimator()
    private let renderer = LensRenderer()
    private var depthMap: DepthMap?
    private var generation = 0
    private var predictionTask: Task<Void, Never>?
    private var renderTask: Task<Void, Never>?

    /// Renders of the other stops for the current photo and settings, so turning the aperture
    /// shows them at once. Emptied whenever anything but the aperture changes.
    private var stopCache: [Double: LensRenderResult] = [:]
    private var stopCacheKey: StopKey?
    private var warmTask: Task<Void, Never>?
    /// Which way the aperture last moved (+1 toward f/16), so warming leans that way.
    private var stopDirection = 0
    /// About 12 MB each at preview size.
    private static let stopCacheLimit = 10

    /// Everything a render depends on except the aperture.
    private struct StopKey: Equatable {
        let photo: UUID
        let generation: Int
        let request: LensRenderRequest
    }

    deinit {
        predictionTask?.cancel()
        renderTask?.cancel()
    }

    var zoom: Double { 1 / max(Double(view.width), 1e-6) }
    var isZoomed: Bool { view.width < 0.995 }

    /// How far the zoom goes: until about 700 of the photo's pixels span the picture, at most 8×.
    var maxZoom: Double {
        guard let photo else { return 1 }
        let whole = wholeFrameCrop
        let long = max(Double(whole.width) * Double(photo.image.width), Double(whole.height) * Double(photo.image.height))
        return min(max(long / 700, 1), 8)
    }

    /// The lens's whole frame in normalised source coordinates: as last rendered (with the slight
    /// zoom-in some lenses need for distortion), or as expected before the first render.
    private var wholeFrameCrop: CGRect {
        if let result {
            let crop = result.frame.crop, window = result.view
            let width = crop.width / window.width, height = crop.height / window.height
            return CGRect(x: crop.minX - window.minX * width, y: crop.minY - window.minY * height, width: width, height: height)
        }
        guard let photo, let lens else { return LensRenderRequest.wholeFrame }
        return LensRenderer.frame(photo: photo, lens: lens, matchFieldOfView: matchFieldOfView, center: frameCenter).frame
    }

    /// The part of the photo on screen, in normalised source coordinates: the lens's frame cut to
    /// the zoom window. Taps, the focus box and the compare view all map through it.
    var displayCrop: CGRect {
        let whole = wholeFrameCrop
        return CGRect(x: whole.minX + view.minX * whole.width, y: whole.minY + view.minY * whole.height,
                      width: whole.width * view.width, height: whole.height * view.height)
    }

    var displayAspect: CGFloat {
        guard let photo else { return 1 }
        let crop = preview == .frame ? LensRenderRequest.wholeFrame : displayCrop
        return crop.width * CGFloat(photo.image.width) / max(crop.height * CGFloat(photo.image.height), 1)
    }

    /// The lens's view inside the full photo, for the framing overlay.
    var frameRect: CGRect {
        guard let photo, let lens else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return LensRenderer.frame(photo: photo, lens: lens, matchFieldOfView: matchFieldOfView, center: frameCenter).frame
    }

    /// Whether the lens shows only part of the photo, so there's a view to move.
    var showsPartOfPhoto: Bool { frameRect.width < 0.98 }
    var canReframe: Bool { canEdit && showsPartOfPhoto }

    var canEdit: Bool { depthMap != nil && phase != .saving }
    var canExport: Bool { result != nil && phase != .rendering && phase != .saving }
    var isWorking: Bool { phase == .loading || phase == .predicting || phase == .rendering }
    var focusDistance: Double? { result?.focusDistance }
    /// Whether this photo could be developed for film presets.
    var canUseFilm: Bool { photo?.developed != nil }
    /// The photo came with raw data, so presets start from unprocessed light.
    var isRaw: Bool { photo?.developed?.source == .raw }

    private var filmSettings: FilmSettings? {
        guard let film, canUseFilm else { return nil }
        return FilmSettings(presetID: film.id, strength: filmStrength, effects: filmEffects)
    }

    /// The grain, glow and corners in use: the adjusted ones, or the film's own.
    var currentFilmEffects: FilmEffects { filmEffects ?? film?.effects ?? .none }

    /// How much the lens's own field of view crops the photo, in plain words.
    var framingNote: String? {
        guard matchFieldOfView, let photo, let lens else { return nil }
        let equivalent = lens.sensor.equivalentFocalLength(lens.focalLength)
        let geometry = LensRenderer.frame(photo: photo, lens: lens, matchFieldOfView: true)
        let factor = Double(1 / geometry.frame.width)
        guard factor > 1.02 else { return "This lens sees at least as much as your photo, so nothing is cropped." }
        let zoom = equivalent / 24
        let hint = zoom >= 1.8 && photo.captureFocalLength < equivalent * 0.6
            ? " For more detail, take the photo with the camera's zoom lens." : ""
        return "Zoomed in \(factor.formatted(.number.precision(.fractionLength(1))))× to what this lens sees.\(hint)"
    }

    func loadPhoto(_ input: PhotoInput = .example) {
        generation += 1
        let token = generation
        predictionTask?.cancel()
        renderTask?.cancel()
        photo = nil
        result = nil
        depthMap = nil
        comparisonImage = nil
        hasLittleDepth = false
        filmPreviews = [:]
        warmTask?.cancel()
        stopCache = [:]
        stopCacheKey = nil
        underlay = nil
        view = LensRenderRequest.wholeFrame
        preview = .edited
        let isExample = if case .example = input { true } else { false }
        // The example's subject is the fountain on the left.
        let start = isExample ? CGPoint(x: 0.21, y: 0.62) : CGPoint(x: 0.5, y: 0.5)
        focusPoint = start
        frameCenter = start
        phase = .loading

        predictionTask = Task { [weak self, decoder, estimator] in
            do {
                let photo = try await decoder.load(input)
                try Task.checkCancellation()
                guard let self, self.generation == token else { return }
                self.photo = photo
                self.phase = .predicting
                self.makeUnderlay(for: photo, token: token)
                self.makeFilmPreviews(for: photo, token: token)

                let map = try await estimator.estimate(photo.image)
                try Task.checkCancellation()
                guard self.generation == token else { return }
                let span = SubjectFinder.depthSpan(depthMap: map, metricScale: self.metricScale(for: photo, depthMap: map))
                if !isExample {
                    // Start focused on the main subject; the user can tap anywhere else.
                    let subject = await Task.detached(priority: .userInitiated) {
                        SubjectFinder.focusPoint(for: photo.image, depthMap: map)
                    }.value
                    try Task.checkCancellation()
                    guard self.generation == token else { return }
                    self.focusPoint = subject
                    self.frameCenter = subject
                }
                self.hasLittleDepth = span < Self.littleDepthSpan
                self.depthMap = map
                self.render()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self, self.generation == token else { return }
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    func reportImportError() {
        phase = .failed("Depth Lens couldn't open that photo. Try another one.")
    }

    /// `point` is in normalised coordinates of the picture on screen.
    func setFocus(displayPoint point: CGPoint) {
        guard canEdit else { return }
        let crop = displayCrop
        let source = CGPoint(x: crop.minX + min(max(point.x, 0), 1) * crop.width,
                             y: crop.minY + min(max(point.y, 0), 1) * crop.height)
        if preview != .edited { setPreview(.edited) }
        guard source != focusPoint else { return }
        focusPoint = source
        render()
    }

    var focusDisplayPoint: CGPoint {
        let crop = displayCrop
        return CGPoint(x: (focusPoint.x - crop.minX) / max(crop.width, 1e-9), y: (focusPoint.y - crop.minY) / max(crop.height, 1e-9))
    }

    /// Zooms and crops to `rect`, a window on the lens's frame. Live while pinching; the render
    /// runs when `commit` is true.
    func setView(_ rect: CGRect, commit: Bool) {
        guard canEdit else { return }
        let clamped = LensRenderRequest.clampedView(rect, maxZoom: maxZoom)
        if clamped != view { view = clamped }
        guard commit else { return }
        // The original and the depth map follow the zoom too.
        if preview == .original || preview == .depth { setPreview(preview) }
        guard result?.view != view else { return }
        render()
    }

    func resetZoom() {
        setView(LensRenderRequest.wholeFrame, commit: true)
    }
    // MARK: - Favourites

    nonisolated static func favoriteKey(look: LensLook) -> String { "look:" + look.id }
    nonisolated static func favoriteKey(lens: LensSpec) -> String { "lens:" + lens.id }
    nonisolated static func favoriteKey(film: FilmPreset) -> String { "film:" + film.id }

    func isFavorite(_ key: String) -> Bool { favorites.contains(key) }

    /// Favourites a look, lens or film (it moves to the front of its row), or un-favourites it.
    func toggleFavorite(_ key: String) {
        if let index = favorites.firstIndex(of: key) {
            favorites.remove(at: index)
        } else {
            favorites.insert(key, at: 0)
        }
        UserDefaults.standard.set(favorites, forKey: "favorites")
    }

    func togglePreview(_ mode: Preview) {
        setPreview(preview == mode ? .edited : mode)
    }

    /// Shows the untouched photo while the compare button is held.
    func showOriginal(_ showing: Bool) {
        if showing {
            if preview == .edited, result != nil { setPreview(.original) }
        } else if preview == .original {
            setPreview(.edited)
        }
    }

    /// Moves the lens's view over the photo. The render runs when the drag ends.
    func moveFrame(to center: CGPoint, commit: Bool) {
        guard canEdit else { return }
        let rect = frameRect
        let clamped = CGPoint(x: min(max(center.x, rect.width / 2), 1 - rect.width / 2),
                              y: min(max(center.y, rect.height / 2), 1 - rect.height / 2))
        frameCenter = clamped
        guard commit else { return }
        // Keep the focus point inside the new view.
        let view = frameRect
        if !view.contains(focusPoint) { focusPoint = CGPoint(x: view.midX, y: view.midY) }
        result = nil
        render()
    }

    private func setPreview(_ mode: Preview) {
        preview = mode
        comparisonImage = nil
        guard mode != .edited, let photo else { return }
        let crop = displayCrop
        comparisonCrop = crop
        let source: CGImage?
        switch mode {
        case .original: source = photo.image
        case .depth: source = depthMap?.previewImage()
        case .edited, .frame: source = nil
        }
        guard let source else { return }
        let rect = CGRect(x: crop.minX * CGFloat(source.width), y: crop.minY * CGFloat(source.height),
                          width: crop.width * CGFloat(source.width), height: crop.height * CGFloat(source.height)).integral
        comparisonImage = source.cropping(to: rect) ?? source
    }

    func setLook(_ newLook: LensLook) {
        guard canEdit, let newLens = newLook.lens, newLook.id != look?.id else { return }
        look = newLook
        apply(lens: newLens, control: newLook.control)
    }

    /// A lens picked from the full catalogue.
    func setLens(_ newLens: LensSpec) {
        guard canEdit, newLens.id != lens?.id else { return }
        look = LensLooks.look(for: newLens, control: 0)
        apply(lens: newLens, control: 0)
    }

    private func apply(lens newLens: LensSpec, control newControl: Double) {
        let previousFrame = frameRect
        lens = newLens
        control = newControl
        // Keep the blur setting; each lens maps it onto its own stops.
        aperture = newLens.aperture(forBlur: blur)
        setPreview(.edited)
        // Keep the last picture on screen unless the new lens frames the photo differently; a
        // zoom on the old framing no longer means the same thing.
        if frameRect != previousFrame {
            result = nil
            view = LensRenderRequest.wholeFrame
        }
        render()
    }

    /// Live while dragging: renders whenever the blur reaches a different stop.
    func setBlur(_ value: Double) {
        guard canEdit, let lens else { return }
        blur = min(max(value, 0), 1)
        let stop = lens.aperture(forBlur: blur)
        guard stop != aperture else { return }
        stopDirection = stop > aperture ? 1 : -1
        aperture = stop
        setPreview(.edited)
        render()
    }

    /// Live value while dragging; the render runs when `commit` is true.
    func setControl(_ value: Double, commit: Bool) {
        guard canEdit, let lensControl = lens?.control else { return }
        let low = lensControl.isTwoWay ? -1.0 : 0.0
        control = min(max(value, low), 1)
        guard commit else { return }
        setPreview(.edited)
        render()
    }

    /// A film preset as it comes, or nil for the photo as the iPhone made it. Choosing the film in
    /// use again undoes changes to its effects.
    func setFilm(_ preset: FilmPreset?) {
        guard canEdit, preset?.id != film?.id || filmEffects != nil else { return }
        film = preset
        filmEffects = nil
        setPreview(.edited)
        render()
    }

    /// A film with its own grain, glow and corners, such as one saved on the Mac.
    func setFilm(_ preset: FilmPreset, effects: FilmEffects) {
        guard canEdit else { return }
        let adjusted: FilmEffects? = effects == preset.effects ? nil : effects
        guard preset.id != film?.id || adjusted != filmEffects else { return }
        film = preset
        filmEffects = adjusted
        setPreview(.edited)
        render()
    }

    /// Live while dragging a slider; the render runs when `commit` is true.
    func setFilmEffects(_ effects: FilmEffects, commit: Bool) {
        guard canEdit, let film else { return }
        filmEffects = effects == film.effects ? nil : effects
        guard commit else { return }
        setPreview(.edited)
        render()
    }

    /// Live value while dragging; the render runs when `commit` is true.
    func setFilmStrength(_ value: Double, commit: Bool) {
        guard canEdit else { return }
        filmStrength = min(max(value, 0), 1)
        guard commit, film != nil else { return }
        setPreview(.edited)
        render()
    }

    private func makeFilmPreviews(for photo: LensPhoto, token: Int) {
        Task.detached(priority: .utility) { [weak self] in
            var previews: [String: CGImage] = [:]
            if let developed = photo.developed {
                previews = FilmDeveloper.previews(of: developed.thumbnail, tone: developed.tone, presets: FilmPresets.all)
            }
            if let original = Self.squareThumbnail(photo.image, side: 132) { previews["iphone"] = original }
            await MainActor.run { [previews] in
                guard let self, self.generation == token else { return }
                self.filmPreviews = previews
            }
        }
    }

    private func makeUnderlay(for photo: LensPhoto, token: Int) {
        Task.detached(priority: .userInitiated) { [weak self] in
            let image = Self.downsampled(photo.image, longSide: 1600)
            await MainActor.run { [image] in
                guard let self, self.generation == token else { return }
                self.underlay = image
            }
        }
    }

    nonisolated private static func downsampled(_ image: CGImage, longSide: Int) -> CGImage? {
        let scale = min(1, Double(longSide) / Double(max(image.width, image.height)))
        let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    nonisolated private static func squareThumbnail(_ image: CGImage, side: Int) -> CGImage? {
        let crop = min(image.width, image.height)
        guard crop > 0, let square = image.cropping(to: CGRect(x: (image.width - crop) / 2, y: (image.height - crop) / 2,
                                                               width: crop, height: crop)),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(square, in: CGRect(x: 0, y: 0, width: side, height: side))
        return context.makeImage()
    }

    func setMatchFieldOfView(_ value: Bool) {
        guard canEdit, value != matchFieldOfView else { return }
        matchFieldOfView = value
        if !value, preview == .frame { preview = .edited }
        setPreview(.edited)
        result = nil
        view = LensRenderRequest.wholeFrame
        render()
    }

    /// Full-resolution JPEG of the current settings, rendered on demand.
    func exportJPEG() async throws -> Data {
        guard let photo, let depthMap, let lens else { throw CocoaError(.fileNoSuchFile) }
        let request = LensRenderRequest(lensID: lens.id, aperture: aperture, focus: focusPoint,
                                        matchFieldOfView: matchFieldOfView, frameCenter: frameCenter, control: control,
                                        film: filmSettings, view: view)
        let scale = metricScale(for: photo, depthMap: depthMap)
        let rendered = try await renderer.render(photo: photo, depthMap: depthMap, metricScale: scale, lens: lens,
                                                 request: request, quality: .export)
        return try LensRenderer.jpegData(rendered.image)
    }

    func saveToPhotos() {
        guard canExport else { return }
        let token = generation
        phase = .saving
        Task {
            let authorization = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard generation == token else { return }
            guard authorization == .authorized || authorization == .limited else {
                #if os(macOS)
                phase = .failed("To save, allow Depth Lens to add photos in System Settings, under Privacy & Security, then Photos.")
                #else
                phase = .failed("To save, allow Depth Lens to add photos in the Settings app.")
                #endif
                return
            }
            do {
                let data = try await exportJPEG()
                guard generation == token else { return }
                // Photos runs the transaction on its own queue.
                let created = CreatedAsset()
                try await PHPhotoLibrary.shared().performChanges { @Sendable in
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, data: data, options: nil)
                    created.identifier = request.placeholderForCreatedAsset?.localIdentifier
                }
                guard generation == token else { return }
                savedAssetID = created.identifier
                UserDefaults.standard.set(created.identifier, forKey: "lastSavedAssetID")
                phase = .saved
            } catch {
                guard generation == token else { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func metricScale(for photo: LensPhoto, depthMap: DepthMap) -> Double {
        // Convert the EXIF focal length to pixels in the model's fitted photo.
        let modelWidth = Double(depthMap.modelWidth ?? DepthEstimator.inputSize(for: photo.image).width)
        let diagonal = hypot(Double(depthMap.width), Double(depthMap.height))
        return photo.captureFocalLength * diagonal / (hypot(36, 24) * modelWidth)
    }

    private func render() {
        guard let photo, let depthMap, let lens else { return }
        renderTask?.cancel()
        warmTask?.cancel()
        let token = generation
        let request = LensRenderRequest(lensID: lens.id, aperture: aperture, focus: focusPoint,
                                        matchFieldOfView: matchFieldOfView, frameCenter: frameCenter, control: control,
                                        film: filmSettings, view: view)
        var base = request
        base.aperture = 0
        let key = StopKey(photo: photo.id, generation: token, request: base)
        if key != stopCacheKey {
            stopCache = [:]
            stopCacheKey = key
        }
        // A stop rendered ahead of time shows at once.
        if let cached = stopCache[request.aperture] {
            result = cached
            phase = .ready
            warmStops()
            return
        }
        let scale = metricScale(for: photo, depthMap: depthMap)
        phase = .rendering
        renderTask = Task { [weak self, renderer] in
            do {
                // Skip intermediate values while the user drags.
                try await Task.sleep(for: .milliseconds(50))
                let rendered = try await renderer.render(photo: photo, depthMap: depthMap, metricScale: scale, lens: lens,
                                                         request: request, quality: .preview)
                try Task.checkCancellation()
                guard let self, self.generation == token else { return }
                self.result = rendered
                self.phase = .ready
                if self.stopCacheKey == key { self.stopCache[request.aperture] = rendered }
                self.warmStops()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self, self.generation == token else { return }
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    /// After a short pause, renders the stops around the current one in the background, nearest
    /// first and leaning the way the aperture last moved, so turning to them is instant. Any
    /// change cancels it.
    private func warmStops() {
        warmTask?.cancel()
        guard let photo, let depthMap, let lens, let key = stopCacheKey else { return }
        let stops = lens.blurStops.sorted()
        guard let current = stops.firstIndex(where: { abs(log($0 / aperture)) < 0.02 }) else { return }
        let lean = stopDirection
        func cost(_ index: Int) -> Double {
            let distance = index - current
            return Double(abs(distance)) - (distance.signum() == lean ? 0.5 : 0)
        }
        let order = stops.indices
            .filter { $0 != current && stopCache[stops[$0]] == nil }
            .sorted { cost($0) < cost($1) }
            .prefix(Self.stopCacheLimit - 1)
            .map { stops[$0] }
        guard !order.isEmpty else { return }
        let base = key.request
        let scale = metricScale(for: photo, depthMap: depthMap)
        warmTask = Task(priority: .utility) { [weak self, renderer] in
            // Wait for a pause, so taps and drags aren't slowed by renders they don't need.
            try? await Task.sleep(for: .milliseconds(250))
            for stop in order {
                if Task.isCancelled { return }
                var request = base
                request.aperture = stop
                guard let rendered = try? await renderer.render(photo: photo, depthMap: depthMap, metricScale: scale,
                                                                lens: lens, request: request, quality: .preview),
                      !Task.isCancelled, let self, self.stopCacheKey == key else { return }
                self.stopCache[stop] = rendered
                self.trimStopCache()
            }
        }
    }

    /// Keeps the renders nearest the current stop.
    private func trimStopCache() {
        guard stopCache.count > Self.stopCacheLimit else { return }
        let current = aperture
        let keep = Set(stopCache.keys.sorted { abs(log($0 / current)) < abs(log($1 / current)) }.prefix(Self.stopCacheLimit))
        stopCache = stopCache.filter { keep.contains($0.key) }
    }
}

/// The new photo's identifier, filled in on Photos' queue while saving.
private final class CreatedAsset: @unchecked Sendable {
    var identifier: String?
}
