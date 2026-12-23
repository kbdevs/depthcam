#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CoreTransferable
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// What the window shows besides the photo and its settings: sheets, pickers, the open file's name
/// and exports. The menu bar drives it too. iPhone Duo uses it for the same layout when it's open
/// (see `DepthLensView`).
@MainActor
final class MacEditorState: ObservableObject {
    @Published var importerOpen = false
    @Published var photosPickerOpen = false
    @Published var lensCatalogueOpen = false
    @Published var filmCatalogueOpen = false
    @Published var profileOpen = false
    @Published var helpOpen = false
    @Published var creditsOpen = false
    /// The open photo's file name without its extension, for the title bar and exported files.
    @Published private(set) var fileName: String?
    /// A full-size export is rendering.
    @Published private(set) var isExporting = false
    /// Why the last export didn't work, shown on the photo until it's closed.
    @Published var exportFailure: String?
    /// Counts saves, for the shutter blink.
    @Published private(set) var shutterPresses = 0
    @Published private var savePanelOpen = false
    /// On iPhone, Export asks Files where to save, through the view's file exporter.
    @Published var exporterOpen = false
    /// Films made on this Mac or iPhone, newest first.
    @Published private(set) var myFilms: [MyFilm] = MyFilm.load()
    /// The My film last chosen, so changes to its sliders can be saved back to it.
    @Published private(set) var editingMyFilmID: String?
    /// The prompts for naming a new film and renaming one.
    @Published var namingFilm = false
    @Published var renamingFilm: MyFilm?

    /// A sheet or panel is up, so shortcuts that could clash with typing in it stay off.
    var isPresenting: Bool {
        importerOpen || photosPickerOpen || lensCatalogueOpen || filmCatalogueOpen || profileOpen || helpOpen
            || creditsOpen || savePanelOpen || exporterOpen || namingFilm || renamingFilm != nil
    }

    func closeSheets() {
        lensCatalogueOpen = false
        filmCatalogueOpen = false
        profileOpen = false
        helpOpen = false
        creditsOpen = false
    }

    // MARK: Opening

    /// A photo file from Open, Finder or a drop. Read off the main thread, as RAW files can be large.
    func openFile(_ url: URL, model: DepthLensModel) {
        Task {
            let data = await Task.detached(priority: .userInitiated) { () -> Data? in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try? Data(contentsOf: url, options: .mappedIfSafe)
            }.value
            guard let data else {
                model.reportImportError()
                return
            }
            openData(data, name: url.deletingPathExtension().lastPathComponent, model: model)
        }
    }

    func openData(_ data: Data, name: String?, model: DepthLensModel) {
        closeSheets()
        fileName = name
        exportFailure = nil
        model.loadPhoto(.file(data))
    }

    func openExample(_ model: DepthLensModel) {
        closeSheets()
        fileName = "Example"
        exportFailure = nil
        model.loadPhoto(.example)
    }

    /// A drag from Finder, Photos or a browser: the file when there is one, otherwise the image.
    func openDrop(_ providers: [NSItemProvider], model: DepthLensModel) -> Bool {
        guard let provider = providers.first else { return false }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            _ = provider.loadObject(ofClass: URL.self) { [weak self] url, _ in
                guard let url, url.isFileURL else { return }
                Task { @MainActor in self?.openFile(url, model: model) }
            }
            return true
        }
        guard let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .image) }) else { return false }
        let name = provider.suggestedName
        _ = provider.loadFileRepresentation(for: type) { [weak self] url, _, _ in
            // The file only lasts until this returns.
            let data = url.flatMap { try? Data(contentsOf: $0) }
            Task { @MainActor in
                guard let self else { return }
                if let data {
                    self.openData(data, name: name, model: model)
                } else {
                    model.reportImportError()
                }
            }
        }
        return true
    }

    // MARK: Saving and exporting

    func saveToPhotos(_ model: DepthLensModel) {
        guard model.canExport else { return }
        shutterPresses += 1
        model.saveToPhotos()
    }

    #if os(macOS)
    /// Photos on the Mac has no link to one photo, so this opens the library, where the newest
    /// photo is the one just saved.
    func showPhotos(_ model: DepthLensModel) {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Photos.app"),
                                           configuration: NSWorkspace.OpenConfiguration())
    }
    #else
    /// Opens the photo just saved in Photos, through Photos' own link to one photo; if Photos won't
    /// take that, its library, where the newest photo is the one just saved.
    func showPhotos(_ model: DepthLensModel) {
        let library = URL(string: "photos-redirect://")!
        guard let uuid = model.savedAssetID?.split(separator: "/").first,
              let photo = URL(string: "photos-navigation://contentmode?id=photos&assetuuid=\(uuid)&oneUp=1") else {
            UIApplication.shared.open(library)
            return
        }
        UIApplication.shared.open(photo) { opened in
            if !opened { UIApplication.shared.open(library) }
        }
    }

    /// Asks Files where to save a full-size JPEG of the photo as it looks now. The view's file
    /// exporter renders it once a place is chosen.
    func export(_ model: DepthLensModel) {
        guard model.canExport else { return }
        exporterOpen = true
    }
    #endif

    #if os(macOS)
    /// Asks where to save a full-size JPEG of the photo as it looks now, then renders and writes it.
    func export(_ model: DepthLensModel) {
        guard model.canExport, !savePanelOpen, !isExporting else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.jpeg]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = "\(fileName ?? "Photo") Depth Lens.jpg"
        panel.message = "Saves a full-size copy. Your original stays as it was."
        Task {
            savePanelOpen = true
            let response: NSApplication.ModalResponse
            if let window = NSApp.mainWindow {
                response = await panel.beginSheetModal(for: window)
            } else {
                response = await panel.begin()
            }
            savePanelOpen = false
            guard response == .OK, let url = panel.url else { return }
            isExporting = true
            defer { isExporting = false }
            do {
                let data = try await model.exportJPEG()
                try data.write(to: url, options: .atomic)
                exportFailure = nil
            } catch {
                exportFailure = "Couldn't export the photo. \(error.localizedDescription)"
            }
        }
    }
    #endif

    // MARK: Zoom

    /// Zooms around the middle of the picture, for the View menu.
    func zoom(_ model: DepthLensModel, by factor: Double) {
        let view = model.view
        let side = view.width / factor
        model.setView(CGRect(x: view.midX - side / 2, y: view.midY - side / 2, width: side, height: side), commit: true)
    }

    // MARK: Films

    func choose(_ choice: FilmChoice, model: DepthLensModel) {
        switch choice {
        case .asShot:
            editingMyFilmID = nil
            model.setFilm(nil)
        case let .preset(preset):
            editingMyFilmID = nil
            model.setFilm(preset)
        case let .mine(film):
            guard let base = film.base else { return }
            editingMyFilmID = film.id
            model.setFilm(base, effects: film.effects)
        }
    }

    func stepFilm(by offset: Int, model: DepthLensModel) {
        let choices = model.filmChoices(myFilms: myFilms)
        let current = model.currentFilmChoiceID(myFilms: myFilms)
        let index = choices.firstIndex { $0.id == current } ?? 0
        choose(choices[(index + offset % choices.count + choices.count) % choices.count], model: model)
    }

    /// The My film whose sliders have been moved since it was chosen, if any.
    func editedMyFilm(_ model: DepthLensModel) -> MyFilm? {
        guard let id = editingMyFilmID, let film = myFilms.first(where: { $0.id == id }),
              film.baseID == model.film?.id, film.effects != model.currentFilmEffects else { return nil }
        return film
    }

    /// Saves the film in use, with its effects as they are now, as a new My film.
    func saveMyFilm(named name: String, model: DepthLensModel) {
        guard let base = model.film else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let film = MyFilm(id: UUID().uuidString, name: trimmed.isEmpty ? "My \(base.name)" : trimmed,
                          baseID: base.id, effects: model.currentFilmEffects)
        myFilms.insert(film, at: 0)
        editingMyFilmID = film.id
        MyFilm.save(myFilms)
    }

    /// Saves the effects as they are now into the My film being edited.
    func updateMyFilm(_ film: MyFilm, model: DepthLensModel) {
        guard let index = myFilms.firstIndex(where: { $0.id == film.id }) else { return }
        myFilms[index].effects = model.currentFilmEffects
        MyFilm.save(myFilms)
    }

    func rename(_ film: MyFilm, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = myFilms.firstIndex(where: { $0.id == film.id }) else { return }
        myFilms[index].name = trimmed
        MyFilm.save(myFilms)
    }

    func delete(_ film: MyFilm) {
        myFilms.removeAll { $0.id == film.id }
        if editingMyFilmID == film.id { editingMyFilmID = nil }
        MyFilm.save(myFilms)
    }
}

/// A film of your own: a preset's colour with your own grain, glow and corners.
struct MyFilm: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    /// The preset whose colour it uses.
    var baseID: String
    var effects: FilmEffects

    var base: FilmPreset? { FilmPresets.preset(id: baseID) }

    private static let key = "myFilms"

    static func load() -> [MyFilm] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let films = try? JSONDecoder().decode([MyFilm].self, from: data) else { return [] }
        return films.filter { $0.base != nil }
    }

    static func save(_ films: [MyFilm]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(films), forKey: key)
    }
}

// MARK: - Choices

/// A lens in the Lens grid: a named look, or a lens favourited or picked from the catalogue.
enum LensChoice: Identifiable {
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

    /// The flower-and-lights sample rendered through it, bundled with the app.
    var thumbnailName: String {
        switch self {
        case let .look(look): look.thumbnailName
        case let .lens(lens): "lens-\(lens.id).jpg"
        }
    }
}

/// A film in the Film grid: the photo as the camera made it, a preset, or one of your own.
enum FilmChoice: Identifiable {
    case asShot
    case preset(FilmPreset)
    case mine(MyFilm)

    var id: String {
        switch self {
        case .asShot: "iphone"
        case let .preset(preset): preset.id
        case let .mine(film): "mine:" + film.id
        }
    }

    var title: String {
        switch self {
        case .asShot: "As shot"
        case let .preset(preset): preset.name
        case let .mine(film): film.name
        }
    }

    /// The key of the photo's preview through it. A My film shows its colour's preview.
    var previewKey: String {
        switch self {
        case .asShot: "iphone"
        case let .preset(preset): preset.id
        case let .mine(film): film.baseID
        }
    }

    var favoriteKey: String? {
        if case let .preset(preset) = self { return DepthLensModel.favoriteKey(film: preset) }
        return nil
    }

    var isMine: Bool {
        if case .mine = self { return true }
        return false
    }
}

extension DepthLensModel {
    /// Favourites first, newest first, then the rest of the looks. A lens picked from the
    /// catalogue sits up front while it's in use.
    var lensChoices: [LensChoice] {
        var choices: [LensChoice] = favorites.compactMap { key in
            if let look = LensLooks.all.first(where: { Self.favoriteKey(look: $0) == key }) { return .look(look) }
            if key.hasPrefix("lens:"), let lens = LensCatalog.lens(id: String(key.dropFirst(5))) { return .lens(lens) }
            return nil
        }
        choices += LensLooks.all.filter { !isFavorite(Self.favoriteKey(look: $0)) }.map { .look($0) }
        if look == nil, let lens, !choices.contains(where: { $0.id == Self.favoriteKey(lens: lens) }) {
            choices.insert(.lens(lens), at: 0)
        }
        return choices
    }

    /// The choice in use: its look, or the lens when it came from the catalogue.
    var currentLensChoiceID: String? {
        if let look { return Self.favoriteKey(look: look) }
        return lens.map { Self.favoriteKey(lens: $0) }
    }

    var lensTitle: String { look?.name ?? lens?.name ?? "Lens" }

    func choose(_ choice: LensChoice) {
        switch choice {
        case let .look(look): setLook(look)
        case let .lens(lens): setLens(lens)
        }
    }

    /// A catalogue lens's favourite key: its look's when it is one, so it isn't in the grid twice.
    func favoriteKey(for lens: LensSpec) -> String {
        LensLooks.look(for: lens, control: 0).map { Self.favoriteKey(look: $0) } ?? Self.favoriteKey(lens: lens)
    }

    /// The photo as shot, your own films, favourites, then the featured films, with a film picked
    /// from the catalogue up front.
    func filmChoices(myFilms: [MyFilm]) -> [FilmChoice] {
        let favoriteFilms = favorites.compactMap { key in FilmPresets.all.first { Self.favoriteKey(film: $0) == key } }
        var rest = FilmPresets.featured.filter { !isFavorite(Self.favoriteKey(film: $0)) }
        if let film, !favoriteFilms.contains(film), !rest.contains(film) { rest.insert(film, at: 0) }
        return [.asShot] + myFilms.map { .mine($0) } + (favoriteFilms + rest).map { .preset($0) }
    }

    /// The My film in use: the film and effects match one exactly.
    func activeMyFilm(in myFilms: [MyFilm]) -> MyFilm? {
        guard let film, filmEffects != nil else { return nil }
        return myFilms.first { $0.baseID == film.id && $0.effects == currentFilmEffects }
    }

    func currentFilmChoiceID(myFilms: [MyFilm]) -> String {
        if let mine = activeMyFilm(in: myFilms) { return FilmChoice.mine(mine).id }
        return film.map { FilmChoice.preset($0).id } ?? FilmChoice.asShot.id
    }

    func filmTitle(myFilms: [MyFilm]) -> String {
        if let mine = activeMyFilm(in: myFilms) { return mine.name }
        guard let film else { return "As shot" }
        return filmEffects == nil ? film.name : "\(film.name), edited"
    }

    /// Strength blends the film's colour and effects in, so it does nothing for As shot, or for
    /// Natural without effects.
    var filmIsActive: Bool {
        guard let film else { return false }
        return film.id != FilmPresets.natural.id || currentFilmEffects != .none
    }

    /// The lens's stops from wide open to its narrowest.
    var apertureStops: [Double] { (lens?.blurStops ?? []).reversed() }

    var apertureIndex: Int {
        apertureStops.firstIndex { abs(log($0 / aperture)) < 0.02 } ?? 0
    }

    func setApertureStep(_ index: Int) {
        let stops = apertureStops
        guard let lens, stops.indices.contains(index), stops[index] != aperture else { return }
        setBlur(lens.blur(forAperture: stops[index]))
    }

    func stepAperture(by offset: Int) {
        setApertureStep(min(max(apertureIndex + offset, 0), apertureStops.count - 1))
    }

    func stepLook(by offset: Int) {
        let choices = lensChoices
        guard !choices.isEmpty else { return }
        let index = choices.firstIndex { $0.id == currentLensChoiceID } ?? 0
        choose(choices[(index + offset % choices.count + choices.count) % choices.count])
    }

}

// MARK: - Pictures and files

/// The lens samples and the welcome picture bundled with the app, each loaded once.
@MainActor
enum BundledImage {
    private static var cache: [String: CGImage] = [:]

    static func named(_ name: String) -> CGImage? {
        if let image = cache[name] { return image }
        guard let url = Bundle.main.url(forResource: name, withExtension: nil),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        cache[name] = image
        return image
    }
}

/// The RAW file of a library photo (ProRAW, or the RAW of a RAW+JPEG pair).
struct LibraryRawFile: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .rawImage) { LibraryRawFile(data: $0) }
    }
}

/// The photo as it looks now, rendered full size when it's shared.
struct SharedPhoto: Transferable {
    let make: @Sendable () async throws -> Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .jpeg) { item in try await item.make() }
            .suggestedFileName("Depth Lens")
    }
}
