import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Depth Lens in the share sheet: copies the shared photo for the app, then opens the app with it.
final class ShareViewController: UIViewController {
    private var card: UIHostingController<ShareCard>?
    private var started = false

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        let card = UIHostingController(rootView: ShareCard(state: .working, done: {}))
        card.view.backgroundColor = .clear
        addChild(card)
        card.view.frame = view.bounds
        card.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(card.view)
        card.didMove(toParent: self)
        self.card = card
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Opening the app needs this controller on screen, in the responder chain.
        guard !started else { return }
        started = true
        Task { await importAndOpen() }
    }

    private func importAndOpen() async {
        let attachments = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        guard let photo = attachments.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) else {
            show(.failed)
            return
        }
        do {
            try await Self.store(photo)
        } catch {
            show(.failed)
            return
        }
        if await openApp() {
            extensionContext?.completeRequest(returningItems: nil)
        } else {
            show(.waiting)
        }
    }

    private func show(_ state: ShareCard.Status) {
        card?.rootView = ShareCard(state: state) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
    }

    /// Share extensions have no public way to open their app, but the extension's own
    /// UIApplication can open a link, and it sits at the end of the responder chain.
    private func openApp() async -> Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                return await application.open(SharedPhotoInbox.openURL)
            }
            responder = current.next
        }
        return false
    }

    // MARK: - Import

    /// Copies the photo into the inbox. It keeps the original file when the sharing app offers
    /// one (RAW, or HEIC with its HDR gain map), so film presets can start from unprocessed light.
    private static func store(_ provider: NSItemProvider) async throws {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }.filter { $0.conforms(to: .image) }
        if let best = types.first(where: { $0.conforms(to: .rawImage) })
            // public.heic doesn't conform to public.heif, so check both.
            ?? types.first(where: { $0.conforms(to: .heic) || $0.conforms(to: .heif) })
            ?? types.first {
            if (try? await copyFile(of: provider, type: best)) != nil { return }
            if (try? await copyData(of: provider, type: best)) != nil { return }
        }
        try await copyImage(of: provider)
    }

    private static func copyFile(of provider: NSItemProvider, type: UTType) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                // The file only exists until this handler returns, so copy it here.
                do {
                    guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                    try SharedPhotoInbox.add(copyOf: url)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func copyData(of provider: NSItemProvider, type: UTType) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                do {
                    guard let data else { throw error ?? CocoaError(.fileReadUnknown) }
                    try SharedPhotoInbox.add(data, pathExtension: type.preferredFilenameExtension ?? "")
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// For apps that share only an image object, not a file.
    private static func copyImage(of provider: NSItemProvider) async throws {
        guard provider.canLoadObject(ofClass: UIImage.self) else { throw CocoaError(.fileReadUnknown) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            _ = provider.loadObject(ofClass: UIImage.self) { object, error in
                do {
                    guard let image = object as? UIImage else { throw error ?? CocoaError(.fileReadUnknown) }
                    if let heic = image.heicData() {
                        try SharedPhotoInbox.add(heic, pathExtension: "heic")
                    } else if let jpeg = image.jpegData(compressionQuality: 0.95) {
                        try SharedPhotoInbox.add(jpeg, pathExtension: "jpg")
                    } else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

/// What the share sheet shows while the photo is copied, and if the app can't open.
struct ShareCard: View {
    enum Status { case working, waiting, failed }

    let state: Status
    let done: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: state == .failed ? "exclamationmark.triangle" : "viewfinder")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tint)
            VStack(spacing: 6) {
                Text(title)
                    .font(.headline)
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            if state == .working {
                ProgressView()
            } else {
                Button(action: done) {
                    Text("Done")
                        .font(.headline)
                        .foregroundStyle(.black)
                        .frame(minWidth: 120)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(Color(red: 1.0, green: 0.8, blue: 0.12))
    }

    private var title: String {
        switch state {
        case .working: "Opening in Depth Lens"
        case .waiting: "Your photo is ready"
        case .failed: "Depth Lens couldn't open this photo"
        }
    }

    private var detail: String? {
        switch state {
        case .working: nil
        case .waiting: "Open Depth Lens to edit it."
        case .failed: "Try sharing it again, or choose it from inside the app."
        }
    }
}
