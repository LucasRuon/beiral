import AppKit
import Carbon.HIToolbox
import QuickLookUI
import SwiftUI

/// Keyboard actions in the notch's Shelf area (with the notch open and keyboard focus there after a click).
enum TrayKey: Equatable {
    case quickLook, open, copy, paste, selectAll, delete, restore, clearSelection
    /// Moves the selection; `extend` (⇧) adds to the current selection.
    case move(Int, extend: Bool)

    static func from(keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?) -> TrayKey? {
        let mods = flags.intersection([.command, .control, .option, .shift])
        if mods == .command {
            switch characters?.lowercased() {
            case "c": return .copy
            case "v": return .paste
            case "a": return .selectAll
            case "z": return .restore
            default: return Int(keyCode) == kVK_Delete ? .delete : nil
            }
        }
        guard mods.isEmpty || mods == .shift else { return nil }
        let extend = mods == .shift
        switch Int(keyCode) {
        case kVK_LeftArrow, kVK_UpArrow: return .move(-1, extend: extend)
        case kVK_RightArrow, kVK_DownArrow: return .move(1, extend: extend)
        default: break
        }
        guard !extend else { return nil }
        switch Int(keyCode) {
        case kVK_Space: return .quickLook
        case kVK_Return, kVK_ANSI_KeypadEnter: return .open
        case kVK_Delete, kVK_ForwardDelete: return .delete
        case kVK_Escape: return .clearSelection
        default: return nil
        }
    }

    /// The tile where selection lands after moving `delta` from the current tile (`cursor`).
    static func step(from cursor: Int?, by delta: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let cursor else { return delta > 0 ? 0 : count - 1 }
        return min(max(cursor + delta, 0), count - 1)
    }
}

@MainActor
enum TrayKeyboard {
    /// The current arrow-key position.
    private static var cursor: String?

    /// `true` when the key was handled.
    static func handle(_ event: NSEvent) -> Bool {
        guard let key = TrayKey.from(keyCode: event.keyCode, flags: event.modifierFlags,
                                     characters: event.charactersIgnoringModifiers) else { return false }
        return perform(key, store: .shared)
    }

    static func perform(_ key: TrayKey, store: TrayStore) -> Bool {
        let chosen = store.items.filter { store.selection.contains($0.id) }
        switch key {
        case .quickLook:
            guard !store.items.isEmpty else { return false }
            TrayQuickLook.shared.toggle(store.targets.map(\.url))
        case .open:
            guard !chosen.isEmpty else { return false }
            chosen.forEach { TrayFiles.open($0.url) }
        case .copy:
            guard !chosen.isEmpty else { return false }
            TrayFiles.copy(chosen.map(\.url))
        case .paste:
            if !TrayIntake.add(from: .general, to: store) { NSSound.beep() }
        case .selectAll:
            store.selection = Set(store.items.map(\.id))
        case .delete:
            guard !chosen.isEmpty else { return false }
            store.remove(chosen)
        case .restore:
            guard store.canRestore else { return false }
            store.restoreLastRemoved()
        case .clearSelection:
            guard !store.selection.isEmpty else { return false }
            store.selection = []
        case let .move(delta, extend):
            let current = store.entries.firstIndex { $0.id == cursor }
                ?? store.entries.firstIndex { $0.items.contains { store.selection.contains($0.id) } }
            guard let next = TrayKey.step(from: current, by: delta, count: store.entries.count) else { return false }
            let entry = store.entries[next]
            cursor = entry.id
            let ids = Set(entry.items.map(\.id))
            if extend { store.selection.formUnion(ids) } else { store.selection = ids }
            TrayQuickLook.shared.follow(entry.items.map(\.url))
        }
        return true
    }
}

/// File actions for items in the Shelf.
@MainActor
enum TrayFiles {
    static func open(_ url: URL) {
        if case .link(let link) = TrayContent(url) { NSWorkspace.shared.open(link) } else { NSWorkspace.shared.open(url) }
    }

    /// Text and links are copied as text and links; everything else as files (matching drag contents).
    static func copy(_ urls: [URL], to pasteboard: NSPasteboard = .general) {
        pasteboard.clearForOwnWrite()
        pasteboard.writeObjects(urls.map { TrayContent($0).writer })
    }

    /// Apps that open all the files, with the first file's default app first.
    static func openers(for urls: [URL]) -> [URL] {
        guard let first = urls.first else { return [] }
        var common = NSWorkspace.shared.urlsForApplications(toOpen: first)
        for url in urls.dropFirst() {
            let other = Set(NSWorkspace.shared.urlsForApplications(toOpen: url))
            common.removeAll { !other.contains($0) }
        }
        if let preferred = NSWorkspace.shared.urlForApplication(toOpen: first), let i = common.firstIndex(of: preferred) {
            common.insert(common.remove(at: i), at: 0)
        }
        return Array(common.prefix(12))
    }

    /// Transfers to the chosen folder. Moving removes items from the Shelf; duplicate names get a number. Returns the
    /// number transferred.
    @discardableResult
    nonisolated static func transfer(_ urls: [URL], to folder: URL, move: Bool) -> Int {
        var done = 0
        TrayStore.copyQueue.sync {
            for url in urls {
                // Already there.
                if url.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL { done += 1; continue }
                let target = TrayStore.freeURL(for: url.lastPathComponent, in: folder)
                do {
                    if move { try FileManager.default.moveItem(at: url, to: target) }
                    else { try FileManager.default.copyItem(at: url, to: target) }
                    done += 1
                } catch {
                    NSLog("Shelf: couldn’t take \(url.path): \(error.localizedDescription)")
                }
            }
        }
        return done
    }

    static func choose(_ urls: [URL], move: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = move ? String(localized: "Move") : String(localized: "Copy")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        // Large video: copying must not freeze the notch.
        Task.detached {
            let done = transfer(urls, to: folder, move: move)
            await MainActor.run {
                TrayStore.shared.reload()
                if done < urls.count { NSSound.beep() }
            }
        }
    }
}

/// macOS Quick Look for Shelf items.
@MainActor
final class TrayQuickLook: NSObject, @preconcurrency QLPreviewPanelDataSource {
    static let shared = TrayQuickLook()
    private var urls: [URL] = []

    private var panel: QLPreviewPanel? {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible ? QLPreviewPanel.shared() : nil
    }

    func toggle(_ new: [URL]) {
        if let panel { panel.orderOut(nil); return }
        show(new)
    }

    func show(_ new: [URL]) {
        guard !new.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        urls = new
        NSApp.activate(ignoringOtherApps: true)
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    /// While the window is open, arrow keys change what it displays.
    func follow(_ new: [URL]) {
        guard let panel else { return }
        urls = new
        panel.reloadData()
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        urls.indices.contains(index) ? urls[index] as NSURL : nil
    }
}
