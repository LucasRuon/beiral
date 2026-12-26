import AppKit
import SwiftUI

/// Rename migration: MeuNotch became Beiral. On first launch, copy its data to the new locations;
/// nothing is moved or deleted, so the old app can still open with its original data.
/// The old name appears intentionally here, and only here.
struct Rename {
    static let oldName = "MeuNotch"
    static let oldBundleID = "com.lucasruon.MeuNotch"
    static let oldKeychainService = "com.lucasruon.MeuNotch.historico"
    static let done = "migratedFromMeuNotch"
    static let noticePending = "renameNoticePending"

    /// An old folder and its destination.
    struct Folder: Equatable {
        var old: URL
        var new: URL
    }

    var support: Folder
    var caches: Folder
    var pictures: Folder
    var oldDomain: String
    var defaults: UserDefaults = .standard
    /// Tests use a separate marker: running with test data does not disable the real migration.
    var doneKey = Rename.done
    /// What the current attempt created.
    static let journal = "renameCopied"

    /// Real locations. With `BEIRAL_DEBUG` and a test data folder, migrate only if the old folder
    /// and domain are also for testing: tests never read real data.
    static func current(environment env: [String: String] = ProcessInfo.processInfo.environment) -> Rename? {
        let fm = FileManager.default
        func folder(_ directory: FileManager.SearchPathDirectory) -> Folder {
            let base = fm.urls(for: directory, in: .userDomainMask)[0]
            return Folder(old: base.appendingPathComponent(oldName, isDirectory: true),
                          new: base.appendingPathComponent("Beiral", isDirectory: true))
        }
        guard env["BEIRAL_DEBUG"] != nil, let data = env["BEIRAL_DATA_DIR"] else {
            return Rename(support: folder(.applicationSupportDirectory), caches: folder(.cachesDirectory),
                          pictures: folder(.picturesDirectory), oldDomain: oldBundleID)
        }
        guard let legacy = env["BEIRAL_LEGACY_DIR"], let domain = env["BEIRAL_LEGACY_DOMAIN"] else { return nil }
        let old = URL(fileURLWithPath: legacy, isDirectory: true), new = URL(fileURLWithPath: data, isDirectory: true)
        return Rename(support: Folder(old: old.appendingPathComponent("support"), new: new),
                      caches: Folder(old: old.appendingPathComponent("caches"), new: new.appendingPathComponent("captura-temporaria")),
                      pictures: Folder(old: old.appendingPathComponent("pictures"), new: new.appendingPathComponent("Capturas")),
                      oldDomain: domain, doneKey: done + ".teste")
    }

    private var oldPreferences: [String: Any] { defaults.persistentDomain(forName: oldDomain) ?? [:] }

    /// There is data to import that has not been imported yet.
    var isPending: Bool {
        !defaults.bool(forKey: doneKey)
            && (FileManager.default.fileExists(atPath: support.old.path) || !oldPreferences.isEmpty)
    }

    /// Copy all or nothing: on failure (or quitting midway), delete what this attempt created so the next
    /// attempt does not retain stale data (MeuNotch may have been used in the meantime).
    func migrate() throws {
        discardAttempt()
        do { try copyEverything() } catch {
            discardAttempt()
            throw error
        }
        defaults.removeObject(forKey: Self.journal)
    }

    /// Delete only items recorded as created here; existing destination items never enter the list.
    private func discardAttempt() {
        for path in defaults.stringArray(forKey: Self.journal) ?? [] { Self.remove(URL(fileURLWithPath: path)) }
        defaults.removeObject(forKey: Self.journal)
    }

    private static func remove(_ url: URL) {
        let fm = FileManager.default
        // A file marked "Locked" in Finder must be unlocked before removal.
        setLocked(false, url)
        for case let child as URL in fm.enumerator(at: url, includingPropertiesForKeys: nil) ?? .init() { setLocked(false, child) }
        try? fm.removeItem(at: url)
    }

    private static func isLocked(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isUserImmutableKey]))?.isUserImmutable == true
    }

    private static func setLocked(_ locked: Bool, _ url: URL) {
        guard isLocked(url) != locked else { return }
        var url = url, values = URLResourceValues()
        values.isUserImmutable = locked
        try? url.setResourceValues(values)
    }

    private func copyEverything() throws {
        let old = oldPreferences
        var folders = [support, caches]
        // A user-selected capture folder stays in place; only the default folder is renamed.
        let chosen = old[Pref.captureFolder] as? String ?? ""
        if chosen.isEmpty || chosen == pictures.old.path { folders.append(pictures) }
        var created: [String] = []
        for folder in folders {
            try Self.copy(folder.old, into: folder.new) {
                created.append($0.path)
                defaults.set(created, forKey: Self.journal)
            }
        }
        // Only app-written files containing paths; user files (Shelf, notes) are untouched.
        for file in ["Pockets/pockets.json", "quick-actions.json", "video-history.json"] {
            try Self.rewritePaths(in: support.new.appendingPathComponent(file), folders)
        }
        for (key, value) in old where defaults.object(forKey: key) == nil {
            defaults.set(Self.rewrite(value, folders), forKey: key)
        }
        defaults.set(true, forKey: Self.noticePending)
        defaults.set(true, forKey: doneKey)
    }

    /// Merge `old` into `new` without overwriting. Copy each item under a temporary name, then rename it:
    /// an interrupted copy never looks complete. On the same disk, copying uses an APFS clone.
    static func copy(_ old: URL, into new: URL, created: (URL) -> Void = { _ in }) throws {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: old.path) else {
            if fm.fileExists(atPath: old.path) { throw CocoaError(.fileReadNoPermission) }
            return
        }
        let mode = (try? fm.attributesOfItem(atPath: old.path))?[.posixPermissions]
        try fm.createDirectory(at: new, withIntermediateDirectories: true,
                               attributes: mode.map { [.posixPermissions: $0] })
        for name in names {
            let from = old.appendingPathComponent(name), to = new.appendingPathComponent(name)
            let type = try fm.attributesOfItem(atPath: from.path)[.type] as? FileAttributeType
            // The app recreates the agent socket and other non-file items.
            guard type == .typeRegular || type == .typeDirectory || type == .typeSymbolicLink else { continue }
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: to.path, isDirectory: &isDirectory) {
                if isDirectory.boolValue, type == .typeDirectory { try copy(from, into: to, created: created) }
                continue
            }
            // Keep the name short: combined with the filename, a long name would exceed the limit.
            let partial = new.appendingPathComponent(".migrando-" + UUID().uuidString)
            created(partial)
            try fm.copyItem(at: from, to: partial)
            // A "Locked" file cannot be renamed: unlock, rename, then lock it again.
            let locked = type != .typeSymbolicLink && isLocked(partial)
            if locked { setLocked(false, partial) }
            created(to)
            try fm.moveItem(at: partial, to: to)
            if locked { setLocked(true, to) }
        }
    }

    /// Replace the prefix of a path pointing to an old folder.
    static func rewrite(_ value: Any, _ folders: [Folder]) -> Any {
        switch value {
        case let text as String:
            for folder in folders {
                let old = folder.old.path
                if text == old || text.hasPrefix(old + "/") { return folder.new.path + text.dropFirst(old.count) }
            }
            return text
        case let list as [Any]: return list.map { rewrite($0, folders) }
        case let map as [String: Any]: return map.mapValues { rewrite($0, folders) }
        default: return value
        }
    }

    private static func rewritePaths(in file: URL, _ folders: [Folder]) throws {
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) else { return }
        let new = rewrite(json, folders)
        guard !(json as AnyObject).isEqual(new) else { return }
        let mode = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.posixPermissions]
        try JSONSerialization.data(withJSONObject: new, options: .withoutEscapingSlashes).write(to: file, options: .atomic)
        if let mode { try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path) }
    }

    // MARK: Agent hooks

    /// Installed hooks and the status bar call scripts in the old folder. Rather than changing agent settings,
    /// make old scripts call the new ones; "Update" in Settings > Agents replaces the path.
    func forwardScripts() {
        let fm = FileManager.default
        for name in ["agent-hook.sh", "statusline.sh"] {
            let old = support.old.appendingPathComponent(name), new = support.new.appendingPathComponent(name)
            guard fm.fileExists(atPath: old.path), fm.fileExists(atPath: new.path) else { continue }
            if name == "agent-hook.sh" { HookInstaller.refreshScript(at: new.path) }
            else { HookInstaller.refreshStatusline(at: new.path) }
            // Without the new script, the hook still returns the JSON some agents require and exits successfully.
            let answer = name == "agent-hook.sh"
                ? #"case "$1:$3" in cursor:*|antigravity:*|codex:Stop|codex:SubagentStop) echo '{}' ;; esac"# : ""
            let script = """
            #!/bin/sh
            # MeuNotch became Beiral: pass it on to the new script.
            new="\(new.path)"
            [ -x "$new" ] && exec "$new" "$@"
            cat >/dev/null
            \(answer)
            exit 0

            """
            try? script.write(to: old, atomically: true, encoding: .utf8)
            chmod(old.path, 0o755)
        }
    }

    // MARK: Menu PDF

    /// Rename the PDF menu's "MeuNotch" shortcut to "Beiral". Only entries pointing to the old app are changed.
    static func renamePDFService(_ service: PDFService = PDFService()) {
        let fm = FileManager.default
        let old = service.folder.appendingPathComponent(oldName)
        guard let target = try? fm.destinationOfSymbolicLink(atPath: old.path),
              URL(fileURLWithPath: target).lastPathComponent == oldName + ".app" else { return }
        guard (try? service.install()) != nil else { return }
        try? fm.removeItem(at: old)
    }

    // MARK: Na abertura

    /// Before anything else (nothing has read or written yet). May quit the app on request.
    @MainActor static func runAtLaunch() {
        guard let rename = current() else { return }
        let real = rename.oldDomain == oldBundleID
        if rename.isPending {
            if real, !closeOldApp(copying: true) { exit(0) }
            while true {
                do {
                    try rename.migrate()
                    if real { renamePDFService() }
                    break
                } catch {
                    let alert = NSAlert()
                    alert.messageText = String(localized: "Couldn’t copy the \(Rename.oldName) data")
                    alert.informativeText = String(localized: "\(error.localizedDescription)\n\nNothing was deleted. Without copying, Beiral doesn’t open, so it doesn’t start with half the data.")
                    alert.addButton(withTitle: String(localized: "Try Again"))
                    alert.addButton(withTitle: String(localized: "Quit"))
                    NSApp.activate(ignoringOtherApps: true)
                    if alert.runModal() != .alertFirstButtonReturn { exit(0) }
                }
            }
        } else if real, rename.defaults.bool(forKey: done), !closeOldApp(copying: false) {
            exit(0)
        }
        if rename.defaults.bool(forKey: rename.doneKey) { rename.forwardScripts() }
    }

    static var oldApps: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: oldBundleID)
    }

    /// Running both means two notches, and data could change during copying. `false` = cancel launch.
    @MainActor private static func closeOldApp(copying: Bool) -> Bool {
        guard !oldApps.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = String(localized: "\(Rename.oldName) is open")
        alert.informativeText = String(localized: "\(Rename.oldName) is now called Beiral. Close the old one to continue: ")
            + (copying ? String(localized: "what belongs to it is copied, nothing is deleted.") : String(localized: "the two together make two notches."))
        alert.addButton(withTitle: String(localized: "Close \(Rename.oldName)"))
        alert.addButton(withTitle: String(localized: "Quit Beiral"))
        NSApp.activate(ignoringOtherApps: true)
        while alert.runModal() == .alertFirstButtonReturn {
            oldApps.forEach { $0.terminate() }
            // If recording, it saves before quitting.
            for _ in 0..<150 where !oldApps.allSatisfy(\.isTerminated) {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            }
            if oldApps.allSatisfy(\.isTerminated) { return true }
            // It may be asking whether to save an edit: wait for the answer instead of disappearing.
            alert.messageText = String(localized: "\(Rename.oldName) is still open")
            alert.informativeText = String(localized: "Answer what it asks (saving an edit, for example) and try again.")
        }
        return false
    }

    // MARK: Saved paths

    /// A file from the old folders, in the new copy (if it exists).
    static func relocated(_ path: String, _ folders: [Folder]) -> String {
        let new = rewrite(path, folders) as? String ?? path
        return new != path && FileManager.default.fileExists(atPath: new) ? new : path
    }

    /// For encrypted history, which can only be updated after opening it.
    static func relocated(_ path: String) -> String {
        guard let rename = current(), rename.defaults.bool(forKey: rename.doneKey) else { return path }
        return relocated(path, [rename.support, rename.pictures])
    }
}

/// The notice on first launch with the new name.
struct RenameNoticeView: View {
    static let oldAppURL = URL(fileURLWithPath: "/Applications/MeuNotch.app")
    @State private var hasOldApp = Bundle(url: oldAppURL)?.bundleIdentifier == Rename.oldBundleID

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(Rename.oldName) Is Now Beiral").font(.title2.weight(.semibold))
                    Text("Settings, notes, Shelf, history and captures were copied. The old ones stay in the \(Rename.oldName) folders until you delete them.")
                        .foregroundStyle(.secondary)
                }
            }
            row("lock.shield", String(localized: "macOS will ask for the permissions again"),
                String(localized: "To macOS it is another app: Screen Recording, Accessibility, Full Disk Access, Microphone, Camera, Calendars, Contacts and the others you used."))
            row("key", String(localized: "History key"),
                String(localized: "If macOS asks whether Beiral can read the \(Rename.oldName) key in the Keychain, choose Always Allow."))
            row("power", String(localized: "Open at login and Share"),
                String(localized: "Turn them on again in Settings > General and in System Settings > Sharing. Actions in the Shortcuts app need to be added again."))
            row("sparkles", String(localized: "AI agents"),
                String(localized: "The installed hooks keep working. Use Update in Settings > Agents to point them to Beiral."))
            if hasOldApp {
                row("trash", String(localized: "Delete the old app"), String(localized: "Open alongside, it would duplicate the notch, and \(Rename.oldName.lowercased()):// links may open the old one."))
            }
            HStack {
                if hasOldApp {
                    Button("Move \(Rename.oldName).app to the Trash") {
                        NSWorkspace.shared.recycle([Self.oldAppURL]) { _, error in
                            DispatchQueue.main.async { if error == nil { hasOldApp = false } }
                        }
                    }
                }
                Spacer()
                Button("View Permissions") { SettingsWindowController.shared.show(page: .permissions) }
                Button("Got It") { AppWindowController.rename.close() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        // Without a fixed width, the window measures text in a narrow column and becomes extremely tall.
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
