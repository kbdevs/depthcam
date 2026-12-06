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

    private let decoder = ImageDecoder()
    private let estimator = DepthEstimator()
    private let renderer = LensRenderer()
    private var depthMap: DepthMap?
    private var generation = 0
    private var predictionTask: Task<Void, Never>?
    private var renderTask: Task<Void, Never>?

    deinit {
        predictionTask?.cancel()
        renderTask?.cancel()
    }

    var displayImage: CGImage? {
        switch preview {
        case .edited: result?.image ?? comparisonImage ?? photo?.image
        case .original, .depth: comparisonImage ?? result?.image ?? photo?.image
        case .frame: photo?.image
        }
    }

    /// The frame currently shown: the last render's crop, or the expected crop while rendering.
    var frame: LensFrame {
        if let result { return result.frame }
        guard let photo, let lens else { return .identity(size: CGSize(width: 1, height: 1)) }
        let crop = LensRenderer.frame(photo: photo, lens: lens, matchFieldOfView: matchFieldOfView, center: frameCenter).frame
        return LensFrame(crop: crop, outputSize: CGSize(width: Double(photo.image.width) * crop.width,
                                                        height: Double(photo.image.height) * crop.height))
    }

    var displayAspect: CGFloat {
        if preview == .frame, let photo { return CGFloat(photo.image.width) / CGFloat(max(photo.image.height, 1)) }
        let size = frame.outputSize
        return size.height > 0 ? size.width / size.height : 1
    }

    /// The lens's view inside the full photo, for the framing overlay.
    var frameRect: CGRect {
        guard let photo, let lens else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return LensRenderer.frame(photo: photo, lens: lens, matchFieldOfView: matchFieldOfView, center: frameCenter).frame
    }

    /// Whether the lens shows only part of the photo, so its view can be moved.
    var canReframe: Bool { canEdit && frameRect.width < 0.98 }

    var canEdit: Bool { depthMap != nil && phase != .saving }
    var canExport: Bool { result != nil && phase != .rendering && phase != .saving }
    var isWorking: Bool { phase == .loading || phase == .predicting || phase == .rendering }
    var focusDistance: Double? { result?.focusDistance }

    /// How much the lens's own field of view crops the photo, in plain words.
    var framingNote: String? {
        guard matchFieldOfView, let photo, let lens else { return nil }
        let equivalent = lens.sensor.equivalentFocalLength(lens.focalLength)
        let geometry = LensRenderer.frame(photo: photo, lens: lens, matchFieldOfView: true)
        let factor = Double(1 / geometry.frame.width)
        guard factor > 1.02 else { return "This lens sees at least as much as your photo, so nothing is cropped." }
        let zoom = equivalent / 24
        let hint = zoom >= 1.8 && photo.captureFocalLength < equivalent * 0.6
            ? " For more detail, take the photo at \(zoom >= 3.6 ? "4" : "2")×." : ""
        return "Zoomed in \(factor.formatted(.number.precision(.fractionLength(1))))× to what this lens sees.\(hint)"
    }

    func loadPhoto(_ data: Data? = nil) {
        generation += 1
        let token = generation
        predictionTask?.cancel()
        renderTask?.cancel()
        photo = nil
        result = nil
        depthMap = nil
        comparisonImage = nil
        hasLittleDepth = false
        preview = .edited
        // The example's subject is the fountain on the left.
        let start = data == nil ? CGPoint(x: 0.21, y: 0.62) : CGPoint(x: 0.5, y: 0.5)
        focusPoint = start
        frameCenter = start
        phase = .loading

        predictionTask = Task { [weak self, decoder, estimator] in
            do {
                let photo = try await decoder.load(data)
                try Task.checkCancellation()
                guard let self, self.generation == token else { return }
                self.photo = photo
                self.phase = .predicting

                let map = try await estimator.estimate(photo.image)
                try Task.checkCancellation()
                guard self.generation == token else { return }
                let span = SubjectFinder.depthSpan(depthMap: map, metricScale: self.metricScale(for: photo, depthMap: map))
                if data != nil {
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

    /// `point` is in normalised coordinates of the displayed frame.
    func setFocus(displayPoint point: CGPoint) {
        guard canEdit else { return }
        let source = frame.sourcePoint(fromOutput: CGPoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1)))
        if preview != .edited { setPreview(.edited) }
        guard source != focusPoint else { return }
        focusPoint = source
        render()
    }

    var focusDisplayPoint: CGPoint { frame.outputPoint(fromSource: focusPoint) }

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
        let crop = frame.crop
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
        // Keep the last picture on screen unless the new lens frames the photo differently.
        if frameRect != previousFrame { result = nil }
        render()
    }

    /// Live while dragging: renders whenever the blur reaches a different stop.
    func setBlur(_ value: Double) {
        guard canEdit, let lens else { return }
        blur = min(max(value, 0), 1)
        let stop = lens.aperture(forBlur: blur)
        guard stop != aperture else { return }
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

    func setMatchFieldOfView(_ value: Bool) {
        guard canEdit, value != matchFieldOfView else { return }
        matchFieldOfView = value
        if !value, preview == .frame { preview = .edited }
        setPreview(.edited)
        result = nil
        render()
    }

    /// Full-resolution JPEG of the current settings, rendered on demand.
    func exportJPEG() async throws -> Data {
        guard let photo, let depthMap, let lens else { throw CocoaError(.fileNoSuchFile) }
        let request = LensRenderRequest(lensID: lens.id, aperture: aperture, focus: focusPoint,
                                        matchFieldOfView: matchFieldOfView, frameCenter: frameCenter, control: control)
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
                phase = .failed("To save, allow Depth Lens to add photos in the Settings app.")
                return
            }
            do {
                let data = try await exportJPEG()
                guard generation == token else { return }
                // Photos runs the transaction on its own queue.
                try await PHPhotoLibrary.shared().performChanges { @Sendable in
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, data: data, options: nil)
                }
                guard generation == token else { return }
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
        let token = generation
        let request = LensRenderRequest(lensID: lens.id, aperture: aperture, focus: focusPoint,
                                        matchFieldOfView: matchFieldOfView, frameCenter: frameCenter, control: control)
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
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self, self.generation == token else { return }
                self.phase = .failed(error.localizedDescription)
            }
        }
    }
}
