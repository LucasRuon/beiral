import AppKit
import SwiftUI

/// Baskets: floating Clipboard panels that keep files handy. Existing files stay in place (the Basket stores only
/// the path); items created during a drag (links, text, screenshots) get a folder owned by the Basket.
@MainActor
final class PocketStore: ObservableObject {
    static let shared = PocketStore(directory: TrayStore.supportDirectory.deletingLastPathComponent()
        .appendingPathComponent("Pockets", isDirectory: true))

    struct Pocket: Codable, Identifiable, Equatable {
        var id = UUID()
        var paths: [String] = []
        var minimized = false
        /// Top-left corner of the window, in screen coordinates.
        var x: Double = 0
        var y: Double = 0
        var urls: [URL] { paths.map { URL(fileURLWithPath: $0) } }
    }

    static let limit = 6

    @Published private(set) var pockets: [Pocket] = []
    let directory: URL
    private var index: URL { directory.appendingPathComponent("pockets.json") }

    init(directory: URL) {
        self.directory = directory
        pockets = (try? JSONDecoder().decode([Pocket].self, from: Data(contentsOf: index))) ?? []
    }

    var minimized: [Pocket] { pockets.filter { $0.minimized && !$0.paths.isEmpty } }
    var filled: [Pocket] { pockets.filter { !$0.paths.isEmpty } }
    subscript(id: UUID) -> Pocket? { pockets.first { $0.id == id } }
    func folder(of id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }

    /// An empty Basket; created on disk only when it receives something.
    func create(at corner: CGPoint) -> UUID {
        let p = Pocket(x: corner.x, y: corner.y)
        pockets.append(p)
        return p.id
    }

    /// A file in a temporary system location (screenshot thumbnail, another app's attachment) disappears on its own, so
    /// the Basket needs a copy.
    nonisolated static func isTemporary(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return path.contains("/TemporaryItems/") || path.hasPrefix("/private/var/folders/") && path.contains("/T/")
            || path.hasPrefix("/var/folders/") && path.contains("/T/")
    }

    func add(_ urls: [URL], to id: UUID, isTemporary: (URL) -> Bool = PocketStore.isTemporary) {
        guard let i = pockets.firstIndex(where: { $0.id == id }) else { return }
        for url in urls {
            guard let file = keep(url, in: id, isTemporary: isTemporary) else { continue }
            if !pockets[i].paths.contains(file.path) { pockets[i].paths.append(file.path) }
        }
        save()
    }

    /// Where the Basket can use the file: its current location, or a copy in its own folder if temporary or owned by
    /// another Basket (closing that Basket would remove the file).
    func keep(_ url: URL, in id: UUID, isTemporary: (URL) -> Bool = PocketStore.isTemporary) -> URL? {
        let own = folder(of: id).standardizedFileURL.path + "/"
        let elsewhere = directory.standardizedFileURL.path + "/"
        let file = url.standardizedFileURL
        guard !file.path.hasPrefix(own), file.path.hasPrefix(elsewhere) || isTemporary(file) else { return file }
        // Bypasses the Shelf copy queue: waiting for a large video there would stall the app. On the same disk, the copy
        // is an immediate APFS clone.
        try? FileManager.default.createDirectory(at: folder(of: id), withIntermediateDirectories: true)
        let copy = TrayStore.freeURL(for: file.lastPathComponent, in: folder(of: id))
        return TrayStore.copy(file, to: copy) ? copy : nil
    }

    /// Copies made only for conversion (in the Basket folder, outside the list) go to the Trash: a dragged screenshot
    /// may not exist anywhere else.
    func discard(_ paths: [String], in id: UUID) {
        let own = folder(of: id).standardizedFileURL.path + "/"
        let listed = Set((self[id]?.urls ?? []).map(\.standardizedFileURL.path))
        for path in paths {
            let file = URL(fileURLWithPath: path).standardizedFileURL
            if file.path.hasPrefix(own), !listed.contains(file.path) {
                try? FileManager.default.trashItem(at: file, resultingItemURL: nil)
            }
        }
    }

    /// Folders of Baskets that were never saved (the app quit with the conversion card open).
    func sweep() {
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in folders {
            guard let id = UUID(uuidString: name), self[id] == nil else { continue }
            try? FileManager.default.trashItem(at: folder(of: id), resultingItemURL: nil)
        }
    }

    /// Removes items from the Basket. External files stay intact; files it created go to the Trash.
    func remove(_ paths: [String], from id: UUID) {
        guard let i = pockets.firstIndex(where: { $0.id == id }) else { return }
        let own = folder(of: id).standardizedFileURL.path + "/"
        for path in paths where path.hasPrefix(own) {
            try? FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
        }
        pockets[i].paths.removeAll { paths.contains($0) }
        if pockets[i].paths.isEmpty { close(id) } else { save() }
    }

    func close(_ id: UUID) {
        let folder = folder(of: id)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        if left.isEmpty { try? FileManager.default.removeItem(at: folder) }
        else { try? FileManager.default.trashItem(at: folder, resultingItemURL: nil) }
        pockets.removeAll { $0.id == id }
        save()
    }

    func closeAll() { for p in pockets { close(p.id) } }

    func setMinimized(_ on: Bool, _ id: UUID) {
        guard let i = pockets.firstIndex(where: { $0.id == id }), pockets[i].minimized != on else { return }
        pockets[i].minimized = on
        save()
    }

    func move(_ id: UUID, to corner: CGPoint) {
        guard let i = pockets.firstIndex(where: { $0.id == id }) else { return }
        pockets[i].x = corner.x
        pockets[i].y = corner.y
        save()
    }

    /// Moved or deleted files leave the list. If their folder is also missing (disconnected disk), they stay: they
    /// return when the disk does.
    func prune() {
        for p in pockets {
            let gone = p.paths.filter {
                !FileManager.default.fileExists(atPath: $0)
                    && FileManager.default.fileExists(atPath: ($0 as NSString).deletingLastPathComponent)
            }
            if !gone.isEmpty { remove(gone, from: p.id) }
        }
    }

    private func save() {
        let filled = self.filled
        if filled.isEmpty {
            try? FileManager.default.removeItem(at: index)
        } else if let data = try? JSONEncoder().encode(filled) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: index, options: .atomic)
        }
    }
}
