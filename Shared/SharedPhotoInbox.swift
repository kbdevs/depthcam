import Foundation

/// Photos shared to Depth Lens from another app's share sheet.
///
/// The share extension copies the photo into the app group's container and opens the app with
/// `openURL`; the app then takes the newest photo from there. If the extension can't open the
/// app, the photo waits until the app next becomes active.
enum SharedPhotoInbox {
    /// The link the share extension opens. It carries no data, only "look in the inbox".
    static let openURL = URL(string: "depthlens://shared")!

    static func isOpenURL(_ url: URL) -> Bool {
        url.scheme == openURL.scheme && url.host() == openURL.host()
    }

    /// The inbox, or nil if the app group isn't set up. Both Info.plists name the group in
    /// `DepthLensAppGroup`.
    static var folder: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "DepthLensAppGroup") as? String,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { return nil }
        return container.appending(path: "Library/Caches/Shared photos", directoryHint: .isDirectory)
    }

    // MARK: - Share extension

    /// Adds a copy of a shared photo file.
    static func add(copyOf file: URL) throws {
        try add(pathExtension: file.pathExtension) { try FileManager.default.copyItem(at: file, to: $0) }
    }

    /// Adds a shared photo that came as data rather than a file.
    static func add(_ data: Data, pathExtension: String) throws {
        try add(pathExtension: pathExtension) { try data.write(to: $0) }
    }

    /// Writes under a hidden name first, so the app never reads half a photo, then names the
    /// file by time so the newest sorts last.
    private static func add(pathExtension: String, write: (URL) throws -> Void) throws {
        guard let folder else { throw CocoaError(.fileNoSuchFile) }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let suffix = pathExtension.isEmpty ? "" : "." + pathExtension
        let id = UUID().uuidString
        let partial = folder.appending(path: ".partial-\(id)\(suffix)")
        try write(partial)
        let millis = Int64(Date().timeIntervalSince1970 * 1000)
        try fileManager.moveItem(at: partial, to: folder.appending(path: "\(millis)-\(id)\(suffix)"))
    }

    // MARK: - App

    /// Takes the newest shared photo out of the inbox and deletes any older ones. With `maxAge`,
    /// a photo shared longer ago than that is deleted instead of returned.
    static func takeNewest(maxAge: TimeInterval? = nil) -> Data? {
        guard let folder else { return nil }
        let fileManager = FileManager.default
        let names = ((try? fileManager.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? [])
            .filter { !$0.hasPrefix(".") }
            .sorted()
        guard let newest = names.last else { return nil }
        for name in names.dropLast() {
            try? fileManager.removeItem(at: folder.appending(path: name))
        }
        // Claim the file before reading it, so the photo opens once even if two calls race.
        let claimed = folder.appending(path: ".taken-" + UUID().uuidString)
        guard (try? fileManager.moveItem(at: folder.appending(path: newest), to: claimed)) != nil else { return nil }
        defer { try? fileManager.removeItem(at: claimed) }
        if let maxAge, let millis = Double(newest.prefix { $0.isNumber }),
           Date().timeIntervalSince1970 - millis / 1000 > maxAge {
            return nil
        }
        return try? Data(contentsOf: claimed)
    }
}
