#if DEBUG
import AppKit
import SwiftUI

/// Walks the window through a few states for checking the layout. Launch a Debug build with
/// DEPTHLENS_SNAPSHOT=<name>. Each state is saved as <name>-<step>.png in the app's temporary
/// folder (inside its sandbox container), then the app quits.
///
/// With DEPTHLENS_SNAPSHOT_HANDSHAKE set, it instead writes <name>-<step>.ready holding the window
/// number and waits for <name>-<step>.done, so `screencapture -l` can take the real window,
/// including the glass the app can't draw into a picture itself.
enum MacSnapshot {
    @MainActor
    static func runIfRequested(model: DepthLensModel, editor: MacEditorState) async {
        let environment = ProcessInfo.processInfo.environment
        let folder = FileManager.default.temporaryDirectory
        // DEPTHLENS_CHECK_OPENED=<name>: launched with a photo, as Finder's Open With does. Notes what
        // opened in <name>.txt, then quits.
        if let name = environment["DEPTHLENS_CHECK_OPENED"] {
            // Its own task, so the window rebuilding can't cut the wait short.
            Task { @MainActor in
                var cancelledEarly = false
                for _ in 0..<900 {
                    if model.phase == .ready || model.phase.detail != nil { break }
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { cancelledEarly = true; break }
                }
                let photo = model.photo.map { "\($0.image.width)x\($0.image.height)" } ?? "none"
                let windows = NSApp.windows.filter { $0.isVisible && !$0.isSheet }.map(\.title)
                let note = "file=\(editor.fileName ?? "none") phase=\(model.phase.title) photo=\(photo) "
                    + "rendered=\(model.result != nil) windows=\(windows) cancelled=\(cancelledEarly)\n"
                try? note.write(to: folder.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            }
            return
        }
        guard let name = environment["DEPTHLENS_SNAPSHOT"] else { return }
        let handshake = environment["DEPTHLENS_SNAPSHOT_HANDSHAKE"] != nil

        func mainWindow() -> NSWindow? {
            NSApp.windows.first { $0.isVisible && !$0.isSheet && $0.title == "Depth Lens" }
        }
        func capture(_ step: String, window: NSWindow? = nil) async {
            guard let window = window ?? mainWindow() else { return }
            if handshake {
                let ready = folder.appendingPathComponent("\(name)-\(step).ready")
                let done = folder.appendingPathComponent("\(name)-\(step).done")
                try? "\(window.windowNumber)".write(to: ready, atomically: true, encoding: .utf8)
                for _ in 0..<300 where !FileManager.default.fileExists(atPath: done.path) {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                return
            }
            guard let view = window.contentView?.superview ?? window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name)-\(step).png"))
        }
        func settle(_ seconds: Double = 0.8) async {
            // Wait for the depth map, the render and the film previews, then for animations.
            for _ in 0..<900 {
                if model.phase == .ready || model.phase.detail != nil, !model.filmPreviews.isEmpty { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .seconds(seconds))
        }

        try? await Task.sleep(for: .seconds(1))
        // Tall enough to show the whole settings column, as far as the screen allows.
        if let window = mainWindow(), let screen = window.screen {
            let visible = screen.visibleFrame
            let height = min(visible.height, 1240)
            window.setFrame(NSRect(x: visible.minX + 20, y: visible.maxY - height, width: min(visible.width - 40, 1320), height: height),
                            display: true)
        }
        await capture("1-welcome")
        editor.openExample(model)
        await settle(1.2)
        await capture("2-editor")
        if let film = FilmPresets.featured.first(where: { $0.id != FilmPresets.natural.id }) {
            editor.choose(.preset(film), model: model)
        }
        model.stepAperture(by: 3)
        await settle()
        // Fine-tune the film: more grain and a red glow around the lights.
        var effects = model.currentFilmEffects
        effects.grain = 0.6
        effects.halation = 0.7
        model.setFilmEffects(effects, commit: true)
        await settle()
        await capture("3-film")
        if let soft = LensLooks.all.first(where: { $0.lens?.control != nil }) {
            model.setLook(soft)
        }
        editor.zoom(model, by: 2)
        await settle()
        await capture("4-zoomed")
        editor.lensCatalogueOpen = true
        try? await Task.sleep(for: .seconds(1.2))
        if let sheet = NSApp.windows.first(where: { $0.isSheet && $0.isVisible }) {
            await capture("5-lenses", window: sheet)
        }
        editor.lensCatalogueOpen = false
        try? await Task.sleep(for: .milliseconds(500))
        NSApp.terminate(nil)
    }
}
#endif
