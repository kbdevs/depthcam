import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The window: the settings in a column on the left, the photo on the right.
struct MacEditorView: View {
    @ObservedObject var model: DepthLensModel
    @ObservedObject var editor: MacEditorState
    @State private var pickerItem: PhotosPickerItem?
    @State private var dropTargeted = false

    var body: some View {
        NavigationSplitView {
            MacSettingsColumn(model: model, editor: editor)
                .navigationSplitViewColumnWidth(min: 300, ideal: 330, max: 420)
        } detail: {
            MacPhotoCanvas(model: model, editor: editor)
        }
        .navigationTitle("Depth Lens")
        .navigationSubtitle(editor.fileName ?? "")
        .toolbar { toolbar }
        .overlay {
            if dropTargeted { dropHighlight }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in
            editor.openDrop(providers, model: model)
        }
        .fileImporter(isPresented: $editor.importerOpen, allowedContentTypes: [.image]) { result in
            if case let .success(url) = result { editor.openFile(url, model: model) }
        }
        .photosPicker(isPresented: $editor.photosPickerOpen, selection: $pickerItem, matching: .images,
                      preferredItemEncoding: .current)
        .task(id: pickerItem) { await openPickedPhoto() }
        .sheet(isPresented: $editor.lensCatalogueOpen) {
            MacLensCatalogue(model: model)
        }
        .sheet(isPresented: $editor.filmCatalogueOpen) {
            MacFilmCatalogue(model: model, editor: editor)
        }
        .sheet(isPresented: $editor.profileOpen) {
            if let lens = model.lens {
                LensProfileView(lens: lens, aperture: model.aperture, focusDistance: model.focusDistance,
                                optics: model.result?.optics)
                    .frame(minWidth: 640, idealWidth: 700, minHeight: 680, idealHeight: 820)
            }
        }
        .sheet(isPresented: $editor.helpOpen) {
            MacHelpView()
        }
        .sheet(isPresented: $editor.creditsOpen) {
            MacFilmCreditsSheet()
        }
        .frame(minWidth: 960, minHeight: 640)
        .preferredColorScheme(.dark)
        .tint(Studio.accent)
        #if DEBUG
        .task { await MacSnapshot.runIfRequested(model: model, editor: editor) }
        #endif
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // How the photo is shown.
        ToolbarItemGroup(placement: .primaryAction) {
            Toggle(isOn: Binding(get: { model.matchFieldOfView }, set: { model.setMatchFieldOfView($0) })) {
                Label("Lens Zoom", systemImage: "plus.magnifyingglass")
            }
            .help("Lens zoom: crop to what this lens would see from where the photo was taken")
            .disabled(!model.canEdit)
            Toggle(isOn: Binding(get: { model.preview == .depth }, set: { _ in model.togglePreview(.depth) })) {
                Label("Depth Map", systemImage: "square.3.layers.3d")
            }
            .help("Show the depth map: brighter is closer (⌥⌘D)")
            .disabled(!model.canEdit)
            // Stays while the app is busy, only dimmed, so nothing beside it moves. Share does too.
            if model.showsPartOfPhoto {
                Toggle(isOn: Binding(get: { model.preview == .frame }, set: { _ in model.togglePreview(.frame) })) {
                    Label("Move View", systemImage: "crop")
                }
                .help("Choose what the lens sees: drag the frame on the photo")
                .disabled(!model.canEdit)
            }
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button("Open…", systemImage: "folder") { editor.importerOpen = true }
                Button("Choose from Photos…", systemImage: "photo.on.rectangle") { editor.photosPickerOpen = true }
                Divider()
                Button("Open the Example", systemImage: "sparkles") { editor.openExample(model) }
            } label: {
                Label("Open", systemImage: "photo.badge.plus")
            } primaryAction: {
                editor.importerOpen = true
            }
            .help("Open a photo. Click and hold for Photos and the example.")

            if let picture = model.result?.image ?? model.underlay {
                ShareLink(item: SharedPhoto { [model] in try await model.exportJPEG() },
                          preview: SharePreview(editor.fileName ?? "Depth Lens", image: Image(decorative: picture, scale: 1))) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .disabled(!model.canExport)
                .help("Share the photo as it looks now")
            }
        }
    }

    private var dropHighlight: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(Studio.accent, style: StrokeStyle(lineWidth: 3, dash: [10, 7]))
            .background(Studio.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                CanvasChip(text: "Drop to open this photo", systemImage: "photo.badge.plus")
                    .scaleEffect(1.25)
            }
            .padding(10)
            .allowsHitTesting(false)
    }

    // MARK: Photos

    /// A photo picked in the Photos picker. Takes the RAW file when there is one, so films start
    /// from unprocessed light.
    private func openPickedPhoto() async {
        guard let item = pickerItem else { return }
        var data: Data?
        if item.supportedContentTypes.contains(where: { $0.conforms(to: .rawImage) }) {
            data = try? await item.loadTransferable(type: LibraryRawFile.self)?.data
        }
        if data == nil {
            data = try? await item.loadTransferable(type: Data.self)
        }
        guard !Task.isCancelled else { return }
        pickerItem = nil
        if let data {
            editor.openData(data, name: nil, model: model)
        } else {
            model.reportImportError()
        }
    }
}
