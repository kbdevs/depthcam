import CoreTransferable
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Camera-style colours used across the app.
enum Studio {
    /// Viewfinder yellow, as on a camera's focus box and settings.
    static let accent = Color(red: 1.0, green: 0.8, blue: 0.12)
    static let surface = Color.white.opacity(0.1)
    static let hairline = Color.white.opacity(0.14)
}

/// f-number text: "f/1.2", "f/0.95", "f/16".
enum FNumber {
    static func text(_ value: Double, prefix: Bool = true) -> String {
        let number: String
        if abs(value.rounded() - value) < 0.001 {
            number = String(format: "%.0f", value)
        } else if value < 1 {
            number = String(format: "%.2f", value)
        } else {
            number = String(format: "%.1f", value)
        }
        return prefix ? "f/" + number : number
    }
}

struct DepthLensView: View {
    @StateObject private var model = DepthLensModel()
    @State private var pickerItem: PhotosPickerItem?
    @State private var cameraOpen = false
    @State private var lensPickerOpen = false
    @State private var profileOpen = false
    @State private var helpOpen = false
    @State private var filmPickerOpen = false
    /// Which row of cards sits under the photo: lenses or film presets.
    @State private var strip: Strip = .lens
    @State private var frameDragStart: CGPoint?
    // Triggers for haptics and small animations.
    @State private var focusTaps = 0
    @State private var shutterPresses = 0
    @State private var dialClicks = 0
    @State private var controlClicks = 0
    @State private var strengthClicks = 0
    /// The finger on the photo: a tap sets focus, a drag moves it, a hold shows the original.
    @State private var press: CanvasPress?
    @State private var photosLinkFailed = false
    @Environment(\.openURL) private var openURL
    /// Set after the first tap on a photo, so the tap hint stops showing.
    @AppStorage("hasSetFocus") private var hasSetFocus = false
    private let accent = Studio.accent

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            if model.photo != nil {
                editor
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if model.phase == .loading {
                            ProgressView(model.phase.title)
                                .frame(maxWidth: .infinity, minHeight: 300)
                        } else {
                            welcome
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
                .scrollIndicators(.hidden)
            }
        }
        .preferredColorScheme(.dark)
        .tint(accent)
        .onChange(of: model.phase) { photosLinkFailed = false }
        .sensoryFeedback(trigger: model.phase) { old, new in
            if new == .saved { return .success }
            if new.detail != nil { return .error }
            // A light tap when the depth map is ready, like a camera locking focus.
            return old == .predicting ? .impact(weight: .light) : nil
        }
        .fullScreenCover(isPresented: $cameraOpen) {
            ProCamera { capture in
                cameraOpen = false
                guard let capture else { return }
                pickerItem = nil
                model.loadPhoto(.capture(processed: capture.processed, raw: capture.raw))
            }
        }
        .sheet(isPresented: $filmPickerOpen) {
            FilmCatalogueView(selected: model.film, previews: model.filmPreviews) { preset in
                model.setFilm(preset)
                filmPickerOpen = false
            }
            .tint(accent)
        }
        .sheet(isPresented: $profileOpen) {
            if let lens = model.lens {
                LensProfileView(lens: lens, aperture: model.aperture, focusDistance: model.focusDistance,
                                optics: model.result?.optics)
            }
        }
        .sheet(isPresented: $lensPickerOpen) {
            LensCatalogueView(selected: model.lens) { lens in
                model.setLens(lens)
                lensPickerOpen = false
            }
            .tint(accent)
        }
        .sheet(isPresented: $helpOpen) {
            HelpView()
                .tint(accent)
        }
        .task(id: pickerItem) {
            guard let pickerItem else { return }
            // Take the RAW file when the photo has one (ProRAW, or RAW+JPEG), so presets can
            // start from unprocessed light.
            var data: Data?
            if pickerItem.supportedContentTypes.contains(where: { $0.conforms(to: .rawImage) }) {
                data = try? await pickerItem.loadTransferable(type: RawPhotoFile.self)?.data
            }
            if data == nil {
                data = try? await pickerItem.loadTransferable(type: Data.self)
            }
            guard !Task.isCancelled else { return }
            self.pickerItem = nil
            if let data {
                model.loadPhoto(.file(data))
            } else {
                model.reportImportError()
            }
        }
    }

    // MARK: - Welcome

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Depth Lens")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                Text("Make any photo look like it was taken with a real pro camera: a blurry background and glowing lights.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            BeforeAfterHero()

            VStack(alignment: .leading, spacing: 16) {
                StepRow(number: 1, title: "Pick a photo",
                        detail: "Something close to the camera works best: a person, a pet, a flower, a cup of coffee.")
                StepRow(number: 2, title: "Tap what should stay sharp",
                        detail: "Everything nearer or farther gets blurred, the way a real camera lens does it.")
                StepRow(number: 3, title: "Choose a look",
                        detail: "Each look is a real lens, from everyday to dreamy. Then save it to your photos.")
            }

            VStack(spacing: 10) {
                PhotosPicker(selection: $pickerItem, matching: .images, preferredItemEncoding: .current) {
                    Label("Choose a photo", systemImage: "photo.on.rectangle")
                        .font(.headline)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                HStack(spacing: 10) {
                    if ProCamera.isAvailable {
                        Button {
                            cameraOpen = true
                        } label: {
                            Label("Take a photo", systemImage: "camera")
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                    Button {
                        pickerItem = nil
                        model.loadPhoto()
                    } label: {
                        // On a phone with a camera this shares the row with "Take a photo";
                        // shrink slightly rather than wrap onto two lines.
                        Label("Try an example", systemImage: "sparkles")
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }

            if let detail = model.phase.detail {
                failureText(detail)
            }
        }
    }

    // MARK: - Editor

    /// One screen, like a camera: the photo takes whatever height the controls leave.
    private var editor: some View {
        VStack(spacing: 12) {
            header
            imageCanvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            controls
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let notice {
                noticeRow(notice)
            }
            stripSwitch
            if strip == .film {
                filmStrip
                strengthSlider
            } else {
                lookStrip
            }
            blurDial
            if strip == .lens, let lensControl = model.lens?.control {
                controlSlider(lensControl)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .disabled(!model.canEdit)
        .animation(.easeInOut(duration: 0.25), value: model.lens?.control != nil)
    }

    // MARK: - Lens and film

    private enum Strip { case lens, film }

    /// Two tabs, like a camera's mode dial: the lens that blurs, and the film that colours.
    private var stripSwitch: some View {
        HStack(spacing: 20) {
            stripTab(.lens, title: "LENS", systemImage: "camera.aperture")
            stripTab(.film, title: "FILM", systemImage: "film")
            Spacer()
            if strip == .film, model.isRaw {
                Text("RAW")
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(accent, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .accessibilityLabel("Raw photo: film starts from unprocessed light")
            }
        }
        .sensoryFeedback(.selection, trigger: strip)
    }

    private func stripTab(_ value: Strip, title: String, systemImage: String) -> some View {
        let selected = strip == value
        return Button {
            withAnimation(.snappy(duration: 0.2)) { strip = value }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                Text(title)
                    .kerning(0.8)
            }
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(selected ? AnyShapeStyle(accent) : AnyShapeStyle(.secondary))
            .padding(.vertical, 4)
            .overlay(alignment: .bottom) {
                if selected {
                    Capsule()
                        .fill(accent)
                        .frame(height: 2)
                        .offset(y: 3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(value == .lens ? "Lens looks" : "Film presets")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// Featured presets, with a preset picked from the catalogue shown up front.
    private var stripPresets: [FilmPreset] {
        let featured = FilmPresets.featured
        guard let film = model.film, !featured.contains(where: { $0.id == film.id }) else { return featured }
        return [film] + featured
    }

    private var filmStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    Button {
                        model.setFilm(nil)
                    } label: {
                        FilmCard(name: "iPhone", image: model.filmPreviews["iphone"], selected: model.film == nil,
                                 hint: "The photo as your iPhone processed it")
                    }
                    .buttonStyle(.plain)
                    .id("iphone")
                    ForEach(stripPresets) { preset in
                        Button {
                            model.setFilm(preset)
                        } label: {
                            FilmCard(name: preset.name, image: model.filmPreviews[preset.id],
                                     selected: model.film?.id == preset.id, hint: preset.description)
                        }
                        .buttonStyle(.plain)
                        .id(preset.id)
                    }
                    Button {
                        filmPickerOpen = true
                    } label: {
                        AllFilmCard(count: FilmPresets.all.count)
                    }
                    .buttonStyle(.plain)
                    .id("all")
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, -16)
            .onChange(of: model.film?.id) { _, id in
                withAnimation { proxy.scrollTo(id ?? "iphone", anchor: .center) }
            }
        }
        .disabled(!model.canUseFilm)
        .sensoryFeedback(.selection, trigger: model.film?.id)
    }

    /// Always in place under the film cards, so the photo doesn't jump between presets; dimmed
    /// for iPhone and Natural, which have nothing to blend.
    private var strengthSlider: some View {
        let active = model.film.map { $0.id != FilmPresets.natural.id } ?? false
        return HStack(spacing: 10) {
            Text("Strength")
                .font(.caption.weight(.semibold))
            Slider(value: Binding(get: { model.filmStrength }, set: { value in
                if Int((value * 10).rounded()) != Int((model.filmStrength * 10).rounded()) { strengthClicks += 1 }
                model.setFilmStrength(value, commit: false)
            }), in: 0...1) { editing in
                if !editing { model.setFilmStrength(model.filmStrength, commit: true) }
            }
            .accessibilityLabel("Film strength")
            Text("\(Int((model.filmStrength * 100).rounded()))%")
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .foregroundStyle(accent)
                .frame(width: 40, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .frame(height: 28)
        .disabled(!active)
        .opacity(active ? 1 : 0.35)
        .sensoryFeedback(.selection, trigger: strengthClicks)
    }

    private var header: some View {
        HStack(spacing: 10) {
            PhotosPicker(selection: $pickerItem, matching: .images, preferredItemEncoding: .current) {
                RoundIcon(systemImage: "photo.on.rectangle")
            }
            .accessibilityLabel("Choose another photo")

            if ProCamera.isAvailable {
                Button {
                    cameraOpen = true
                } label: {
                    RoundIcon(systemImage: "camera")
                }
                .accessibilityLabel("Take a photo")
            }

            Spacer(minLength: 8)

            moreMenu

            if let result = model.result {
                ShareLink(
                    item: ExportedPhoto { [model] in try await model.exportJPEG() },
                    preview: SharePreview("Depth Lens", image: Image(decorative: result.image, scale: 1))
                ) {
                    RoundIcon(systemImage: "square.and.arrow.up")
                }
                .accessibilityLabel("Share photo")
                .disabled(!model.canExport)
                .opacity(model.canExport ? 1 : 0.4)
            }

            saveButton
        }
        .buttonStyle(.plain)
        .frame(height: 44)
    }

    private var canSave: Bool { model.canExport || model.phase == .saving }

    /// Fixed width, so the header never reflows between Save, the spinner and Saved.
    private var saveButton: some View {
        Button {
            if model.phase == .saved {
                openPhotos()
            } else {
                shutterPresses += 1
                model.saveToPhotos()
            }
        } label: {
            ZStack {
                if model.phase == .saving {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.black)
                } else if model.phase == .saved {
                    Label("Saved", systemImage: "checkmark")
                } else {
                    Text("Save")
                }
            }
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.black)
            .lineLimit(1)
            .frame(width: 92, height: 40)
            .background(accent, in: Capsule())
            .opacity(canSave ? 1 : 0.45)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!canSave)
        // A firm click like a shutter release.
        .sensoryFeedback(.impact(weight: .heavy), trigger: shutterPresses)
        .accessibilityLabel(model.phase == .saving ? "Saving photo" : (model.phase == .saved ? "Saved. Open in Photos" : "Save to Photos"))
    }

    /// Photos has no public link to a single photo; this opens its library, where the newest photo
    /// is the one just saved.
    private func openPhotos() {
        guard let url = URL(string: "photos-redirect://") else { return }
        openURL(url) { opened in
            if !opened { photosLinkFailed = true }
        }
    }

    private var moreMenu: some View {
        Menu {
            Toggle(isOn: Binding(get: { model.matchFieldOfView }, set: { model.setMatchFieldOfView($0) })) {
                Label("Zoom like the real lens", systemImage: "plus.magnifyingglass")
            }
            .disabled(!model.canEdit)
            if model.canReframe {
                Button {
                    model.togglePreview(.frame)
                } label: {
                    Label("Move the zoomed view", systemImage: "crop")
                }
            }
            Button {
                model.togglePreview(.depth)
            } label: {
                Label(model.preview == .depth ? "Hide depth map" : "Show depth map", systemImage: "square.3.layers.3d")
            }
            .disabled(!model.canEdit)
            if let lens = model.lens {
                Button {
                    profileOpen = true
                } label: {
                    Label("About this lens: \(lens.displayName)", systemImage: "info.circle")
                }
            }
            Divider()
            Button {
                helpOpen = true
            } label: {
                Label("How it works", systemImage: "questionmark.circle")
            }
        } label: {
            RoundIcon(systemImage: "ellipsis")
        }
        .menuStyle(.button)
        .accessibilityLabel("More options")
    }

    private var showsTapHint: Bool {
        !hasSetFocus && model.canEdit && model.preview == .edited && model.phase != .predicting
    }

    private var imageCanvas: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return ZStack {
            if let displayed = model.displayImage {
                Image(decorative: displayed, scale: 1)
                    .resizable()
                    .scaledToFill()
            }
        }
        .aspectRatio(model.displayAspect, contentMode: .fit)
        .clipShape(shape)
        .overlay {
            GeometryReader { proxy in
                if model.preview == .frame {
                    framingOverlay(size: proxy.size)
                } else {
                    ZStack {
                        Color.clear
                        if model.canEdit && model.preview == .edited {
                            let point = model.focusDisplayPoint
                            FocusReticle(color: accent)
                                .keyframeAnimator(initialValue: 1.0, trigger: focusTaps) { content, scale in
                                    content.scaleEffect(scale)
                                } keyframes: { _ in
                                    CubicKeyframe(1.45, duration: 0.01)
                                    SpringKeyframe(1.0, duration: 0.45, spring: .bouncy)
                                }
                                .frame(width: 64, height: 64)
                                .position(x: point.x * proxy.size.width, y: point.y * proxy.size.height)
                                .allowsHitTesting(false)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(canvasGesture(size: proxy.size))
                }
            }
        }
        .overlay {
            if model.phase == .predicting {
                DepthScan(color: accent)
                    .clipShape(shape)
            }
        }
        .overlay {
            ShutterFlash(trigger: shutterPresses)
                .clipShape(shape)
        }
        .background(Studio.surface, in: shape)
        .overlay(alignment: .top) {
            if showsTapHint {
                CanvasChip(text: "Tap what you want sharp", systemImage: "hand.tap")
                    .padding(12)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if model.preview == .edited || model.preview == .original, model.result != nil {
                CompareButton(showingOriginal: model.preview == .original) { model.showOriginal($0) }
                    .padding(10)
            }
        }
        .overlay(alignment: .bottom) {
            if let badge = previewBadge {
                CanvasChip(text: badge, systemImage: nil)
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if model.isWorking {
                WorkingChip(text: model.phase == .predicting ? "Finding what's near and far" : nil)
                    .padding(10)
                    .accessibilityLabel(model.phase.title)
            }
        }
        .animation(.easeOut(duration: 0.2), value: showsTapHint)
        // Focus confirmation, like a camera locking on.
        .sensoryFeedback(.impact(weight: .light, intensity: 0.9), trigger: focusTaps)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: model.preview == .original)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Photo")
        .accessibilityHint("Tap the part of the photo you want sharp. Touch and hold to see the original.")
    }

    private var previewBadge: String? {
        switch model.preview {
        case .depth: "Depth map: brighter is closer"
        case .frame: "Drag to choose what the lens sees"
        case .edited, .original: nil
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

    private func setFocus(at point: CGPoint, in size: CGSize, tapped: Bool) {
        guard model.canEdit else { return }
        hasSetFocus = true
        if tapped { focusTaps += 1 }
        model.setFocus(displayPoint: CGPoint(x: point.x / max(size.width, 1), y: point.y / max(size.height, 1)))
    }

    private struct CanvasPress {
        var moved = false
        var comparing = false
        var timer: Task<Void, Never>?
    }

    /// One gesture for the whole photo: a tap focuses there, a drag moves the focus, and holding
    /// still for a moment shows the original until the finger lifts.
    private func canvasGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                guard model.canEdit else { return }
                if press == nil {
                    var started = CanvasPress()
                    started.timer = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(280))
                        guard !Task.isCancelled, var held = press, !held.moved else { return }
                        held.comparing = true
                        press = held
                        model.showOriginal(true)
                    }
                    press = started
                }
                guard var current = press, !current.comparing else { return }
                if !current.moved, hypot(value.translation.width, value.translation.height) > 8 {
                    current.moved = true
                    current.timer?.cancel()
                    press = current
                }
                if current.moved { setFocus(at: value.location, in: size, tapped: false) }
            }
            .onEnded { value in
                guard let current = press else { return }
                current.timer?.cancel()
                press = nil
                if current.comparing {
                    model.showOriginal(false)
                } else if current.moved {
                    focusTaps += 1
                } else {
                    setFocus(at: value.location, in: size, tapped: true)
                }
            }
    }

    // MARK: - Notices

    private enum Notice {
        case failure(String), photosClosed, littleDepth, framing(String)
    }

    /// At most one short notice above the looks, most important first.
    private var notice: Notice? {
        if let detail = model.phase.detail { return .failure(detail) }
        if photosLinkFailed && model.phase == .saved { return .photosClosed }
        if model.hasLittleDepth && model.preview == .edited { return .littleDepth }
        if let note = model.framingNote { return .framing(note) }
        return nil
    }

    private func noticeRow(_ notice: Notice) -> some View {
        let (icon, color, text): (String, Color, String) = switch notice {
        case let .failure(message): ("exclamationmark.triangle.fill", .red, message)
        case .photosClosed: ("checkmark.circle.fill", accent, "Your photo is saved. Open the Photos app to see it.")
        case .littleDepth: ("lightbulb.fill", accent,
                            "Everything here is far away, so there's little to blur. Photos with something close to the camera work best.")
        case let .framing(note): ("plus.magnifyingglass", .secondary, note)
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(text)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Looks and blur

    private var lookStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(LensLooks.all) { look in
                        Button {
                            model.setLook(look)
                        } label: {
                            LookCard(look: look, selected: model.look?.id == look.id)
                        }
                        .buttonStyle(.plain)
                        .id(look.id)
                    }
                    Button {
                        lensPickerOpen = true
                    } label: {
                        AllLensesCard(count: LensCatalog.all.count, selected: model.look == nil)
                    }
                    .buttonStyle(.plain)
                    .id("all")
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, -16)
            .onChange(of: model.look?.id) { _, id in
                withAnimation { proxy.scrollTo(id ?? "all", anchor: .center) }
            }
        }
        .sensoryFeedback(.selection, trigger: model.look?.id)
    }

    private var blurDial: some View {
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Background blur")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(FNumber.text(model.aperture))
                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                    .foregroundStyle(accent)
                    .contentTransition(.numericText())
                    .animation(.snappy, value: model.aperture)
                    .accessibilityHidden(true)
            }
            if let lens = model.lens {
                ApertureDial(stops: lens.blurStops, selected: model.aperture, accent: accent) { stop in
                    dialClicks += 1
                    model.setBlur(lens.blur(forAperture: stop))
                }
                .frame(height: 44)
            }
            HStack {
                Text("Less")
                Spacer()
                Text("More")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
        // A click at every stop, like an aperture ring.
        .sensoryFeedback(.selection, trigger: dialClicks)
    }

    private func controlSlider(_ lensControl: LensSpec.Control) -> some View {
        let labels = friendlyLabels(lensControl)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(labels.title)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(String(format: lensControl.isTwoWay ? "%+.1f" : "%.1f", model.control))
                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
            }
            Slider(value: Binding(get: { model.control }, set: { value in
                if Int((value * 10).rounded()) != Int((model.control * 10).rounded()) { controlClicks += 1 }
                model.setControl(value, commit: false)
            }), in: (lensControl.isTwoWay ? -1 : 0)...1) {
                Text(labels.title)
            } minimumValueLabel: {
                Text(labels.low).font(.caption2).foregroundStyle(.secondary)
            } maximumValueLabel: {
                Text(labels.high).font(.caption2).foregroundStyle(.secondary)
            } onEditingChanged: { editing in
                if !editing { model.setControl(model.control, commit: true) }
            }
        }
        .sensoryFeedback(.selection, trigger: controlClicks)
        .transition(.opacity)
    }

    /// Plain names for the lenses' mechanical controls.
    private func friendlyLabels(_ lensControl: LensSpec.Control) -> (title: String, low: String, high: String) {
        switch lensControl.name {
        case "Soft focus": ("Glow", "None", "Lots")
        case "Defocus control": ("Blur style", "Front", "Back")
        default: (lensControl.name, lensControl.lowLabel, lensControl.highLabel)
        }
    }

    private func failureText(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.footnote)
            .foregroundStyle(.red.opacity(0.95))
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Camera pieces

/// A camera-style aperture dial: the lens's third stops on a ruler that slides under a fixed
/// pointer, least blur on the left and wide open on the right.
private struct ApertureDial: View {
    let stops: [Double]
    let selected: Double
    let accent: Color
    let choose: (Double) -> Void
    @State private var dragOrigin: CGFloat?
    @State private var position: CGFloat?
    private let spacing: CGFloat = 14

    private var selectedIndex: Int {
        stops.indices.min { abs(log(stops[$0] / selected)) < abs(log(stops[$1] / selected)) } ?? 0
    }

    var body: some View {
        let index = position ?? CGFloat(selectedIndex)
        let stops = stops
        let openIndex = stops.count - 1
        Canvas { context, size in
            let mid = size.width / 2
            let baseline = size.height - 3
            for (i, stop) in stops.enumerated() {
                let x = mid + (CGFloat(i) - index) * spacing
                guard x > -24, x < size.width + 24 else { continue }
                // Label wide open and the full stops, leaving room beside wide open.
                let labelled = i == openIndex || (ApertureDial.isFullStop(stop) && openIndex - i >= 2)
                var tick = Path()
                tick.move(to: CGPoint(x: x, y: baseline))
                tick.addLine(to: CGPoint(x: x, y: baseline - (labelled ? 14 : 8)))
                context.stroke(tick, with: .color(.white.opacity(labelled ? 0.85 : 0.35)), lineWidth: labelled ? 1.5 : 1)
                if labelled {
                    context.draw(Text(FNumber.text(stop, prefix: false))
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.75)),
                                 at: CGPoint(x: x, y: 8))
                }
            }
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.15),
                                     .init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
        .overlay(alignment: .bottom) {
            Capsule()
                .fill(accent)
                .frame(width: 2.5, height: 24)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                let origin = dragOrigin ?? CGFloat(selectedIndex)
                if dragOrigin == nil { dragOrigin = origin }
                let raw = min(max(origin - value.translation.width / spacing, 0), CGFloat(openIndex))
                position = raw
                let stop = stops[Int(raw.rounded())]
                if stop != selected { choose(stop) }
            }
            .onEnded { _ in
                dragOrigin = nil
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { position = nil }
            })
        .accessibilityElement()
        .accessibilityLabel("Background blur")
        .accessibilityValue("\(FNumber.text(selected)), \(selectedIndex + 1) of \(stops.count)")
        .accessibilityHint("Swipe up for more blur, down for less.")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if selectedIndex + 1 < stops.count { choose(stops[selectedIndex + 1]) }
            case .decrement: if selectedIndex > 0 { choose(stops[selectedIndex - 1]) }
            @unknown default: break
            }
        }
    }

    static func isFullStop(_ stop: Double) -> Bool {
        [1.0, 1.4, 2, 2.8, 4, 5.6, 8, 11, 16, 22].contains { abs($0 - stop) < 0.001 }
    }
}

/// The focus box, as drawn by a camera's autofocus.
struct FocusReticle: View {
    let color: Color

    var body: some View {
        ZStack {
            Rectangle()
                .strokeBorder(color, lineWidth: 1.5)
            ForEach(0..<4, id: \.self) { side in
                Rectangle()
                    .fill(color)
                    .frame(width: 1.5, height: 6)
                    .offset(y: -24.5)
                    .rotationEffect(.degrees(Double(side) * 90))
            }
        }
        .frame(width: 58, height: 58)
        .shadow(color: .black.opacity(0.45), radius: 2)
        .accessibilityHidden(true)
    }
}

/// A scan line that sweeps the photo while the depth map is worked out.
private struct DepthScan: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            color.opacity(0.08)
        } else {
            TimelineView(.animation) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let phase = CGFloat(t.truncatingRemainder(dividingBy: 1.8) / 1.8)
                GeometryReader { proxy in
                    let band = max(60, proxy.size.height * 0.22)
                    LinearGradient(colors: [color.opacity(0), color.opacity(0.26), color.opacity(0)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: band)
                        .overlay {
                            Rectangle()
                                .fill(color.opacity(0.75))
                                .frame(height: 1)
                        }
                        .offset(y: phase * (proxy.size.height + band) - band)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// A brief dark blink over the photo when saving, like a shutter closing.
struct ShutterFlash: View {
    let trigger: Int

    var body: some View {
        Color.black
            .keyframeAnimator(initialValue: 0.0, trigger: trigger) { content, opacity in
                content.opacity(opacity)
            } keyframes: { _ in
                CubicKeyframe(0.8, duration: 0.06)
                CubicKeyframe(0.0, duration: 0.24)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct RoundIcon: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 40, height: 40)
            .background(Studio.surface, in: Circle())
            .overlay { Circle().strokeBorder(Studio.hairline, lineWidth: 0.5) }
            .contentShape(Circle())
    }
}

// MARK: - Pieces

private struct BeforeAfterHero: View {
    var body: some View {
        if let image = UIImage(named: "hero.jpg") {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(alignment: .topLeading) { CanvasChip(text: "Before", systemImage: nil).padding(10) }
                .overlay(alignment: .topTrailing) { CanvasChip(text: "After", systemImage: nil).padding(10) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Example: a flower photo before and after, with the background lights turned into soft glowing circles.")
        }
    }
}

private struct StepRow: View {
    let number: Int
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.black)
                .frame(width: 28, height: 28)
                .background(.tint, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A look in the strip, named like a camera's shooting modes.
private struct LookCard: View {
    let look: LensLook
    let selected: Bool

    var body: some View {
        VStack(spacing: 6) {
            thumbnail
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(Studio.hairline),
                                      lineWidth: selected ? 2.5 : 1)
                }
            Text(look.name.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .kerning(0.4)
                .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(width: 70)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(look.name)
        .accessibilityHint(look.summary)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let image = UIImage(named: look.thumbnailName) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            Rectangle()
                .fill(Studio.surface)
                .overlay { Image(systemName: "camera.aperture").foregroundStyle(.secondary) }
        }
    }
}

private struct AllLensesCard: View {
    let count: Int
    let selected: Bool

    var body: some View {
        VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Studio.surface)
                .frame(width: 64, height: 64)
                .overlay {
                    VStack(spacing: 3) {
                        Image(systemName: "camera.aperture")
                            .font(.title3)
                        Text("\(count)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                    .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(Studio.hairline),
                                      lineWidth: selected ? 2.5 : 1)
                }
            Text("ALL LENSES")
                .font(.system(size: 10, weight: .semibold))
                .kerning(0.4)
                .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(width: 70)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("All \(count) lenses")
        .accessibilityAddTraits(.isButton)
    }
}

private struct CanvasChip: View {
    let text: String
    let systemImage: String?

    var body: some View {
        HStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
            }
            Text(text)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.black.opacity(0.62), in: Capsule())
    }
}

private struct WorkingChip: View {
    let text: String?

    var body: some View {
        HStack(spacing: 7) {
            ProgressView()
                .controlSize(.small)
                .tint(.white)
            if let text {
                Text(text)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, text == nil ? 7 : 10)
        .padding(.vertical, 7)
        .background(.black.opacity(0.55), in: Capsule())
    }
}

/// Shows the original photo while pressed.
private struct CompareButton: View {
    let showingOriginal: Bool
    let setShowing: (Bool) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "square.split.2x1")
            Text(showingOriginal ? "Original" : "Hold to compare")
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(showingOriginal ? .black : .white)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(showingOriginal ? AnyShapeStyle(.tint) : AnyShapeStyle(.black.opacity(0.62)), in: Capsule())
        .contentShape(Capsule())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in if !showingOriginal { setShowing(true) } }
            .onEnded { _ in setShowing(false) })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(showingOriginal ? "Showing original" : "Compare with original")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { setShowing(!showingOriginal) }
    }
}

private struct HelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HelpRow(systemImage: "photo", title: "Pick a photo",
                            text: "Photos with something close to the camera work best, like a person, a pet or a flower, with the background farther away.")
                    HelpRow(systemImage: "viewfinder", title: "Tap what should stay sharp",
                            text: "Depth Lens works out how far away everything is. What you tap stays sharp, and things get blurrier the farther they are from it.")
                    HelpRow(systemImage: "camera.filters", title: "Choose a look",
                            text: "Portrait is great for people. Night lights suits photos with lights in the background. Dreamy and Soft glow give a softer feel.")
                    HelpRow(systemImage: "dial.medium", title: "Set the blur",
                            text: "Drag the dial toward More for a blurrier background, or toward Less to keep more of it sharp.")
                    HelpRow(systemImage: "film", title: "Add a film",
                            text: "Under Film, each preset takes your photo back to the light before the iPhone's processing, then adds a film's colour, grain and glow. Strength sets how much. Photos taken in Depth Lens's own camera are saved as raw, so they start from completely unprocessed light.")
                    HelpRow(systemImage: "square.split.2x1", title: "Compare",
                            text: "Touch and hold anywhere on the photo to see your original.")
                    HelpRow(systemImage: "square.and.arrow.down", title: "Save",
                            text: "Save adds a full-quality copy to your photo library. Your original photo stays as it was.")
                }
                Section("Why it looks real") {
                    Text("Every look is a real camera lens, recreated from its original design, piece of glass by piece of glass. That's why each one blurs, glows and darkens the corners in its own way.")
                        .font(.subheadline)
                        .padding(.vertical, 4)
                }
                Section("For photographers") {
                    Text("The blur dial is the lens's own aperture, in third stops from f/16 to wide open. Each look is a lens ray-traced from its patent prescription; About this lens in the ⋯ menu shows its design, bokeh across the frame and vignetting. Depth comes from Apple's Depth Pro 2 at 1536 × 1152, and blur edges are matched to your photo pixel by pixel.")
                        .font(.subheadline)
                        .padding(.vertical, 4)
                }
            }
            .navigationTitle("How it works")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct HelpRow: View {
    let systemImage: String
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct LensCatalogueView: View {
    let selected: LensSpec?
    let choose: (LensSpec) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var filtered: [LensSpec] {
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return LensCatalog.all }
        return LensCatalog.all.filter { lens in
            let text = "\(lens.maker) \(lens.name) \(lens.look ?? "") \(lens.categoryInfo.title) \(Int(lens.focalLength))mm".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty {
                    Section {
                        Text("Every look in Depth Lens is one of these real lenses, recreated from its original design. Each picture shows the same flower and lights through that lens. Pick any of them.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(LensCategory.allCases) { category in
                    let lenses = filtered.filter { $0.categoryInfo == category }
                    if !lenses.isEmpty {
                        Section(category.title) {
                            ForEach(lenses) { lens in
                                row(lens)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search \(LensCatalog.all.count) lenses")
            .navigationTitle("All lenses")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func row(_ lens: LensSpec) -> some View {
        let isSelected = lens.id == selected?.id
        return Button {
            choose(lens)
        } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(lens.displayName)
                        .foregroundStyle(.primary)
                    if let look = lens.look, !look.isEmpty {
                        Text(look)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Text(lens.specLine)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 8)
                LensThumbnail(lensID: lens.id, selected: isSelected)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(lens.displayName)
        .accessibilityHint(lens.look ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The flower-and-lights sample rendered through one lens.
private struct LensThumbnail: View {
    let lensID: String
    let selected: Bool

    var body: some View {
        Group {
            if let image = UIImage(named: "lens-\(lensID).jpg") {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(Studio.surface)
                    .overlay { Image(systemName: "camera.aperture").foregroundStyle(.secondary) }
            }
        }
        .frame(width: 64, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(Studio.hairline),
                              lineWidth: selected ? 2.5 : 0.5)
        }
        .overlay(alignment: .topTrailing) {
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.black, .tint)
                    .offset(x: 6, y: -6)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A film preset in the strip: the current photo through that film.
private struct FilmCard: View {
    let name: String
    let image: CGImage?
    let selected: Bool
    let hint: String

    var body: some View {
        VStack(spacing: 6) {
            Group {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle()
                        .fill(Studio.surface)
                        .overlay { Image(systemName: "film").foregroundStyle(.secondary) }
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(Studio.hairline),
                                  lineWidth: selected ? 2.5 : 1)
            }
            Text(name.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .kerning(0.4)
                .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(width: 70)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityHint(hint)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct AllFilmCard: View {
    let count: Int

    var body: some View {
        VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Studio.surface)
                .frame(width: 64, height: 64)
                .overlay {
                    VStack(spacing: 3) {
                        Image(systemName: "film.stack")
                            .font(.title3)
                        Text("\(count)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Studio.hairline, lineWidth: 1)
                }
            Text("ALL FILM")
                .font(.system(size: 10, weight: .semibold))
                .kerning(0.4)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: 70)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("All \(count) films")
        .accessibilityAddTraits(.isButton)
    }
}

/// Every film preset, grouped like a film fridge, with the current photo through each.
struct FilmCatalogueView: View {
    let selected: FilmPreset?
    let previews: [String: CGImage]
    let choose: (FilmPreset?) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var filtered: [FilmPreset] {
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return FilmPresets.all }
        return FilmPresets.all.filter { preset in
            let text = "\(preset.name) \(preset.description) \(preset.category.title) \(Self.effectsLine(preset.effects))".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty {
                    Section {
                        Text("Each film starts from your photo without the iPhone's processing, then adds that film's colour, grain and glow. The pictures show your photo through each one.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button {
                            choose(nil)
                        } label: {
                            row(name: "iPhone", description: "The photo as your iPhone processed it.", effects: "",
                                image: previews["iphone"], isSelected: selected == nil)
                        }
                        .buttonStyle(.plain)
                    }
                }
                ForEach(FilmCategory.allCases) { category in
                    let presets = filtered.filter { $0.category == category }
                    if !presets.isEmpty {
                        Section(category.title) {
                            ForEach(presets) { preset in
                                Button {
                                    choose(preset)
                                } label: {
                                    row(name: preset.name, description: preset.description,
                                        effects: Self.effectsLine(preset.effects), image: previews[preset.id],
                                        isSelected: preset.id == selected?.id)
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint(preset.description)
                            }
                        }
                    }
                }
                Section {
                    NavigationLink("Credits and licences") { FilmCreditsView() }
                } footer: {
                    Text("Film names describe the stock each preset imitates. Depth Lens isn't made by or affiliated with Kodak, Fujifilm, Ilford, Polaroid, Agfa, Rollei or any other film maker.")
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Search \(FilmPresets.all.count) films")
            .navigationTitle("All film")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func row(name: String, description: String, effects: String, image: CGImage?, isSelected: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .foregroundStyle(.primary)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if !effects.isEmpty {
                    Text(effects)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 8)
            Group {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle().fill(Studio.surface)
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(Studio.hairline),
                                  lineWidth: isSelected ? 2.5 : 0.5)
            }
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.black, .tint)
                        .offset(x: 6, y: -6)
                }
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// The preset's effects in plain words: "Grain · Red glow · Dark corners".
    static func effectsLine(_ effects: FilmEffects) -> String {
        var parts: [String] = []
        if effects.grain >= 0.6 { parts.append("Heavy grain") } else if effects.grain >= 0.35 { parts.append("Grain") } else if effects.grain > 0 { parts.append("Fine grain") }
        if effects.halation >= 0.3 { parts.append("Red glow") }
        if effects.bloom >= 0.2 { parts.append("Soft glow") }
        if effects.vignette >= 0.15 { parts.append("Dark corners") }
        return parts.joined(separator: " · ")
    }
}

/// Who made the film colours, and the licences they come with.
private struct FilmCreditsView: View {
    private var credits: [String] {
        var seen = Set<String>()
        return FilmPresets.all.compactMap(\.credit).filter { seen.insert($0).inserted }
    }

    private var licences: [URL] {
        guard let folder = FilmPresets.folder?.appendingPathComponent("LICENSES"),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return files.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    var body: some View {
        List {
            Section {
                ForEach(credits, id: \.self) { credit in
                    Text(credit)
                        .font(.subheadline)
                }
            } header: {
                Text("Film colours")
            } footer: {
                Text("The colour tables were resampled to 33 × 33 × 33 for Depth Lens, and their names, descriptions, grain and glow are Depth Lens's own. The colour tables keep their licences; your photos and the app's code are not covered by them.")
            }
            Section("Licences") {
                ForEach(licences, id: \.self) { url in
                    NavigationLink(url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")) {
                        ScrollView {
                            Text((try? String(contentsOf: url, encoding: .utf8)) ?? "")
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .padding()
                        }
                        .navigationTitle(url.deletingPathExtension().lastPathComponent)
                        .navigationBarTitleDisplayMode(.inline)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Credits")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The RAW file of a library photo (ProRAW, or the RAW of a RAW+JPEG pair).
private struct RawPhotoFile: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .rawImage) { RawPhotoFile(data: $0) }
    }
}

private struct ExportedPhoto: Transferable {
    let make: @Sendable () async throws -> Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .jpeg) { item in try await item.make() }
            .suggestedFileName("Depth Lens")
    }
}
