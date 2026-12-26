import Foundation

/// "Beiral" in print dialogs' PDF menu: a shortcut to the app in `~/Library/PDF Services` sends the printed PDF to
/// the Shelf.
struct PDFService {
    enum State: Equatable { case notInstalled, installed, outdated, conflict }

    var folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/PDF Services", isDirectory: true)
    var app = Bundle.main.bundleURL
    var bundleID = Bundle.main.bundleIdentifier
    var link: URL { folder.appendingPathComponent("Beiral") }

    var state: State {
        let fm = FileManager.default
        guard let target = try? fm.destinationOfSymbolicLink(atPath: link.path) else {
            return fm.fileExists(atPath: link.path) ? .conflict : .notInstalled
        }
        let resolved = URL(fileURLWithPath: target, relativeTo: folder).standardizedFileURL
        if resolved.resolvingSymlinksInPath().path == app.resolvingSymlinksInPath().path { return .installed }
        // The target copy was moved or deleted: the broken shortcut belongs to us.
        if !fm.fileExists(atPath: resolved.path), resolved.lastPathComponent == app.lastPathComponent { return .outdated }
        // Another copy of Beiral can be updated; a shortcut to something else stays unchanged.
        return Bundle(url: resolved)?.bundleIdentifier == bundleID && bundleID != nil ? .outdated : .conflict
    }

    struct Conflict: LocalizedError {
        var errorDescription: String? { String(localized: "Something else called “Beiral” is already in PDF Services. It was left as it was.") }
    }

    func install() throws {
        switch state {
        case .installed: return
        case .conflict: throw Conflict()
        case .outdated: try FileManager.default.removeItem(at: link)
        case .notInstalled: break
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: app)
    }

    /// Removes only our own shortcut.
    func remove() throws {
        switch state {
        case .installed, .outdated: try FileManager.default.removeItem(at: link)
        case .conflict: throw Conflict()
        case .notInstalled: break
        }
    }
}
