import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Files stored in the Shelf. Each file is copied to the app's support folder, so the original is never moved or
/// deleted.
@MainActor
final class TrayStore: ObservableObject {
    static let shared = TrayStore()

    struct Item: Identifiable, Equatable {
        let url: URL
        var id: String { url.path }
        var name: String { url.lastPathComponent }
        var type: UTType? { UTType(filenameExtension: url.pathExtension) }
    }

    /// A Shelf tile: a file or a stack of files.
    struct Entry: Identifiable, Equatable {
        let items: [Item]
        let pinned: Bool
        var id: String { items[0].id }
        var isStack: Bool { items.count > 1 }
    }

    /// The last removed items, for "Restore": their Trash locations and former index entries.
    private struct Removed {
        let batch: [(name: String, trashed: URL)]
        let index: TrayIndex
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var entries: [Entry] = []
    @Published private(set) var canRestore = false
    private var index = TrayIndex()
    private var lastRemoved: Removed? { didSet { canRestore = lastRemoved != nil } }
    /// A drag that started here must not create copies when dropped back.
    static var isDraggingOut = false
    /// Selection for batch actions (AirDrop, Convert). Empty = all.
    @Published var selection: Set<String> = []

    nonisolated static let supportDirectory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = base.appendingPathComponent("Beiral/Tray", isDirectory: true)
        // As in widgets: with BEIRAL_DEBUG=1, `BEIRAL_DATA_DIR` overrides the folder for testing without touching real
        // data.
        let env = ProcessInfo.processInfo.environment
        if env["BEIRAL_DEBUG"] != nil, let p = env["BEIRAL_DATA_DIR"] { dir = URL(fileURLWithPath: p, isDirectory: true).appendingPathComponent("Tray", isDirectory: true) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    let directory: URL
    private let trash: (URL) -> URL?
    private var indexFile: URL { directory.appendingPathComponent(".tray.json") }

    init(directory: URL = TrayStore.supportDirectory, trash: @escaping (URL) -> URL? = TrayStore.moveToTrash) {
        self.directory = directory
        self.trash = trash
        index = (try? JSONDecoder().decode(TrayIndex.self, from: Data(contentsOf: indexFile))) ?? TrayIndex()
        // Unfinished file promises (the app quit midway) go to the Trash rather than disappearing.
        let staging = directory.appendingPathComponent(FilePromises.staging, isDirectory: true)
        if FileManager.default.fileExists(atPath: staging.path) { _ = trash(staging) }
        // Interrupted copy (quit midway): the original stays in place. Delete the copy rather than trashing it, where it
        // would sit hidden and take up space.
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(Self.copying, isDirectory: true))
        reload()
    }

    nonisolated static func moveToTrash(_ url: URL) -> URL? {
        var result: NSURL?
        do { try FileManager.default.trashItem(at: url, resultingItemURL: &result) }
        catch {
            NSLog("Beiral Shelf: couldn’t move to the Trash: \(error.localizedDescription)")
            return nil
        }
        return result as URL?
    }

    func reload() {
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .creationDateKey]
        let listing = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys,
                                                                    options: [.skipsHiddenFiles])
        items = Self.newestFirst(listing ?? []).map(Item.init)
        // Without a directory listing, missing files cannot be identified: leave the index unchanged.
        if listing != nil {
            var pruned = index
            pruned.prune(keeping: Set(items.map(\.name)))
            if pruned != index { index = pruned; save() }
        }
        refreshEntries()
        selection = selection.filter { id in items.contains { $0.id == id } }
    }

    private func refreshEntries() {
        let byName = Dictionary(items.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        entries = index.groups(items.map(\.name)).map { group in
            Entry(items: group.compactMap { byName[$0] }, pinned: group.contains(where: index.pinned.contains))
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(index) else { return }
        do { try data.write(to: indexFile, options: .atomic) }
        catch { NSLog("Beiral Shelf: couldn’t write the index: \(error.localizedDescription)") }
    }

    /// Update pinned items or stacks and save.
    private func edit(_ change: (inout TrayIndex) -> Void) {
        change(&index)
        save()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { refreshEntries() }
    }

    func togglePin(_ entry: Entry) {
        let names = entry.items.map(\.name)
        edit { if entry.pinned { $0.pinned.subtract(names) } else { $0.pinned.formUnion(names) } }
    }

    func split(_ entry: Entry) {
        edit { $0.unstack(Set(entry.items.map(\.name))) }
    }

    /// Stack selected items in display order.
    func stackSelection() {
        let names = items.filter { selection.contains($0.id) }.map(\.name)
        edit { $0.stack(names) }
    }

    func stack(_ urls: [URL]) {
        let names = urls.map(\.lastPathComponent)
        edit { $0.stack(names) }
        reload()
    }

    /// Most recently saved first. The creation date comes from the original (preserved by copying): use it only as a
    /// fallback.
    nonisolated static func newestFirst(_ urls: [URL]) -> [URL] {
        func added(_ u: URL) -> Date {
            let v = try? u.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
            return v?.addedToDirectoryDate ?? v?.creationDate ?? .distantPast
        }
        return urls.map { ($0, added($0)) }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// Copy without leaving partial files on the Shelf. Call only within `copyQueue`.
    @discardableResult
    nonisolated static func copy(_ src: URL, to dst: URL) -> Bool {
        do { try FileManager.default.copyItem(at: src, to: dst); return true }
        catch {
            // Disk full during a copy: remove the partial file. If the name is already taken (a conversion just wrote there),
            // the file belongs to something else and stays.
            if (error as? CocoaError)?.code != .fileWriteFileExists { try? FileManager.default.removeItem(at: dst) }
            NSLog("Beiral Shelf: couldn’t copy \(src.path): \(error.localizedDescription)")
            return false
        }
    }

    nonisolated static let copying = ".copying"

    /// Copy into a hidden folder, then move to the Shelf only when complete: quitting midway cannot leave a partial
    /// file that looks complete. Call only within `copyQueue`.
    nonisolated static func copyWhole(_ src: URL, into directory: URL) -> URL? {
        let fm = FileManager.default
        let staging = directory.appendingPathComponent(copying, isDirectory: true)
        let work = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            try? fm.removeItem(at: work)
            if (try? fm.contentsOfDirectory(atPath: staging.path))?.isEmpty == true { try? fm.removeItem(at: staging) }
        }
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        let partial = work.appendingPathComponent(src.lastPathComponent)
        guard copy(src, to: partial) else { return nil }
        let dst = freeURL(for: src.lastPathComponent, in: directory)
        do { try fm.moveItem(at: partial, to: dst) } catch {
            NSLog("Beiral Shelf: couldn’t keep \(src.path): \(error.localizedDescription)")
            return nil
        }
        return dst
    }

    /// Copy on a serial background queue: copying a multi-GB video must not freeze the app or the notch.
    nonisolated static let copyQueue = DispatchQueue(label: "beiral.tray.copy", qos: .userInitiated)

    /// Write a new file with an available name in `directory`; return `nil` on failure.
    nonisolated static func place(_ name: String, in directory: URL, _ write: (URL) -> Bool) -> URL? {
        copyQueue.sync {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let dst = freeURL(for: name, in: directory)
            return write(dst) ? dst : nil
        }
    }

    /// Available name in the folder ("foto.png" → "foto 2.png"). Call only within `copyQueue` or in an exclusive
    /// folder.
    nonisolated static func freeURL(for name: String, in directory: URL) -> URL {
        var url = directory.appendingPathComponent(name)
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }

    /// Copy files (or folders) to the Shelf in the background and reload the list when done. With `stack`, newly added
    /// items form a stack.
    func add(_ urls: [URL], stack: Bool = false, completion: ((Int) -> Void)? = nil) {
        let directory = self.directory
        Self.copyQueue.async {
            var copied = 0
            var new: [URL] = []
            for original in urls {
                // For a Finder alias, save the original rather than the alias.
                let src = Self.resolvingAlias(original)
                // Already on the Shelf: count it as saved.
                if src.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL { copied += 1; continue }
                let access = src.startAccessingSecurityScopedResource()
                defer { if access { src.stopAccessingSecurityScopedResource() } }
                if let dst = Self.copyWhole(src, into: directory) { copied += 1; new.append(dst) }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    if stack { self.stack(new) }
                    self.reload()
                }
                completion?(copied)
            } }
        }
    }

    nonisolated static func resolvingAlias(_ url: URL) -> URL {
        guard (try? url.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile == true,
              let target = try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting]),
              FileManager.default.fileExists(atPath: target.path) else { return url }
        return target
    }

    /// Accept dropped files, promised files (screenshot thumbnails), links, and text.
    func add(providers: [NSItemProvider]) {
        guard !Self.isDraggingOut else { return }
        if Preferences.hapticOnOpen { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
        // Multiple files dropped together form a stack.
        let files = TrayDrop.files(on: NSPasteboard(name: .drag))
        if files.count > 1 { return add(files, stack: true) }
        TrayDrop.receive(providers, into: directory, promised: { [weak self] in self?.stack($0) }) { [weak self] url, made in
            guard let self else { return }
            if made {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { self.reload() }
                VideoDownloader.shared.offer(droppedLink: url)
            } else { self.add([url]) }
        }
    }

    /// A photo or scan from an iPhone or iPad. Return `true` immediately when there is something to save; writing
    /// continues off the main thread.
    func importCaptured(from pasteboard: NSPasteboard) -> Bool {
        guard let captured = TrayDrop.captured(on: pasteboard) else { return false }
        let directory = self.directory
        Task {
            if await Task.detached(operation: { TrayDrop.write(captured: captured, into: directory) }).value == nil {
                CaptureNotice.error(String(localized: "Couldn’t save what came from the iPhone."))
            }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { reload() }
            NotchManager.current?.endTyping()
        }
        return true
    }

    /// Item being renamed in the Clipboard panel and the warning for an invalid name.
    @Published var renaming: String?
    @Published private(set) var renameError: String?

    func startRenaming(_ item: Item) {
        renameError = nil
        renaming = item.id
    }

    func rename(_ item: Item, to name: String) {
        guard renaming == item.id else { return }
        do {
            let url = try Archive.rename(item.url, to: name)
            index.rename(item.name, to: url.lastPathComponent)
            save()
            if selection.remove(item.id) != nil { selection.insert(url.path) }
            renaming = nil
            renameError = nil
            reload()
        } catch {
            renameError = error.localizedDescription
        }
    }

    func cancelRenaming() {
        renaming = nil
        renameError = nil
    }

    func remove(_ item: Item) { remove([item]) }

    /// Remove everything that is not pinned.
    func clear() { remove(entries.filter { !$0.pinned }.flatMap(\.items)) }

    /// Move to the Trash and keep the path for restoring it.
    func remove(_ gone: [Item]) {
        let before = index
        let batch = gone.compactMap { item in trash(item.url).map { (name: item.name, trashed: $0) } }
        // Reload even if nothing was removed: the file may already have been removed externally.
        if !batch.isEmpty { lastRemoved = Removed(batch: batch, index: before) }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { reload() }
    }

    /// Restore the last removed batch, including pins and stacks. Skip anything no longer in the Trash.
    func restoreLastRemoved() {
        guard let removed = lastRemoved else { return }
        lastRemoved = nil
        var renamed: [String: String] = [:]
        // Oldest to newest: the last item restored appears first, as before.
        for (name, trashed) in removed.batch.reversed() {
            // Bypass the copy queue: waiting for a large video would freeze the app. `moveItem` does not overwrite.
            let dst = Self.freeURL(for: name, in: directory)
            if (try? FileManager.default.moveItem(at: trashed, to: dst)) != nil { renamed[name] = dst.lastPathComponent }
        }
        for name in renamed.keys where removed.index.pinned.contains(name) { index.pinned.insert(renamed[name]!) }
        for stack in removed.index.stacks where stack.contains(where: { renamed[$0] != nil }) {
            // Items that stayed on the Shelf rejoin the restored items.
            let present = Set(items.map(\.name))
            index.stack(stack.compactMap { renamed[$0] ?? (present.contains($0) ? $0 : nil) })
        }
        save()
        selection = []
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { reload() }
    }

    /// Drag contents: the dragged tile, or all selected items if the tile is selected.
    func dragItems(for entry: Entry) -> [Item] {
        entry.items.allSatisfy { selection.contains($0.id) } ? items.filter { selection.contains($0.id) } : entry.items
    }

    /// Batch action targets: selected items, or all items when nothing is selected.
    var targets: [Item] {
        selection.isEmpty ? items : items.filter { selection.contains($0.id) }
    }

    func toggle(_ item: Item) {
        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
    }

    func airDrop(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSSharingService(named: .sendViaAirDrop)?.perform(withItems: urls)
    }
}
