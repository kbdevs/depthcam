import CoreTransferable
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Studio, FNumber and the camera pieces shared with the Mac app are in StudioPieces.swift.

struct DepthLensView: View {
    @StateObject private var model = DepthLensModel()
    @State private var pickerItem: PhotosPickerItem?
    @State private var cameraOpen = false
    @State private var lensPickerOpen = false
    @State private var profileOpen = false
    @State private var helpOpen = false
    @State private var filmPickerOpen = false
    /// The editor layout, picked under Layout in the ⋯ menu.
    @AppStorage("editorStyle") private var style: EditorStyle = .ring
    // What each layout has open: the ring's scale and the Rangefinder's value.
    @State private var ringScale: RingScale = .aperture
    @State private var plateValue: PlateValue = .lens
    /// Tips closed on this photo.
    @State private var closedNotices: Set<String> = []
    @State private var frameDragStart: CGPoint?
    // Triggers for haptics and small animations.
    @State private var focusTaps = 0
    @State private var shutterPresses = 0
    @Namespace private var ringSwitch
    /// The finger on the photo: a tap sets focus, a drag moves it, a hold shows the original.
    @State private var press: CanvasPress?
    @State private var pinchStart: PinchStart?
    @State private var photosLinkFailed = false
    /// iPhone Duo's open layout is the Mac app's: its settings column, sheets, pickers and My films.
    @StateObject private var macEditor = MacEditorState()
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    /// Set after the first tap on a photo, so the tap hint stops showing.
    @AppStorage("hasSetFocus") private var hasSetFocus = false
    private let accent = Studio.accent

    var body: some View {
        GeometryReader { window in
            ZStack {
                Color.black
                    .ignoresSafeArea()

                if usesMacLayout(in: window.size) {
                    macLayout
                } else if model.photo != nil {
                    editor
                } else {
                    welcomePage
                }
            }
        }
        // Naming a film brings up the keyboard; the photo and its controls stay where they are.
        .ignoresSafeArea(.keyboard)
        .preferredColorScheme(.dark)
        .tint(accent)
        .onChange(of: model.phase) { photosLinkFailed = false }
        .onChange(of: model.photo?.id) {
            closedNotices = []
            macEditor.exportFailure = nil
        }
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
            FilmCatalogueView(selected: model.film, previews: model.filmPreviews, favorites: model.favorites,
                              toggleFavorite: { model.toggleFavorite($0) }) { preset in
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
            LensCatalogueView(selected: model.lens, favorites: model.favorites, favoriteKey: favoriteKey(for:),
                              toggleFavorite: { model.toggleFavorite($0) }) { lens in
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
                data = try? await pickerItem.loadTransferable(type: LibraryRawFile.self)?.data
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
        // A photo shared to Depth Lens from another app's share sheet.
        .onOpenURL { url in
            if SharedPhotoInbox.isOpenURL(url) { openSharedPhoto() }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            // In case the share extension couldn't open the app itself.
            if phase == .active { openSharedPhoto(maxAge: 15 * 60) }
        }
    }

    /// Opens the newest photo shared from another app, if there is one, in place of whatever
    /// is open now.
    private func openSharedPhoto(maxAge: TimeInterval? = nil) {
        Task {
            let data = await Task.detached(priority: .userInitiated) {
                SharedPhotoInbox.takeNewest(maxAge: maxAge)
            }.value
            guard let data else { return }
            cameraOpen = false
            lensPickerOpen = false
            filmPickerOpen = false
            profileOpen = false
            helpOpen = false
            macEditor.closeSheets()
            pickerItem = nil
            model.loadPhoto(.file(data))
        }
    }

    // MARK: - Welcome

    /// Before a photo is open: what Depth Lens does, and ways to start.
    private var welcomePage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if model.phase == .loading {
                    ProgressView(model.phase.title)
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else {
                    welcome
                }
            }
            // A phone is narrower than this; on a wider screen the page stays a readable width.
            .frame(maxWidth: 560)
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
    }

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

    /// The photo as large as the layout allows, right under the top bar, and the layout's
    /// controls below it. All four layouts share the photo, its gestures, saving and catalogues.
    private var editor: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 16)
                .frame(height: 52)
            // Centred in its space, so a wide photo doesn't leave one big gap above the controls.
            imageCanvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Group {
                switch style {
                case .ring: ringControls
                case .rangefinder: rangefinderControls
                }
            }
            .disabled(!model.canEdit)
        }
        .sensoryFeedback(.selection, trigger: style)
    }

    // MARK: - iPhone Duo, open: the Mac's layout

    /// iPhone Duo's inner screen, open flat, is wider than it is tall and about as roomy as a small
    /// iPad, so there Depth Lens uses the Mac app's layout. Closed, in Split View or turned upright,
    /// it's the iPhone layout again, with the same photo and settings.
    private func usesMacLayout(in size: CGSize) -> Bool {
        horizontalSizeClass == .regular && size.width > size.height
    }

    /// The Mac app's window: the settings in a column on the left (`MacSettingsColumn`: pictures and
    /// sliders, Grain and glow, My films, Export and Save to Photos), and the photo on the right under
    /// a toolbar like the Mac's. The photo keeps the iPhone's touch gestures.
    private var macLayout: some View {
        GeometryReader { proxy in
            let split = macSplit(proxy)
            HStack(spacing: 0) {
                MacSettingsColumn(model: model, editor: macEditor)
                    .frame(width: split.column)
                    .background {
                        // The Mac's sidebar grey.
                        Color(white: 0.115)
                            .ignoresSafeArea()
                    }
                if split.fold > 0 {
                    // Nothing on the crease.
                    Color.clear
                        .frame(width: split.fold)
                } else {
                    Rectangle()
                        .fill(Studio.hairline)
                        .frame(width: 0.5)
                        .ignoresSafeArea()
                }
                VStack(spacing: 0) {
                    macToolbar
                        .padding(.horizontal, 14)
                        .frame(height: 56)
                    Group {
                        if model.photo != nil {
                            imageCanvas
                                .padding([.horizontal, .bottom], 16)
                        } else {
                            welcomePage
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .fileImporter(isPresented: $macEditor.importerOpen, allowedContentTypes: [.image]) { result in
            guard case let .success(url) = result else { return }
            pickerItem = nil
            macEditor.openFile(url, model: model)
        }
        .fileExporter(isPresented: $macEditor.exporterOpen, item: SharedPhoto { [model] in try await model.exportJPEG() },
                      contentTypes: [.jpeg], defaultFilename: "Depth Lens") { result in
            if case let .failure(error) = result {
                macEditor.exportFailure = "Couldn't export the photo. \(error.localizedDescription)"
            }
        }
        .photosPicker(isPresented: $macEditor.photosPickerOpen, selection: $pickerItem, matching: .images,
                      preferredItemEncoding: .current)
        .sheet(isPresented: $macEditor.lensCatalogueOpen) {
            MacLensCatalogue(model: model)
                .tint(accent)
        }
        .sheet(isPresented: $macEditor.filmCatalogueOpen) {
            MacFilmCatalogue(model: model, editor: macEditor)
                .tint(accent)
        }
        .sheet(isPresented: $macEditor.profileOpen) {
            if let lens = model.lens {
                LensProfileView(lens: lens, aperture: model.aperture, focusDistance: model.focusDistance,
                                optics: model.result?.optics)
            }
        }
        .sheet(isPresented: $macEditor.helpOpen) {
            HelpView(macLayout: true)
                .tint(accent)
        }
        // A firm click like a shutter release, for Save to Photos at the foot of the column.
        .sensoryFeedback(.impact(weight: .heavy), trigger: macEditor.shutterPresses)
    }

    /// The settings column's width, and the fold's. Partly folded like a book, iPhone Duo reserves
    /// the crease: the column then runs up to it and the photo starts after it, a page each.
    private func macSplit(_ proxy: GeometryProxy) -> (column: CGFloat, fold: CGFloat) {
        if #available(iOS 27.1, *),
           let fold = proxy.reservedRegions(kind: .division)
               .first(where: { $0.isActive && $0.frame.width > 0 && $0.frame.height > $0.frame.width })?.frame,
           fold.minX >= 280, proxy.size.width - fold.maxX >= 320 {
            return (fold.minX, fold.width)
        }
        return (340, 0)
    }

    /// Like the Mac's toolbar: how the photo is shown, then opening, sharing and the rest.
    private var macToolbar: some View {
        HStack(spacing: 10) {
            // The window's title, while there's room for it: half folded, the photo's side is narrower.
            ViewThatFits(in: .horizontal) {
                Text("Depth Lens")
                    .font(.headline)
                    .lineLimit(1)
                    .fixedSize()
                Color.clear
                    .frame(width: 0, height: 0)
            }
            Spacer(minLength: 8)
            HStack(spacing: 0) {
                macToggle("Lens zoom", systemImage: "plus.magnifyingglass", isOn: model.matchFieldOfView) {
                    model.setMatchFieldOfView(!model.matchFieldOfView)
                }
                macToggle("Depth map", systemImage: "square.3.layers.3d", isOn: model.preview == .depth) {
                    model.togglePreview(.depth)
                }
                // Stays while the app is busy, only dimmed, so nothing beside it moves. Share does too.
                if model.showsPartOfPhoto {
                    macToggle("Move view", systemImage: "crop", isOn: model.preview == .frame) {
                        model.togglePreview(.frame)
                    }
                }
            }
            .padding(.horizontal, 2)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay { Capsule().strokeBorder(Studio.hairline, lineWidth: 0.5) }
            .disabled(!model.canEdit)
            .opacity(model.canEdit ? 1 : 0.45)
            openMenu
            if let picture = model.result?.image ?? model.underlay {
                ShareLink(item: SharedPhoto { [model] in try await model.exportJPEG() },
                          preview: SharePreview("Depth Lens", image: Image(decorative: picture, scale: 1))) {
                    RoundIcon(systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.plain)
                .disabled(!model.canExport)
                .accessibilityLabel("Share")
            }
            macMoreMenu
        }
    }

    /// A switch for how the photo is shown, yellow while it's on.
    private func macToggle(_ title: String, systemImage: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isOn ? accent : .white)
                .frame(width: 40, height: 40)
                .background {
                    if isOn {
                        Circle()
                            .fill(.white.opacity(0.14))
                            .padding(3)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var openMenu: some View {
        Menu {
            Button {
                macEditor.photosPickerOpen = true
            } label: {
                Label("Choose from Photos", systemImage: "photo.on.rectangle")
            }
            Button {
                macEditor.importerOpen = true
            } label: {
                Label("Open from Files", systemImage: "folder")
            }
            if ProCamera.isAvailable {
                Button {
                    cameraOpen = true
                } label: {
                    Label("Take a photo", systemImage: "camera")
                }
            }
            Divider()
            Button {
                pickerItem = nil
                macEditor.openExample(model)
            } label: {
                Label("Try an example", systemImage: "sparkles")
            }
        } label: {
            RoundIcon(systemImage: "photo.badge.plus")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("Open a photo")
    }

    /// The toolbar's switches again, in words, then the lens's profile and the help.
    private var macMoreMenu: some View {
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
            Divider()
            if let lens = model.lens {
                Button {
                    macEditor.profileOpen = true
                } label: {
                    Label("About this lens: \(lens.displayName)", systemImage: "info.circle")
                }
            }
            Button {
                macEditor.helpOpen = true
            } label: {
                Label("How it works", systemImage: "questionmark.circle")
            }
        } label: {
            RoundIcon(systemImage: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("More options")
    }

    // MARK: Top bar

    @ViewBuilder
    private var topBar: some View {
        switch style {
        case .ring:
            HStack(spacing: 10) {
                libraryButton
                Spacer(minLength: 8)
                moreMenu()
                saveButton
            }
        case .rangefinder:
            HStack(spacing: 14) {
                PhotosPicker(selection: $pickerItem, matching: .images, preferredItemEncoding: .current) {
                    Text("Photos")
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Choose another photo")
                Spacer(minLength: 8)
                moreMenu(plain: true)
                textSaveButton
            }
        }
    }

    private var libraryButton: some View {
        PhotosPicker(selection: $pickerItem, matching: .images, preferredItemEncoding: .current) {
            RoundIcon(systemImage: "photo.on.rectangle")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Choose another photo")
    }

    private func moreMenu(plain: Bool = false) -> some View {
        Menu {
            Picker(selection: $style) {
                ForEach(EditorStyle.allCases) { option in
                    Label(option.title, systemImage: option.systemImage)
                        .tag(option)
                }
            } label: {
                Label("Layout", systemImage: "rectangle.3.group")
            }
            .pickerStyle(.menu)
            Divider()
            if ProCamera.isAvailable {
                Button {
                    cameraOpen = true
                } label: {
                    Label("Take a photo", systemImage: "camera")
                }
            }
            if let result = model.result {
                ShareLink(
                    item: SharedPhoto { [model] in try await model.exportJPEG() },
                    preview: SharePreview("Depth Lens", image: Image(decorative: result.image, scale: 1))
                ) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .disabled(!model.canExport)
            }
            Divider()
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
            if plain {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            } else {
                RoundIcon(systemImage: "ellipsis")
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("More options")
    }

    // MARK: Saving

    private var canSave: Bool { model.canExport || model.phase == .saving }

    /// Saves the photo, or once it's saved, opens it in Photos.
    private func saveTapped() {
        if model.phase == .saved {
            openSavedPhoto()
        } else {
            shutterPresses += 1
            model.saveToPhotos()
        }
    }

    /// Fixed width, so the top bar never reflows between Save, the spinner and Saved.
    private var saveButton: some View {
        Button(action: saveTapped) {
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
        .buttonStyle(PressScale())
        .disabled(!canSave)
        // A firm click like a shutter release.
        .sensoryFeedback(.impact(weight: .heavy), trigger: shutterPresses)
        .accessibilityLabel(saveLabel)
    }

    private var textSaveButton: some View {
        Button(action: saveTapped) {
            Group {
                if model.phase == .saving {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text(model.phase == .saved ? "Saved" : "Save")
                }
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(accent)
            .frame(minWidth: 48, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canSave)
        .opacity(canSave ? 1 : 0.45)
        .sensoryFeedback(.impact(weight: .heavy), trigger: shutterPresses)
        .accessibilityLabel(saveLabel)
    }

    private var saveLabel: String {
        model.phase == .saving ? "Saving photo" : (model.phase == .saved ? "Saved. Open in Photos" : "Save to Photos")
    }

    /// Photos has no public link to one photo. Its own `photos-navigation` link can open a photo
    /// by its id; if Photos won't take that, its redirect link opens the library, where the newest
    /// photo is the one just saved.
    private func openSavedPhoto() {
        let library = URL(string: "photos-redirect://")!
        func openLibrary() {
            openURL(library) { opened in
                if !opened { photosLinkFailed = true }
            }
        }
        guard let uuid = model.savedAssetID?.split(separator: "/").first,
              let photo = URL(string: "photos-navigation://contentmode?id=photos&assetuuid=\(uuid)&oneUp=1") else {
            openLibrary()
            return
        }
        openURL(photo) { opened in
            if !opened { openLibrary() }
        }
    }

    // MARK: Lenses and films

    /// A lens in the rows: a named look, or a lens favourited from the catalogue.
    private enum LensItem: Identifiable {
        case look(LensLook)
        case lens(LensSpec)

        var id: String {
            switch self {
            case let .look(look): DepthLensModel.favoriteKey(look: look)
            case let .lens(lens): DepthLensModel.favoriteKey(lens: lens)
            }
        }

        var title: String {
            switch self {
            case let .look(look): look.name
            case let .lens(lens): lens.name
            }
        }

        var thumbnailName: String {
            switch self {
            case let .look(look): look.thumbnailName
            case let .lens(lens): "lens-\(lens.id).jpg"
            }
        }
    }

    /// Favourites first, newest first, then the rest of the looks.
    private var lensItems: [LensItem] {
        var items: [LensItem] = model.favorites.compactMap { key in
            if let look = LensLooks.all.first(where: { DepthLensModel.favoriteKey(look: $0) == key }) { return .look(look) }
            if key.hasPrefix("lens:"), let lens = LensCatalog.lens(id: String(key.dropFirst(5))) { return .lens(lens) }
            return nil
        }
        items += LensLooks.all.filter { !model.isFavorite(DepthLensModel.favoriteKey(look: $0)) }.map { .look($0) }
        return items
    }

    /// The favourite key for a lens: its look when it is one, so a lens isn't in a row twice.
    private func favoriteKey(for lens: LensSpec) -> String {
        LensLooks.look(for: lens, control: 0).map { DepthLensModel.favoriteKey(look: $0) } ?? DepthLensModel.favoriteKey(lens: lens)
    }

    /// The row id of what's in use: its look, or the lens when it came from the catalogue.
    private var currentLensItemID: String? {
        if let look = model.look { return DepthLensModel.favoriteKey(look: look) }
        return model.lens.map { DepthLensModel.favoriteKey(lens: $0) }
    }

    private var lensName: String { model.look?.name ?? model.lens?.name ?? "Lens" }
    private var filmName: String { model.film?.name ?? "iPhone" }

    private func chooseLens(id: String) {
        if id == "all" {
            lensPickerOpen = true
            return
        }
        switch lensItems.first(where: { $0.id == id }) {
        case let .look(look): model.setLook(look)
        case let .lens(lens): model.setLens(lens)
        case nil: break
        }
    }

    private var lensStripItems: [StripItem] {
        var items = lensItems.map { StripItem(id: $0.id, title: $0.title, favorite: model.isFavorite($0.id)) }
        // A lens picked from the catalogue sits up front while it's in use.
        if model.look == nil, let lens = model.lens, let id = currentLensItemID, !items.contains(where: { $0.id == id }) {
            items.insert(StripItem(id: id, title: lens.name), at: 0)
        }
        items.append(StripItem(id: "all", title: "All lenses", opensSymbol: "square.grid.2x2"))
        return items
    }

    /// The flower-and-lights sample rendered through a look's lens.
    private func lensThumbnail(_ item: StripItem) -> Image? {
        let name: String
        if let look = LensLooks.all.first(where: { DepthLensModel.favoriteKey(look: $0) == item.id }) {
            name = look.thumbnailName
        } else if item.id.hasPrefix("lens:") {
            name = "lens-\(item.id.dropFirst(5)).jpg"
        } else {
            return nil
        }
        return UIImage(named: name).map { Image(uiImage: $0) }
    }

    /// The current photo through a film, or as the iPhone made it.
    private func filmThumbnail(_ item: StripItem) -> Image? {
        model.filmPreviews[item.id].map { Image(decorative: $0, scale: 1) }
    }

    /// Featured presets after favourites, with a preset picked from the catalogue up front.
    private var stripPresets: [FilmPreset] {
        let favorites = model.favorites.compactMap { key in
            FilmPresets.all.first { DepthLensModel.favoriteKey(film: $0) == key }
        }
        var rest = FilmPresets.featured.filter { !model.isFavorite(DepthLensModel.favoriteKey(film: $0)) }
        if let film = model.film, !favorites.contains(film), !rest.contains(film) { rest.insert(film, at: 0) }
        return favorites + rest
    }

    private var filmStripItems: [StripItem] {
        [StripItem(id: "iphone", title: "iPhone")]
            + stripPresets.map { StripItem(id: $0.id, title: $0.name, favorite: model.isFavorite(DepthLensModel.favoriteKey(film: $0))) }
            + [StripItem(id: "all", title: "All film", opensSymbol: "film.stack")]
    }

    private func chooseFilm(id: String) {
        switch id {
        case "all": filmPickerOpen = true
        case "iphone": model.setFilm(nil)
        default: if let preset = FilmPresets.preset(id: id) { model.setFilm(preset) }
        }
    }

    private func toggleFilmFavorite(_ id: String) {
        guard let preset = FilmPresets.preset(id: id) else { return }
        model.toggleFavorite(DepthLensModel.favoriteKey(film: preset))
    }

    // MARK: Scales

    /// The lens's stops from wide open to its narrowest, as the ruler and ring read.
    private var apertureStops: [Double] { (model.lens?.blurStops ?? []).reversed() }

    private var apertureIndex: Int {
        apertureStops.firstIndex { abs(log($0 / model.aperture)) < 0.02 } ?? 0
    }

    /// Wide open and the full stops, leaving room beside wide open.
    private func apertureLabel(_ index: Int) -> String? {
        let stops = apertureStops
        guard stops.indices.contains(index) else { return nil }
        let labelled = index == 0 || (ApertureMarks.isFullStop(stops[index]) && index >= 2)
        return labelled ? FNumber.text(stops[index], prefix: false) : nil
    }

    private func setApertureStep(_ index: Int) {
        guard let lens = model.lens, apertureStops.indices.contains(index) else { return }
        let stop = apertureStops[index]
        guard stop != model.aperture else { return }
        model.setBlur(lens.blur(forAperture: stop))
    }

    private var apertureRuler: some View {
        StepRuler(count: apertureStops.count, selected: apertureIndex, label: apertureLabel) { index, _ in
            setApertureStep(index)
        }
        .frame(height: 44)
        .accessibilityLabel("Background blur")
        .accessibilityValue(FNumber.text(model.aperture))
    }

    private var filmIsActive: Bool { model.film.map { $0.id != FilmPresets.natural.id } ?? false }
    private var strengthIndex: Int { Int((model.filmStrength * 20).rounded()) }

    private func setStrengthStep(_ index: Int, ended: Bool) {
        model.setFilmStrength(Double(index) / 20, commit: ended)
    }

    /// Dimmed for iPhone and Natural, which have nothing to blend.
    private var strengthRuler: some View {
        StepRuler(count: 21, selected: strengthIndex, label: { $0 % 5 == 0 ? "\($0 * 5)" : nil }, spacing: 12) { index, ended in
            setStrengthStep(index, ended: ended)
        }
        .frame(height: 44)
        .disabled(!filmIsActive)
        .opacity(filmIsActive ? 1 : 0.35)
        .accessibilityLabel("Film strength")
        .accessibilityValue("\(strengthIndex * 5) percent")
    }

    private func controlRange(_ lensControl: LensSpec.Control) -> (low: Double, count: Int) {
        lensControl.isTwoWay ? (-1, 21) : (0, 11)
    }

    private func controlIndex(_ lensControl: LensSpec.Control) -> Int {
        Int(((model.control - controlRange(lensControl).low) * 10).rounded())
    }

    private func controlLabel(_ lensControl: LensSpec.Control, _ index: Int) -> String? {
        guard index % 5 == 0 else { return nil }
        let value = controlRange(lensControl).low + Double(index) / 10
        return String(format: lensControl.isTwoWay ? "%+.1f" : "%.1f", value)
    }

    private func setControlStep(_ lensControl: LensSpec.Control, _ index: Int, ended: Bool) {
        model.setControl(controlRange(lensControl).low + Double(index) / 10, commit: ended)
    }

    private func controlRuler(_ lensControl: LensSpec.Control) -> some View {
        StepRuler(count: controlRange(lensControl).count, selected: controlIndex(lensControl),
                  label: { controlLabel(lensControl, $0) }, spacing: 12) { index, ended in
            setControlStep(lensControl, index, ended: ended)
        }
        .frame(height: 44)
        .accessibilityLabel(friendlyLabels(lensControl).title)
    }

    /// Plain names for the lenses' mechanical controls.
    private func friendlyLabels(_ lensControl: LensSpec.Control) -> (title: String, low: String, high: String) {
        switch lensControl.name {
        case "Soft focus": ("Glow", "None", "Lots")
        case "Defocus control": ("Blur style", "Front", "Back")
        default: (lensControl.name, lensControl.lowLabel, lensControl.highLabel)
        }
    }

    // MARK: 6 · Aperture ring

    private enum RingScale { case aperture, control, film }

    /// What the ring turns: the aperture, the lens's own control, or the film's strength.
    private var ringScaleShown: RingScale {
        ringScale == .control && model.lens?.control == nil ? .aperture : ringScale
    }

    /// A real aperture ring: pictures of the looks (or films) above, the whole ring that turns
    /// under the thumb with the name and value inside it, and a switch for what it turns.
    private var ringControls: some View {
        let scale = ringScaleShown
        let film = scale == .film
        return VStack(spacing: 0) {
            Group {
                if film {
                    ThumbStrip(items: filmStripItems, selected: model.film?.id ?? "iphone", image: filmThumbnail,
                               choose: chooseFilm(id:), hold: toggleFilmFavorite)
                        .disabled(!model.canUseFilm)
                } else {
                    ThumbStrip(items: lensStripItems, selected: currentLensItemID, image: lensThumbnail,
                               choose: chooseLens(id:)) { model.toggleFavorite($0) }
                }
            }
            .frame(height: 60)
            .padding(.top, 6)
            ApertureRing(count: ringCount(scale), selected: ringIndex(scale), label: { ringLabel(scale, $0) },
                         title: film ? filmName : lensName, value: ringValue(scale)) { index, ended in
                ringChoose(scale, index, ended: ended)
            }
            .frame(height: 150)
            .disabled(film && !filmIsActive)
            .opacity(film && !filmIsActive ? 0.45 : 1)
                        HStack(spacing: 0) {
                ringScaleButton(.aperture, title: "Aperture")
                if let lensControl = model.lens?.control {
                    ringScaleButton(.control, title: friendlyLabels(lensControl).title)
                }
                ringScaleButton(.film, title: "Film")
            }
            .padding(3)
            .background(.white.opacity(0.06), in: Capsule())
            .frame(height: 38)
            .padding(.bottom, 6)
            .sensoryFeedback(.selection, trigger: ringScale)
        }
    }

    private func ringScaleButton(_ scale: RingScale, title: String) -> some View {
        let on = ringScaleShown == scale
        return Button {
            withAnimation(.snappy(duration: 0.24)) { ringScale = scale }
        } label: {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(on ? .white : .white.opacity(0.45))
                .padding(.horizontal, 16)
                .frame(height: 30)
                .background {
                    if on {
                        Capsule()
                            .fill(.white.opacity(0.14))
                            .matchedGeometryEffect(id: "scale", in: ringSwitch)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func ringCount(_ scale: RingScale) -> Int {
        switch scale {
        case .aperture: apertureStops.count
        case .control: model.lens?.control.map { controlRange($0).count } ?? 1
        case .film: 21
        }
    }

    private func ringIndex(_ scale: RingScale) -> Int {
        switch scale {
        case .aperture: apertureIndex
        case .control: model.lens?.control.map(controlIndex) ?? 0
        case .film: strengthIndex
        }
    }

    private func ringLabel(_ scale: RingScale, _ index: Int) -> String? {
        switch scale {
        case .aperture: apertureLabel(index)
        case .control: model.lens?.control.flatMap { controlLabel($0, index) }
        case .film: index % 5 == 0 ? "\(index * 5)" : nil
        }
    }

    private func ringValue(_ scale: RingScale) -> String {
        switch scale {
        case .aperture: FNumber.text(model.aperture)
        case .control: String(format: model.lens?.control?.isTwoWay == true ? "%+.1f" : "%.1f", model.control)
        case .film: "\(strengthIndex * 5)%"
        }
    }

    private func ringChoose(_ scale: RingScale, _ index: Int, ended: Bool) {
        switch scale {
        case .aperture: setApertureStep(index)
        case .control: if let lensControl = model.lens?.control { setControlStep(lensControl, index, ended: ended) }
        case .film: setStrengthStep(index, ended: ended)
        }
    }

    // MARK: 9 · Rangefinder

    private enum PlateValue { case lens, aperture, film }

    /// Quiet and typographic, like a rangefinder's top plate: three values, and under them the
    /// control for the one you tap.
    private var rangefinderControls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                plateColumn(.lens, label: "Lens", text: lensName, mono: false,
                            thumbnail: currentLensItemID.flatMap { lensThumbnail(StripItem(id: $0, title: lensName)) })
                plateDivider
                plateColumn(.aperture, label: "Aperture", text: FNumber.text(model.aperture), mono: true)
                plateDivider
                plateColumn(.film, label: "Film", text: filmName, mono: false,
                            thumbnail: filmThumbnail(StripItem(id: model.film?.id ?? "iphone", title: filmName)))
            }
            .frame(height: 72)
            Group {
                switch plateValue {
                case .lens:
                    VStack(spacing: 2) {
                        ThumbStrip(items: lensStripItems, selected: currentLensItemID, image: lensThumbnail,
                                   choose: chooseLens(id:)) { model.toggleFavorite($0) }
                            .frame(height: 60)
                        if let lensControl = model.lens?.control {
                            controlRuler(lensControl)
                        }
                    }
                case .aperture:
                    apertureRuler
                        .padding(.top, 22)
                case .film:
                    VStack(spacing: 2) {
                        ThumbStrip(items: filmStripItems, selected: model.film?.id ?? "iphone", image: filmThumbnail,
                                   choose: chooseFilm(id:), hold: toggleFilmFavorite)
                            .frame(height: 60)
                            .disabled(!model.canUseFilm)
                        strengthRuler
                    }
                }
            }
            .frame(height: 108, alignment: .top)
            .padding(.top, 4)
        }
    }

    private var plateDivider: some View {
        Rectangle()
            .fill(.white.opacity(0.1))
            .frame(width: 1, height: 38)
    }

    private func plateColumn(_ value: PlateValue, label: String, text: String, mono: Bool, thumbnail: Image? = nil) -> some View {
        let on = plateValue == value
        return Button {
            withAnimation(.snappy(duration: 0.2)) { plateValue = value }
        } label: {
            VStack(spacing: 5) {
                Text(label.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .kerning(1.6)
                    .foregroundStyle(.white.opacity(0.38))
                HStack(spacing: 6) {
                    // The look's sample or the photo through the film, at a glance.
                    if let thumbnail {
                        thumbnail
                            .resizable()
                            .scaledToFill()
                            .frame(width: 20, height: 20)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(Studio.hairline, lineWidth: 0.5)
                            }
                    }
                    Text(text)
                        .font(.system(size: 17, weight: .semibold, design: mono ? .monospaced : .default))
                        .foregroundStyle(on ? accent : .white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .contentTransition(.numericText())
                }
                Capsule()
                    .fill(on ? accent : .clear)
                    .frame(width: 18, height: 2)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label): \(text)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: The photo

    private var showsTapHint: Bool {
        !hasSetFocus && model.canEdit && model.preview == .edited && model.phase != .predicting
    }

    /// The photo at the zoom on screen: the latest render, the original or depth map while
    /// comparing, and the plain photo underneath, which shows at the edges while a new zoom renders.
    private var imageCanvas: some View {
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
                    .gesture(PinchGesture { state, scale, location in
                        pinch(state, scale: scale, location: location, size: proxy.size)
                    })
                }
            }
        }
        .overlay {
            if model.phase == .predicting {
                DepthScan(color: accent)
            }
        }
        .overlay {
            // Saves from the top bar, or from the Mac layout's column.
            ShutterFlash(trigger: shutterPresses + macEditor.shutterPresses)
        }
        .overlay(alignment: .top) {
            canvasTop
                .padding(10)
                .animation(.easeOut(duration: 0.2), value: showsTapHint)
        }
        .overlay(alignment: .bottom) {
            HStack(spacing: 8) {
                if model.isWorking {
                    WorkingChip(text: model.phase == .predicting ? "Finding what's near and far" : nil)
                        .accessibilityLabel(model.phase.title)
                }
                Spacer(minLength: 0)
                if model.isZoomed {
                    ZoomChip(zoom: model.zoom, accent: accent) {
                        model.resetZoom()
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .padding(10)
            .animation(.snappy(duration: 0.2), value: model.isZoomed)
        }
        // Focus confirmation, like a camera locking on.
        .sensoryFeedback(.impact(weight: .light, intensity: 0.9), trigger: focusTaps)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: model.preview == .original)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Photo")
        .accessibilityHint("Tap the part of the photo you want sharp. Pinch to zoom and crop. Touch and hold to see the original.")
    }

    @ViewBuilder
    private var canvasTop: some View {
        if let notice {
            noticeRow(notice)
                .transition(.opacity)
        } else if let badge = previewBadge {
            CanvasChip(text: badge, systemImage: nil)
                .allowsHitTesting(false)
        } else if showsTapHint {
            CanvasChip(text: "Tap what you want sharp", systemImage: "hand.tap")
                .allowsHitTesting(false)
                .transition(.opacity)
        }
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
        /// A second finger made this a pinch, so it neither focuses nor compares.
        var pinched = false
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
                        guard !Task.isCancelled, var held = press, !held.moved, !held.pinched else { return }
                        held.comparing = true
                        press = held
                        model.showOriginal(true)
                    }
                    press = started
                }
                guard var current = press, !current.comparing, !current.pinched else { return }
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
                if current.pinched { return }
                if current.comparing {
                    model.showOriginal(false)
                } else if current.moved {
                    focusTaps += 1
                } else {
                    setFocus(at: value.location, in: size, tapped: true)
                }
            }
    }

    private struct PinchStart {
        var view: CGRect
        var location: CGPoint
    }

    /// Two fingers zoom and crop: the spot between them stays under them as they spread and move.
    private func pinch(_ state: UIGestureRecognizer.State, scale: CGFloat, location: CGPoint, size: CGSize) {
        guard model.canEdit, size.width > 0, size.height > 0 else { return }
        switch state {
        case .began:
            pinchStart = PinchStart(view: model.view, location: location)
            if var current = press {
                current.timer?.cancel()
                if current.comparing { model.showOriginal(false) }
                current.comparing = false
                current.pinched = true
                press = current
            }
        case .changed:
            guard let start = pinchStart else { return }
            let side = start.view.width / max(scale, 0.01)
            let anchor = CGPoint(x: start.view.minX + start.location.x / size.width * start.view.width,
                                 y: start.view.minY + start.location.y / size.height * start.view.height)
            model.setView(CGRect(x: anchor.x - location.x / size.width * side, y: anchor.y - location.y / size.height * side,
                                 width: side, height: side), commit: false)
        case .ended, .cancelled, .failed:
            guard pinchStart != nil else { return }
            pinchStart = nil
            model.setView(model.view, commit: true)
        default:
            break
        }
    }

    // MARK: - Notices

    private enum Notice {
        case failure(String), exportFailure(String), photosClosed, littleDepth, framing(String)

        /// Tips can be closed for the rest of the photo, and a failed export once it's read; other
        /// failures and save state can't.
        var closeKey: String? {
            switch self {
            case .littleDepth: "littleDepth"
            case let .framing(note): note
            case .exportFailure: "exportFailure"
            case .failure, .photosClosed: nil
            }
        }
    }

    /// At most one short notice, on the photo's top edge, most important first.
    private var notice: Notice? {
        if let detail = model.phase.detail { return .failure(detail) }
        // Export to Files, from the Mac layout's column.
        if let failure = macEditor.exportFailure { return .exportFailure(failure) }
        if photosLinkFailed && model.phase == .saved { return .photosClosed }
        if model.hasLittleDepth && model.preview == .edited && !closedNotices.contains("littleDepth") { return .littleDepth }
        if let note = model.framingNote, !closedNotices.contains(note) { return .framing(note) }
        return nil
    }

    private func noticeRow(_ notice: Notice) -> some View {
        let (icon, color, text): (String, Color, String) = switch notice {
        case let .failure(message), let .exportFailure(message): ("exclamationmark.triangle.fill", .red, message)
        case .photosClosed: ("checkmark.circle.fill", accent, "Your photo is saved. Open the Photos app to see it.")
        case .littleDepth: ("lightbulb.fill", accent,
                            "Everything here is far away, so there's little to blur. Photos with something close to the camera work best.")
        case let .framing(note): ("plus.magnifyingglass", .white.opacity(0.7), note)
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(text)
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let key = notice.closeKey {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) {
                        if case .exportFailure = notice {
                            macEditor.exportFailure = nil
                        } else {
                            _ = closedNotices.insert(key)
                        }
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close tip")
            }
        }
        .font(.footnote)
        .padding(.leading, 12)
        .padding(.trailing, notice.closeKey == nil ? 12 : 4)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func failureText(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.footnote)
            .foregroundStyle(.red.opacity(0.95))
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Camera pieces

/// UIKit's pinch, for the point between the fingers as well as the scale, which SwiftUI's
/// magnify gesture doesn't report.
private struct PinchGesture: UIGestureRecognizerRepresentable {
    let update: (UIGestureRecognizer.State, CGFloat, CGPoint) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPinchGestureRecognizer {
        let recognizer = UIPinchGestureRecognizer()
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPinchGestureRecognizer, context: Context) {
        update(recognizer.state, recognizer.scale, context.converter.localLocation)
    }

    /// Lets the pinch run alongside the photo's tap, drag and hold gesture.
    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

extension View {
    /// A card or row: tap to choose it, touch and hold to favourite it (or stop favouriting it).
    func holdToFavorite(isFavorite: Bool, select: @escaping () -> Void, toggle: @escaping () -> Void) -> some View {
        self
            .onTapGesture(perform: select)
            .onLongPressGesture(minimumDuration: 0.45, perform: toggle)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, select)
            .accessibilityAction(named: isFavorite ? "Remove from favourites" : "Add to favourites", toggle)
    }
}

private struct RoundIcon: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 40, height: 40)
            // Frosted, so the buttons read on top of the photo.
            .background(.ultraThinMaterial, in: Circle())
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

private struct HelpView: View {
    /// For iPhone Duo's open layout, the Mac's: sliders in a column beside the photo.
    var macLayout = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HelpRow(systemImage: "photo", title: "Pick a photo",
                            text: "Photos with something close to the camera work best, like a person, a pet or a flower, with the background farther away.")
                    HelpRow(systemImage: "square.and.arrow.up", title: "Open from Photos",
                            text: "In the Photos app, tap Share on a photo and choose Depth Lens. The photo opens here, ready to edit.")
                    HelpRow(systemImage: "viewfinder", title: "Tap what should stay sharp",
                            text: "Depth Lens works out how far away everything is. What you tap stays sharp, and things get blurrier the farther they are from it.")
                    HelpRow(systemImage: "camera.filters", title: "Choose a look",
                            text: "Portrait is great for people. Night lights suits photos with lights in the background. Dreamy and Soft glow give a softer feel.")
                    HelpRow(systemImage: macLayout ? "slider.horizontal.3" : "dial.medium", title: "Set the blur",
                            text: "\(macLayout ? "Slide Aperture" : "Turn the aperture") toward its smallest number (wide open) for a blurrier background, or toward f/16 to keep more of it sharp. Each stop clicks, like a real lens.")
                    HelpRow(systemImage: "rectangle.3.group", title: "Layouts",
                            text: macLayout
                                ? "Open flat, iPhone Duo puts the settings in a column beside the photo, like Depth Lens on the Mac. Closed or turned upright, the controls go under the photo: Aperture ring or Rangefinder, under Layout in the ⋯ menu."
                                : "Two ways to lay out the controls: Aperture ring and Rangefinder. Switch under Layout in the ⋯ menu.")
                    HelpRow(systemImage: "film", title: "Add a film",
                            text: "Under Film, each preset takes your photo back to the light before the iPhone's processing, then adds a film's colour, grain and glow. Strength sets how much. \(macLayout ? "Grain and glow fine-tune a film, and Save as My Film keeps your version. " : "")Photos taken in Depth Lens's own camera are saved as raw, so they start from completely unprocessed light.")
                    HelpRow(systemImage: "arrow.up.left.and.arrow.down.right", title: "Zoom and crop",
                            text: "Pinch the photo to zoom in, and move your fingers to choose what's in the picture. What you see is what's saved. Tap the zoom button to see the whole photo again.")
                    HelpRow(systemImage: "star", title: "Favourites",
                            text: macLayout
                                ? "Touch and hold a look or a film, then choose Add to Favourites. Favourites come first."
                                : "Touch and hold a look or a film to make it a favourite. Favourites come first in the row. Hold it again to take it off.")
                    HelpRow(systemImage: "square.split.2x1", title: "Compare",
                            text: "Touch and hold anywhere on the photo to see your original.")
                    HelpRow(systemImage: "square.and.arrow.down", title: "Save",
                            text: macLayout
                                ? "Save to Photos adds a full-quality copy to your photo library, and Export saves one in Files. Your original photo stays as it was."
                                : "Save adds a full-quality copy to your photo library. Your original photo stays as it was.")
                }
                Section("Why it looks real") {
                    Text("Every look is a real camera lens, recreated from its original design, piece of glass by piece of glass. That's why each one blurs, glows and darkens the corners in its own way.")
                        .font(.subheadline)
                        .padding(.vertical, 4)
                }
                Section("For photographers") {
                    Text("\(macLayout ? "The Aperture slider" : "The blur dial") is the lens's own aperture, in third stops from f/16 to wide open. Each look is a lens ray-traced from its patent prescription; About this lens in the ⋯ menu shows its design, bokeh across the frame and vignetting. Depth comes from Apple's Depth Pro 2 at 1536 × 1152, and blur edges are matched to your photo pixel by pixel.")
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
    var favorites: [String] = []
    /// A lens's favourite key: its look when it is one.
    var favoriteKey: (LensSpec) -> String = { "lens:" + $0.id }
    var toggleFavorite: (String) -> Void = { _ in }
    let choose: (LensSpec) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    /// Favourited lenses, newest first.
    private var favoriteLenses: [LensSpec] {
        favorites.compactMap { key in LensCatalog.all.first { favoriteKey($0) == key } }
    }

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
                        Text("Every look in Depth Lens is one of these real lenses, recreated from its original design. Each picture shows the same flower and lights through that lens. Pick any of them, or touch and hold one to add it to your favourites.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if !favoriteLenses.isEmpty {
                        Section("Favourites") {
                            ForEach(favoriteLenses) { lens in
                                row(lens)
                            }
                        }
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
            .sensoryFeedback(.impact(weight: .medium), trigger: favorites)
            .animation(.snappy, value: favorites)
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
        let key = favoriteKey(lens)
        let isFavorite = favorites.contains(key)
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.tint)
                    }
                    Text(lens.displayName)
                        .foregroundStyle(.primary)
                }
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isFavorite ? "\(lens.displayName), favourite" : lens.displayName)
        .accessibilityHint(lens.look ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .holdToFavorite(isFavorite: isFavorite) {
            choose(lens)
        } toggle: {
            toggleFavorite(key)
        }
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

/// Every film preset, grouped like a film fridge, with the current photo through each.
struct FilmCatalogueView: View {
    let selected: FilmPreset?
    let previews: [String: CGImage]
    var favorites: [String] = []
    var toggleFavorite: (String) -> Void = { _ in }
    let choose: (FilmPreset?) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    /// Favourited films, newest first.
    private var favoriteFilms: [FilmPreset] {
        favorites.compactMap { key in FilmPresets.all.first { DepthLensModel.favoriteKey(film: $0) == key } }
    }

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
                        Text("Each film starts from your photo without the iPhone's processing, then adds that film's colour, grain and glow. The pictures show your photo through each one. Touch and hold a film to add it to your favourites.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button {
                            choose(nil)
                        } label: {
                            row(name: "iPhone", description: "The photo as your iPhone processed it.", effects: "",
                                image: previews["iphone"], isSelected: selected == nil, isFavorite: false)
                        }
                        .buttonStyle(.plain)
                    }
                    if !favoriteFilms.isEmpty {
                        Section("Favourites") {
                            ForEach(favoriteFilms) { preset in
                                presetRow(preset)
                            }
                        }
                    }
                }
                ForEach(FilmCategory.allCases) { category in
                    let presets = filtered.filter { $0.category == category }
                    if !presets.isEmpty {
                        Section(category.title) {
                            ForEach(presets) { preset in
                                presetRow(preset)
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
            .sensoryFeedback(.impact(weight: .medium), trigger: favorites)
            .animation(.snappy, value: favorites)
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

    /// Tap to use the film; touch and hold to favourite it.
    private func presetRow(_ preset: FilmPreset) -> some View {
        let key = DepthLensModel.favoriteKey(film: preset)
        let isFavorite = favorites.contains(key)
        return row(name: preset.name, description: preset.description, effects: Self.effectsLine(preset.effects),
                   image: previews[preset.id], isSelected: preset.id == selected?.id, isFavorite: isFavorite)
            .accessibilityHint(preset.description)
            .holdToFavorite(isFavorite: isFavorite) {
                choose(preset)
            } toggle: {
                toggleFavorite(key)
            }
    }

    private func row(name: String, description: String, effects: String, image: CGImage?, isSelected: Bool,
                     isFavorite: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.tint)
                    }
                    Text(name)
                        .foregroundStyle(.primary)
                }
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

// The photo's RAW file when it's picked (`LibraryRawFile`) and the full-size JPEG when it's shared
// (`SharedPhoto`) are in Mac/MacEditorState.swift, which the iPhone app shares with the Mac's.
