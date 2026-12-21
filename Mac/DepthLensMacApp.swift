import AppKit
import SwiftUI

/// Depth Lens for the Mac: one window with the settings in a column on the left and the photo on
/// the right. The depth model, lenses, films and renderer are the iPhone app's own.
@main
struct DepthLensMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    @StateObject private var model = DepthLensModel()
    @StateObject private var editor = MacEditorState()

    var body: some Scene {
        Window("Depth Lens", id: "editor") {
            MacEditorView(model: model, editor: editor)
                .onAppear {
                    appDelegate.openFile = { [model, editor] url in editor.openFile(url, model: model) }
                }
        }
        .defaultSize(width: 1320, height: 860)
        .windowResizability(.contentMinSize)
        .commands {
            MacCommands(model: model, editor: editor)
        }
    }
}

/// Opens photos handed over by Finder (Open With, or dropped on the Dock icon), keeps the app dark
/// like a camera's screen, and quits with the window.
@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    /// Set once the window is up. A photo that arrives before that waits in `pending`.
    var openFile: ((URL) -> Void)? {
        didSet {
            guard let openFile, let url = pending.last else { return }
            pending.removeAll()
            openFile(url)
        }
    }

    private var pending: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.last(where: \.isFileURL) else { return }
        if let openFile {
            openFile(url)
        } else {
            pending.append(url)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

/// The menu bar: File for opening, saving and exporting, View for the depth map and zoom, and
/// Lens and Film menus for stepping through the looks with the keyboard.
struct MacCommands: Commands {
    @ObservedObject var model: DepthLensModel
    @ObservedObject var editor: MacEditorState

    /// Shortcuts that could clash with typing are off while a sheet with a search field is up.
    private var canEdit: Bool { model.canEdit && !editor.isPresenting }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open…") { editor.importerOpen = true }
                .keyboardShortcut("o")
            Button("Choose from Photos…") { editor.photosPickerOpen = true }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("Open the Example") { editor.openExample(model) }
        }

        CommandGroup(replacing: .saveItem) {
            Button("Save to Photos") { editor.saveToPhotos(model) }
                .keyboardShortcut("s")
                .disabled(!model.canExport)
            Button("Export…") { editor.export(model) }
                .keyboardShortcut("e")
                .disabled(!model.canExport)
        }

        CommandGroup(before: .toolbar) {
            Button(model.preview == .depth ? "Hide Depth Map" : "Show Depth Map") { model.togglePreview(.depth) }
                .keyboardShortcut("d", modifiers: [.command, .option])
                .disabled(!model.canEdit)
            Toggle("Zoom Like the Real Lens", isOn: Binding(get: { model.matchFieldOfView },
                                                            set: { model.setMatchFieldOfView($0) }))
                .disabled(!model.canEdit)
            Divider()
            Button("Zoom In") { editor.zoom(model, by: 1.5) }
                .keyboardShortcut("=")
                .disabled(!model.canEdit || model.zoom >= model.maxZoom - 0.01)
            Button("Zoom Out") { editor.zoom(model, by: 1 / 1.5) }
                .keyboardShortcut("-")
                .disabled(!model.isZoomed)
            Button("Show the Whole Photo") { model.resetZoom() }
                .keyboardShortcut("0")
                .disabled(!model.isZoomed)
            Divider()
        }

        CommandMenu("Lens") {
            Button("Next Look") { model.stepLook(by: 1) }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(!canEdit)
            Button("Previous Look") { model.stepLook(by: -1) }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(!canEdit)
            Divider()
            Button("Open Up (More Blur)") { model.stepAperture(by: -1) }
                .keyboardShortcut("[")
                .disabled(!canEdit || model.apertureIndex == 0)
            Button("Stop Down (Less Blur)") { model.stepAperture(by: 1) }
                .keyboardShortcut("]")
                .disabled(!canEdit || model.apertureIndex >= model.apertureStops.count - 1)
            Divider()
            Button("All Lenses…") { editor.lensCatalogueOpen = true }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(!model.canEdit)
            Button("About This Lens") { editor.profileOpen = true }
                .keyboardShortcut("i")
                .disabled(model.lens == nil)
        }

        CommandMenu("Film") {
            Button("Next Film") { editor.stepFilm(by: 1, model: model) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(!canEdit || !model.canUseFilm)
            Button("Previous Film") { editor.stepFilm(by: -1, model: model) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(!canEdit || !model.canUseFilm)
            Divider()
            Button("All Films…") { editor.filmCatalogueOpen = true }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(!model.canEdit)
            Button("Save as My Film…") { editor.namingFilm = true }
                .disabled(!canEdit || model.film == nil)
            Button("Reset Grain and Glow") {
                if let film = model.film { model.setFilmEffects(film.effects, commit: true) }
            }
            .disabled(!canEdit || model.filmEffects == nil)
            Button("Credits and Licences") { editor.creditsOpen = true }
        }

        CommandGroup(replacing: .help) {
            Button("How Depth Lens Works") { editor.helpOpen = true }
                .keyboardShortcut("/", modifiers: [.command, .shift])
        }
    }
}
