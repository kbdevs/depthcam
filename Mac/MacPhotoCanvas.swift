import AppKit
import SwiftUI

/// The right column: the photo, as large as the window allows.
///
/// Click what should be sharp, or drag to move the focus. Press and hold, or hold Space, to see the
/// original. Pinch on the trackpad, or hold ⌘ and scroll, to zoom and crop; scroll to move around.
struct MacPhotoCanvas: View {
    @ObservedObject var model: DepthLensModel
    @ObservedObject var editor: MacEditorState
    /// Set after the first click on a photo, so the hint stops showing. Shared with the iPhone app's key.
    @AppStorage("hasSetFocus") private var hasSetFocus = false
    @State private var focusClicks = 0
    @State private var press: CanvasPress?
    @State private var magnifyStart: CGRect?
    @State private var frameDragStart: CGPoint?
    @State private var closedNotices: Set<String> = []
    @State private var input = CanvasInput()
    private let accent = Studio.accent

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()
            if model.photo != nil {
                photo
                    .padding(.horizontal, 28)
                    .padding(.vertical, 22)
            } else if model.phase == .loading {
                ProgressView(model.phase.title)
            } else {
                MacWelcome(model: model, editor: editor)
            }
        }
        .onAppear { input.start(model: model) }
        .onDisappear { input.stop() }
        .onChange(of: model.photo?.id) { closedNotices = [] }
    }

    // MARK: The photo

    private var showsHint: Bool {
        !hasSetFocus && model.canEdit && model.preview == .edited && model.phase != .predicting
    }

    /// The latest render at the zoom on screen, the original or depth map while comparing, and the
    /// plain photo underneath, which shows at the edges while a new zoom renders.
    private var photo: some View {
        let target = model.preview == .frame ? LensRenderRequest.wholeFrame : model.displayCrop
        return ZStack {
            Color.clear
            if let underlay = model.underlay {
                PlacedImage(image: underlay, source: LensRenderRequest.wholeFrame, target: target)
            }
            switch model.preview {
            case .edited:
                if let result = model.result {
                    PlacedImage(image: result.image, source: result.frame.crop, target: target)
                }
            case .original, .depth:
                if let comparison = model.comparisonImage {
                    PlacedImage(image: comparison, source: model.comparisonCrop, target: target)
                }
            case .frame:
                EmptyView()
            }
        }
        .aspectRatio(model.displayAspect, contentMode: .fit)
        .clipped()
        .overlay {
            GeometryReader { proxy in
                if model.preview == .frame {
                    framingOverlay(size: proxy.size)
                } else {
                    interaction(size: proxy.size)
                }
            }
        }
        .overlay {
            if model.phase == .predicting {
                DepthScan(color: accent)
            }
        }
        .overlay {
            ShutterFlash(trigger: editor.shutterPresses)
        }
        .overlay(alignment: .top) {
            top
                .padding(12)
                .animation(.easeOut(duration: 0.2), value: showsHint)
        }
        .overlay(alignment: .bottom) {
            HStack(spacing: 8) {
                if model.isWorking || editor.isExporting {
                    WorkingChip(text: workingText)
                        .accessibilityLabel(workingText ?? model.phase.title)
                }
                Spacer(minLength: 0)
                if model.isZoomed {
                    ZoomChip(zoom: model.zoom, accent: accent) {
                        model.resetZoom()
                    }
                    .help("Show the whole photo again (⌘0)")
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .padding(12)
            .animation(.snappy(duration: 0.2), value: model.isZoomed)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A tap on the trackpad as the focus locks, like a camera.
        .sensoryFeedback(.alignment, trigger: focusClicks)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Photo")
        .accessibilityHint("Click the part of the photo you want sharp. Hold Space to see the original.")
    }

    private var workingText: String? {
        if editor.isExporting { return "Exporting full size" }
        return model.phase == .predicting ? "Finding what's near and far" : nil
    }

    /// The focus box, and the clicks, drags, holds, pinches and scrolls on the photo.
    private func interaction(size: CGSize) -> some View {
        ZStack {
            Color.clear
            if model.canEdit && model.preview == .edited {
                let point = model.focusDisplayPoint
                FocusReticle(color: accent)
                    .keyframeAnimator(initialValue: 1.0, trigger: focusClicks) { content, scale in
                        content.scaleEffect(scale)
                    } keyframes: { _ in
                        CubicKeyframe(1.45, duration: 0.01)
                        SpringKeyframe(1.0, duration: 0.45, spring: .bouncy)
                    }
                    .frame(width: 64, height: 64)
                    .position(x: point.x * size.width, y: point.y * size.height)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .gesture(canvasGesture(size: size))
        .simultaneousGesture(magnifyGesture(size: size))
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case let .active(location):
                input.hover = location
                input.size = size
            case .ended:
                input.hover = nil
            }
        }
    }

    @ViewBuilder
    private var top: some View {
        if let notice {
            noticeRow(notice)
                .transition(.opacity)
        } else if let badge = previewBadge {
            CanvasChip(text: badge, systemImage: nil)
                .allowsHitTesting(false)
        } else if showsHint {
            CanvasChip(text: "Click what you want sharp  ·  Hold Space to compare", systemImage: "cursorarrow.click")
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    private var previewBadge: String? {
        switch model.preview {
        case .depth: "Depth map: brighter is closer"
        case .frame: "Drag to choose what the lens sees"
        case .original: "Original"
        case .edited: nil
        }
    }

    private func framingOverlay(size: CGSize) -> some View {
        let rect = model.frameRect
        let frame = CGRect(x: rect.minX * size.width, y: rect.minY * size.height,
                           width: rect.width * size.width, height: rect.height * size.height)
        return ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                path.addRect(frame)
            }
            .fill(.black.opacity(0.55), style: FillStyle(eoFill: true))
            Rectangle()
                .stroke(accent, lineWidth: 2)
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                let start = frameDragStart ?? model.frameCenter
                if frameDragStart == nil { frameDragStart = start }
                model.moveFrame(to: CGPoint(x: start.x + value.translation.width / max(size.width, 1),
                                            y: start.y + value.translation.height / max(size.height, 1)), commit: false)
            }
            .onEnded { value in
                let start = frameDragStart ?? model.frameCenter
                frameDragStart = nil
                model.moveFrame(to: CGPoint(x: start.x + value.translation.width / max(size.width, 1),
                                            y: start.y + value.translation.height / max(size.height, 1)), commit: true)
            })
        .accessibilityLabel("Lens view")
        .accessibilityHint("Drag to choose which part of the photo the lens sees.")
    }

    // MARK: Gestures

    private func setFocus(at point: CGPoint, in size: CGSize, clicked: Bool) {
        guard model.canEdit else { return }
        hasSetFocus = true
        if clicked { focusClicks += 1 }
        model.setFocus(displayPoint: CGPoint(x: point.x / max(size.width, 1), y: point.y / max(size.height, 1)))
    }

    private struct CanvasPress {
        var moved = false
        var comparing = false
        var timer: Task<Void, Never>?
    }

    /// One gesture for the whole photo: a click focuses there, a drag moves the focus, and holding
    /// still for a moment shows the original until the button comes up.
    private func canvasGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                guard model.canEdit, magnifyStart == nil else { return }
                if press == nil {
                    var started = CanvasPress()
                    started.timer = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(300))
                        guard !Task.isCancelled, var held = press, !held.moved else { return }
                        held.comparing = true
                        press = held
                        model.showOriginal(true)
                    }
                    press = started
                }
                guard var current = press, !current.comparing else { return }
                if !current.moved, hypot(value.translation.width, value.translation.height) > 4 {
                    current.moved = true
                    current.timer?.cancel()
                    press = current
                }
                if current.moved { setFocus(at: value.location, in: size, clicked: false) }
            }
            .onEnded { value in
                guard let current = press else { return }
                current.timer?.cancel()
                press = nil
                if current.comparing {
                    model.showOriginal(false)
                } else if current.moved {
                    focusClicks += 1
                } else {
                    setFocus(at: value.location, in: size, clicked: true)
                }
            }
    }

    /// Trackpad pinch: zooms and crops around the point where the pinch started.
    private func magnifyGesture(size: CGSize) -> some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.01)
            .onChanged { value in
                guard model.canEdit, size.width > 0, size.height > 0 else { return }
                if magnifyStart == nil {
                    magnifyStart = model.view
                    press?.timer?.cancel()
                    press = nil
                }
                guard let start = magnifyStart else { return }
                let side = start.width / max(value.magnification, 0.01)
                let location = value.startLocation
                let anchor = CGPoint(x: start.minX + location.x / size.width * start.width,
                                     y: start.minY + location.y / size.height * start.height)
                model.setView(CGRect(x: anchor.x - location.x / size.width * side,
                                     y: anchor.y - location.y / size.height * side, width: side, height: side), commit: false)
            }
            .onEnded { _ in
                guard magnifyStart != nil else { return }
                magnifyStart = nil
                model.setView(model.view, commit: true)
            }
    }

    // MARK: Notices

    private enum Notice {
        case failure(String), exportFailure(String), littleDepth, framing(String)
    }

    /// At most one short notice on the photo's top edge, most important first.
    private var notice: Notice? {
        if let detail = model.phase.detail { return .failure(detail) }
        if let failure = editor.exportFailure { return .exportFailure(failure) }
        if model.hasLittleDepth && model.preview == .edited && !closedNotices.contains("littleDepth") { return .littleDepth }
        if let note = model.framingNote, !closedNotices.contains(note) { return .framing(note) }
        return nil
    }

    private func noticeRow(_ notice: Notice) -> some View {
        let (icon, color, text): (String, Color, String) = switch notice {
        case let .failure(message), let .exportFailure(message): ("exclamationmark.triangle.fill", .red, message)
        case .littleDepth: ("lightbulb.fill", accent,
                            "Everything here is far away, so there's little to blur. Photos with something close to the camera work best.")
        case let .framing(note): ("plus.magnifyingglass", .white.opacity(0.7), note)
        }
        let close: (() -> Void)? = switch notice {
        case .failure: nil
        case .exportFailure: { editor.exportFailure = nil }
        case .littleDepth: { _ = closedNotices.insert("littleDepth") }
        case let .framing(note): { _ = closedNotices.insert(note) }
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(text)
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let close {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { close() }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
        }
        .font(.callout)
        .padding(.leading, 12)
        .padding(.trailing, close == nil ? 12 : 4)
        .padding(.vertical, 8)
        .frame(maxWidth: 560, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Scroll and Space

/// Scroll-wheel zoom and panning, and Space to compare, which SwiftUI has no modifiers for on the
/// Mac. Listens to the window's events while the photo is on screen.
@MainActor
final class CanvasInput {
    /// The pointer over the photo, in the photo's coordinates, or nil when it's elsewhere.
    var hover: CGPoint?
    var size: CGSize = .zero
    private weak var model: DepthLensModel?
    private var monitor: Any?
    private var commitTask: Task<Void, Never>?

    /// The parts of an event this needs, as plain values, so nothing else crosses to the main actor.
    private struct Event: Sendable {
        enum Kind: Sendable { case scroll, keyDown, keyUp, other }
        var kind: Kind = .other
        var keyCode: UInt16 = 0
        var isRepeat = false
        var command = false
        var option = false
        var control = false
        var deltaX = 0.0
        var deltaY = 0.0
        var precise = false

        init(_ event: NSEvent) {
            let flags = event.modifierFlags
            command = flags.contains(.command)
            option = flags.contains(.option)
            control = flags.contains(.control)
            switch event.type {
            case .scrollWheel:
                kind = .scroll
                deltaX = Double(event.scrollingDeltaX)
                deltaY = Double(event.scrollingDeltaY)
                precise = event.hasPreciseScrollingDeltas
            case .keyDown:
                kind = .keyDown
                keyCode = event.keyCode
                isRepeat = event.isARepeat
            case .keyUp:
                kind = .keyUp
                keyCode = event.keyCode
            default:
                break
            }
        }
    }

    func start(model: DepthLensModel) {
        self.model = model
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            let info = Event(event)
            // Local monitors run on the main thread.
            let handled = MainActor.assumeIsolated { self.handle(info) }
            return handled ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        commitTask?.cancel()
    }

    private func handle(_ event: Event) -> Bool {
        guard let model else { return false }
        switch event.kind {
        case .scroll:
            guard let hover, size.width > 0, size.height > 0, model.canEdit, model.preview != .frame,
                  NSApp.keyWindow?.attachedSheet == nil else { return false }
            if event.command || event.option {
                // Zoom around the pointer.
                let factor = exp(event.deltaY * (event.precise ? 0.006 : 0.08))
                let view = model.view
                let side = view.width / factor
                let anchor = CGPoint(x: view.minX + hover.x / size.width * view.width,
                                     y: view.minY + hover.y / size.height * view.height)
                model.setView(CGRect(x: anchor.x - hover.x / size.width * side, y: anchor.y - hover.y / size.height * side,
                                     width: side, height: side), commit: false)
            } else {
                // Move around a zoomed photo; the picture follows the fingers.
                guard model.isZoomed else { return false }
                let view = model.view
                model.setView(view.offsetBy(dx: -event.deltaX / size.width * view.width,
                                            dy: -event.deltaY / size.height * view.height), commit: false)
            }
            commitSoon(model)
            return true
        case .keyDown, .keyUp:
            guard event.keyCode == 49, !event.command, !event.option, !event.control, model.canEdit,
                  let window = NSApp.keyWindow, window.attachedSheet == nil, window.sheetParent == nil,
                  !(window.firstResponder is NSText) else { return false }
            if event.kind == .keyUp {
                model.showOriginal(false)
            } else if !event.isRepeat {
                model.showOriginal(true)
            }
            return true
        case .other:
            return false
        }
    }

    /// Renders the new view once the scrolling settles.
    private func commitSoon(_ model: DepthLensModel) {
        commitTask?.cancel()
        commitTask = Task { [weak model] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let model else { return }
            model.setView(model.view, commit: true)
        }
    }
}

// MARK: - Welcome

/// Before a photo is open: what Depth Lens does, in three steps, and ways to start.
struct MacWelcome: View {
    @ObservedObject var model: DepthLensModel
    @ObservedObject var editor: MacEditorState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let hero = BundledImage.named("hero.jpg") {
                    Image(decorative: hero, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(alignment: .topLeading) { CanvasChip(text: "Before", systemImage: nil).padding(10) }
                        .overlay(alignment: .topTrailing) { CanvasChip(text: "After", systemImage: nil).padding(10) }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Example: a flower photo before and after, with the background lights turned into soft glowing circles.")
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Depth Lens")
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                    Text("Make any photo look like it was taken with a real pro camera: a blurry background and glowing lights.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 14) {
                    step(1, "Open a photo", "Something close to the camera works best: a person, a pet, a flower, a cup of coffee. RAW files work too.")
                    step(2, "Click what should stay sharp", "Everything nearer or farther gets blurred, the way a real camera lens does it.")
                    step(3, "Choose a lens and a film", "Each look is a real lens, from everyday to dreamy. Then save it to Photos or export it.")
                }

                HStack(spacing: 10) {
                    Button {
                        editor.importerOpen = true
                    } label: {
                        Label("Open a Photo…", systemImage: "folder")
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(ActionButtonStyle(prominent: true))
                    Button {
                        editor.photosPickerOpen = true
                    } label: {
                        Label("Choose from Photos", systemImage: "photo.on.rectangle")
                    }
                    .buttonStyle(ActionButtonStyle(prominent: false))
                    Button {
                        editor.openExample(model)
                    } label: {
                        Label("Try the Example", systemImage: "sparkles")
                    }
                    .buttonStyle(ActionButtonStyle(prominent: false))
                }
                .controlSize(.large)

                Text("Or drop a photo anywhere in this window.")
                    .font(.callout)
                    .foregroundStyle(.tertiary)

                if let detail = model.phase.detail {
                    Label(detail, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.red.opacity(0.95))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: 600)
            .padding(36)
            .frame(maxWidth: .infinity)
        }
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: 26, height: 26)
                .background(Studio.accent, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
