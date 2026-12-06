import AVFoundation
import SwiftUI
import UIKit

/// A photo from Depth Lens's camera: the iPhone's processed photo and, where the iPhone can shoot
/// it, the Apple ProRAW file of the same moment.
struct CameraCapture: Sendable {
    let processed: Data
    let raw: Data?
}

/// Depth Lens's camera. It shoots Apple ProRAW alongside the processed photo, so film presets can
/// start from light the iPhone hasn't processed.
struct ProCamera: View {
    static var isAvailable: Bool { AVCaptureDevice.default(for: .video) != nil }

    let finish: (CameraCapture?) -> Void
    @StateObject private var camera = CameraModel()
    @State private var focusPoint: CGPoint?
    @State private var focusTaps = 0
    @State private var shutterPresses = 0
    @Environment(\.openURL) private var openURL
    private let accent = Studio.accent

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                viewfinder
                Spacer(minLength: 12)
                if let message = camera.message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.red.opacity(0.95))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 10)
                }
                lensPicker
                shutterRow
            }
        }
        .preferredColorScheme(.dark)
        .tint(accent)
        .statusBarHidden()
        .task { await camera.start() }
        .onDisappear { camera.stop() }
        .sensoryFeedback(.impact(weight: .heavy), trigger: shutterPresses)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.9), trigger: focusTaps)
        .sensoryFeedback(.selection, trigger: camera.lensIndex)
    }

    private var topBar: some View {
        HStack {
            Spacer()
            if camera.status == .running {
                Text(camera.shootsRAW ? "RAW" : "HEIF")
                    .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    .foregroundStyle(camera.shootsRAW ? Color.black : Color.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(camera.shootsRAW ? AnyShapeStyle(accent) : AnyShapeStyle(Color.white.opacity(0.15)),
                                in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .accessibilityLabel(camera.shootsRAW ? "Shooting raw" : "This iPhone can't shoot raw")
            }
            Spacer()
        }
        .frame(height: 44)
    }

    private var viewfinder: some View {
        GeometryReader { proxy in
            ZStack {
                CameraPreview(camera: camera)
                if let focusPoint {
                    FocusReticle(color: accent)
                        .keyframeAnimator(initialValue: 1.0, trigger: focusTaps) { content, scale in
                            content.scaleEffect(scale)
                        } keyframes: { _ in
                            CubicKeyframe(1.4, duration: 0.01)
                            SpringKeyframe(1.0, duration: 0.4, spring: .bouncy)
                        }
                        .position(focusPoint)
                        .allowsHitTesting(false)
                }
                ShutterFlash(trigger: shutterPresses)
                if camera.isCapturing {
                    HStack(spacing: 8) {
                        ProgressView()
                            .tint(.white)
                        Text(camera.shootsRAW ? "Saving raw" : "Saving")
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.6), in: Capsule())
                }
                statusOverlay
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard camera.status == .running else { return }
                focusPoint = location
                focusTaps += 1
                camera.focus(at: location)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .aspectRatio(3 / 4, contentMode: .fit)
        .clipped()
        .task(id: focusTaps) {
            // The focus box fades once the camera has locked on, like on a real camera.
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(.easeOut(duration: 0.3)) { focusPoint = nil }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Viewfinder")
        .accessibilityHint("Tap to focus.")
    }

    @ViewBuilder
    private var statusOverlay: some View {
        switch camera.status {
        case .starting, .running:
            EmptyView()
        case .denied:
            VStack(spacing: 12) {
                Text("Depth Lens needs the camera to take photos.")
                    .multilineTextAlignment(.center)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.black)
            }
            .padding(24)
        case .unavailable:
            Text("The camera isn't available right now.")
                .multilineTextAlignment(.center)
                .padding(24)
        }
    }

    private var lensPicker: some View {
        HStack(spacing: 12) {
            ForEach(camera.lenses.indices, id: \.self) { index in
                let lens = camera.lenses[index]
                let selected = index == camera.lensIndex
                Button {
                    camera.selectLens(index)
                } label: {
                    Text(selected ? lens.label + "×" : lens.label)
                        .font(.system(size: selected ? 13 : 11, weight: .bold, design: .rounded))
                        .foregroundStyle(selected ? accent : .white)
                        .frame(width: selected ? 40 : 32, height: selected ? 40 : 32)
                        .background(.white.opacity(0.14), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(lens.label) times")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.white.opacity(0.06), in: Capsule())
        .animation(.snappy(duration: 0.2), value: camera.lensIndex)
        .opacity(camera.lenses.count > 1 ? 1 : 0)
        .padding(.bottom, 20)
    }

    private var shutterRow: some View {
        HStack {
            Button("Cancel") { finish(nil) }
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 90, alignment: .leading)
            Spacer()
            Button {
                shutterPresses += 1
                Task {
                    if let capture = await camera.capture() { finish(capture) }
                }
            } label: {
                ZStack {
                    Circle()
                        .strokeBorder(.white, lineWidth: 4)
                        .frame(width: 78, height: 78)
                    Circle()
                        .fill(.white)
                        .frame(width: 64, height: 64)
                }
                .contentShape(Circle())
            }
            .buttonStyle(ShutterButtonStyle())
            .disabled(camera.status != .running || camera.isCapturing)
            .opacity(camera.status == .running ? 1 : 0.4)
            .accessibilityLabel("Take photo")
            Spacer()
            Color.clear
                .frame(width: 90, height: 1)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }
}

/// The shutter button sinks a little while pressed.
private struct ShutterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Model

@MainActor
final class CameraModel: ObservableObject {
    enum Status: Equatable {
        case starting, running, denied, unavailable
    }

    /// One of the iPhone's cameras, as a zoom factor of the virtual camera and the label people
    /// know from the Camera app (0.5, 1, 4).
    struct Lens: Equatable, Sendable {
        let zoomFactor: CGFloat
        let label: String
    }

    @Published private(set) var status: Status = .starting
    @Published private(set) var lenses: [Lens] = []
    @Published private(set) var lensIndex = 0
    @Published private(set) var shootsRAW = false
    @Published private(set) var isCapturing = false
    @Published private(set) var message: String?

    let service = CameraService()
    private weak var previewLayer: AVCaptureVideoPreviewLayer?
    private var rotation: AVCaptureDevice.RotationCoordinator?

    func start() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                status = .denied
                return
            }
        default:
            status = .denied
            return
        }
        do {
            let setup = try await service.configure()
            lenses = setup.lenses
            lensIndex = setup.selectedLens
            shootsRAW = setup.shootsRAW
            await service.start()
            status = .running
            makeRotationCoordinator()
        } catch {
            status = .unavailable
        }
    }

    func stop() {
        service.stop()
    }

    func attach(_ layer: AVCaptureVideoPreviewLayer) {
        layer.session = service.session
        previewLayer = layer
        makeRotationCoordinator()
    }

    /// Keeps the viewfinder level and gives each photo the way the phone was held.
    private func makeRotationCoordinator() {
        guard rotation == nil, status == .running, let layer = previewLayer, let device = service.device else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
        rotation = coordinator
        let angle = coordinator.videoRotationAngleForHorizonLevelPreview
        if let connection = layer.connection, connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
    }

    func selectLens(_ index: Int) {
        guard lenses.indices.contains(index), index != lensIndex else { return }
        lensIndex = index
        service.setZoom(lenses[index].zoomFactor)
    }

    /// `point` is in the viewfinder's coordinates.
    func focus(at point: CGPoint) {
        guard let layer = previewLayer else { return }
        service.focus(at: layer.captureDevicePointConverted(fromLayerPoint: point))
    }

    func capture() async -> CameraCapture? {
        guard status == .running, !isCapturing else { return nil }
        isCapturing = true
        message = nil
        defer { isCapturing = false }
        let angle = rotation?.videoRotationAngleForHorizonLevelCapture ?? 90
        do {
            return try await service.capture(rotationAngle: angle)
        } catch {
            message = "That photo didn't save. Try again."
            return nil
        }
    }
}

// MARK: - Capture session

/// Owns the capture session. Everything that touches the session or the device runs on `queue`.
final class CameraService: NSObject, @unchecked Sendable {
    struct Setup: Sendable {
        let lenses: [CameraModel.Lens]
        let selectedLens: Int
        let shootsRAW: Bool
    }

    enum CameraError: Error {
        case unavailable, captureFailed
    }

    let session = AVCaptureSession()
    private(set) var device: AVCaptureDevice?
    private let output = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "DepthLens.camera")
    private let lock = NSLock()
    private var pending: [Int64: Pending] = [:]
    private var subjectObserver: NSObjectProtocol?

    private final class Pending: @unchecked Sendable {
        let continuation: CheckedContinuation<CameraCapture, Error>
        var processed: Data?
        var raw: Data?
        var error: Error?

        init(continuation: CheckedContinuation<CameraCapture, Error>) {
            self.continuation = continuation
        }
    }

    deinit {
        if let subjectObserver { NotificationCenter.default.removeObserver(subjectObserver) }
    }

    func configure() async throws -> Setup {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    continuation.resume(returning: try self.configureNow())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func configureNow() throws -> Setup {
        if let device { return setup(for: device) }
        let types: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera,
                                                   .builtInWideAngleCamera]
        guard let device = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .back).devices.first
        else { throw CameraError.unavailable }
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        session.sessionPreset = .photo
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw CameraError.unavailable
        }
        session.addInput(input)
        session.addOutput(output)
        output.maxPhotoQualityPrioritization = .quality
        if output.isAppleProRAWSupported { output.isAppleProRAWEnabled = true }
        session.commitConfiguration()
        self.device = device

        let made = setup(for: device)
        if (try? device.lockForConfiguration()) != nil {
            // Change cameras only when the zoom asks for it, never on its own in low light or
            // close up, so the raw file always has the framing the viewfinder showed.
            if device.isVirtualDevice, device.primaryConstituentDeviceSwitchingBehavior != .unsupported {
                device.setPrimaryConstituentDeviceSwitchingBehavior(.restricted, restrictedSwitchingBehaviorConditions: [])
            }
            if made.lenses.indices.contains(made.selectedLens) {
                device.videoZoomFactor = made.lenses[made.selectedLens].zoomFactor
            }
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            device.unlockForConfiguration()
        }
        subjectObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureDevice.subjectAreaDidChangeNotification, object: device, queue: nil
        ) { [weak self] _ in
            self?.resumeContinuousFocus()
        }
        return made
    }

    /// One lens per camera in the virtual device, labelled relative to the main (1×) camera.
    private func setup(for device: AVCaptureDevice) -> Setup {
        let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }
        let hasUltraWide = device.constituentDevices.contains { $0.deviceType == .builtInUltraWideCamera }
        let main: CGFloat = hasUltraWide ? (switchOvers.first ?? 1) : 1
        let lenses = ([CGFloat(1)] + switchOvers).map { zoom in
            CameraModel.Lens(zoomFactor: zoom, label: Self.label(zoom / main))
        }
        let selected = lenses.firstIndex { abs($0.zoomFactor - main) < 0.01 } ?? 0
        return Setup(lenses: lenses, selectedLens: selected, shootsRAW: output.isAppleProRAWEnabled)
    }

    private static func label(_ value: CGFloat) -> String {
        if abs(value - value.rounded()) < 0.05 { return String(format: "%.0f", value) }
        return String(format: "%.1f", value)
    }

    func start() async {
        await withCheckedContinuation { continuation in
            queue.async {
                if !self.session.isRunning { self.session.startRunning() }
                continuation.resume()
            }
        }
    }

    func stop() {
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    func setZoom(_ factor: CGFloat) {
        queue.async {
            guard let device = self.device, (try? device.lockForConfiguration()) != nil else { return }
            device.videoZoomFactor = min(max(factor, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
            device.unlockForConfiguration()
        }
    }

    /// Focuses and meters on a point, in the device's 0...1 coordinates.
    func focus(at point: CGPoint) {
        queue.async {
            guard let device = self.device, (try? device.lockForConfiguration()) != nil else { return }
            if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(.autoFocus) {
                device.focusPointOfInterest = point
                device.focusMode = .autoFocus
            }
            if device.isExposurePointOfInterestSupported, device.isExposureModeSupported(.autoExpose) {
                device.exposurePointOfInterest = point
                device.exposureMode = .autoExpose
            }
            device.isSubjectAreaChangeMonitoringEnabled = true
            device.unlockForConfiguration()
        }
    }

    /// When the scene changes after a tap, go back to following it.
    private func resumeContinuousFocus() {
        queue.async {
            guard let device = self.device, (try? device.lockForConfiguration()) != nil else { return }
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            device.isSubjectAreaChangeMonitoringEnabled = false
            device.unlockForConfiguration()
        }
    }

    func capture(rotationAngle: CGFloat) async throws -> CameraCapture {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let settings = self.makeSettings()
                if let connection = self.output.connection(with: .video), connection.isVideoRotationAngleSupported(rotationAngle) {
                    connection.videoRotationAngle = rotationAngle
                }
                self.lock.withLock { self.pending[settings.uniqueID] = Pending(continuation: continuation) }
                self.output.capturePhoto(with: settings, delegate: self)
            }
        }
    }

    private func makeSettings() -> AVCapturePhotoSettings {
        let processed: [String: Any]? = output.availablePhotoCodecTypes.contains(.hevc)
            ? [AVVideoCodecKey: AVVideoCodecType.hevc] : nil
        let settings: AVCapturePhotoSettings
        if output.isAppleProRAWEnabled,
           let raw = output.availableRawPhotoPixelFormatTypes.first(where: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }) {
            settings = AVCapturePhotoSettings(rawPixelFormatType: raw, processedFormat: processed ?? [AVVideoCodecKey: AVVideoCodecType.jpeg])
        } else if let processed {
            settings = AVCapturePhotoSettings(format: processed)
        } else {
            settings = AVCapturePhotoSettings()
        }
        settings.photoQualityPrioritization = .quality
        settings.flashMode = .off
        return settings
    }
}

extension CameraService: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = photo.fileDataRepresentation()
        let isRaw = photo.isRawPhoto
        let id = photo.resolvedSettings.uniqueID
        lock.withLock {
            guard let entry = pending[id] else { return }
            if let error { entry.error = error }
            if isRaw { entry.raw = data } else { entry.processed = data }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        let entry = lock.withLock { pending.removeValue(forKey: resolvedSettings.uniqueID) }
        guard let entry else { return }
        if let processed = entry.processed {
            entry.continuation.resume(returning: CameraCapture(processed: processed, raw: entry.raw))
        } else {
            entry.continuation.resume(throwing: error ?? entry.error ?? CameraError.captureFailed)
        }
    }
}

// MARK: - Viewfinder

private struct CameraPreview: UIViewRepresentable {
    let camera: CameraModel

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.previewLayer.videoGravity = .resizeAspectFill
        camera.attach(view.previewLayer)
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {}
}

private final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    // The layer class above guarantees the type.
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}
