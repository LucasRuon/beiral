import AppKit
import Carbon.HIToolbox

/// Assigns ⇧⌘3, ⇧⌘4, and ⇧⌘5 to Beiral only on an explicit, reversible click. Previous settings are saved and
/// restored exactly; copy shortcuts (⌃⇧⌘3 and ⌃⇧⌘4) remain with macOS.
@MainActor
enum SystemShortcuts {
    /// Where macOS stores its shortcuts. With the test folder, uses a fake domain: tests do not change the Mac.
    nonisolated static var domain: String { isTesting ? "com.lucasruon.Beiral.teste.symbolichotkeys" : "com.apple.symbolichotkeys" }
    private static let key = "AppleSymbolicHotKeys"
    nonisolated private static var isTesting: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["BEIRAL_DEBUG"] != nil && env["BEIRAL_DATA_DIR"] != nil
    }

    /// Each combination: its macOS shortcut number, factory parameters, and the local action that receives it.
    nonisolated static let taken: [(id: String, parameters: [Int], action: ShortcutAction, code: Int)] = [
        ("28", [51, 20, 1_179_648], .shotFullscreen, kVK_ANSI_3),
        ("30", [52, 21, 1_179_648], .shotArea, kVK_ANSI_4),
        ("184", [53, 23, 1_179_648], .shotAllInOne, kVK_ANSI_5),
    ]

    /// Previous settings: each macOS shortcut entry (absent if never changed) and the shortcut saved for each local
    /// action.
    struct Backup: Equatable {
        var system: [String: [String: Any]]
        var actions: [String: String]
        var captureShortcuts: Bool

        static func == (a: Backup, b: Backup) -> Bool { NSDictionary(dictionary: a.plist).isEqual(to: b.plist) }

        var plist: [String: Any] { ["system": system, "actions": actions, "captureShortcuts": captureShortcuts] }

        init(system: [String: [String: Any]], actions: [String: String], captureShortcuts: Bool) {
            self.system = system
            self.actions = actions
            self.captureShortcuts = captureShortcuts
        }

        init?(plist: [String: Any]?) {
            guard let plist, let system = plist["system"] as? [String: [String: Any]],
                  let actions = plist["actions"] as? [String: String] else { return nil }
            self.init(system: system, actions: actions, captureShortcuts: plist["captureShortcuts"] as? Bool ?? true)
        }
    }

    /// Disables macOS shortcuts while retaining each key combination.
    nonisolated static func disabled(_ all: [String: Any]) -> [String: Any] {
        var all = all
        for item in taken {
            var entry = all[item.id] as? [String: Any] ?? ["value": ["parameters": item.parameters, "type": "standard"]]
            entry["enabled"] = false
            all[item.id] = entry
        }
        return all
    }

    /// Restores previous settings. Shortcuts never changed are re-enabled with their factory combinations.
    nonisolated static func restored(_ all: [String: Any], from system: [String: [String: Any]]) -> [String: Any] {
        var all = all
        for item in taken {
            all[item.id] = system[item.id] ?? ["enabled": true, "value": ["parameters": item.parameters, "type": "standard"]]
        }
        return all
    }

    nonisolated static func combination(_ code: Int) -> KeyShortcut { KeyShortcut(code: code, modifiers: shiftKey | cmdKey) }

    static func isAdopted(_ d: UserDefaults = .standard) -> Bool { d.dictionary(forKey: Pref.systemShortcutsBackup) != nil }

    /// Key combinations currently assigned to Beiral instead of macOS.
    static func adopted(_ d: UserDefaults = .standard) -> Set<KeyShortcut> {
        isAdopted(d) ? Set(taken.map { combination($0.code) }) : []
    }

    /// Transfers the three combinations to Beiral. `false` if macOS settings could not be changed (no local changes).
    @discardableResult
    static func adopt(_ d: UserDefaults = .standard, system: SystemHotKeyStore = .macOS) -> Bool {
        // With the module disabled, local shortcuts do not exist: these keys would do nothing.
        guard AppModule.capture.isOn(d), !isAdopted(d), let before = system.read() else { return false }
        let backup = Backup(
            system: before.filter { key, _ in taken.contains { $0.id == key } }.compactMapValues { $0 as? [String: Any] },
            // Matching the factory default means "not chosen": restoring only requires deletion.
            actions: Dictionary(uniqueKeysWithValues: taken.compactMap { item in
                d.string(forKey: item.action.prefKey).flatMap { $0 == item.action.standard.stored ? nil : (item.action.rawValue, $0) }
            }),
            captureShortcuts: d.bool(forKey: Pref.captureShortcuts))
        // Saves restoration data before switching: a crash midway cannot lose the previous settings.
        d.set(backup.plist, forKey: Pref.systemShortcutsBackup)
        guard system.write(disabled(before)) else {
            d.removeObject(forKey: Pref.systemShortcutsBackup)
            return false
        }
        // Another action already using one of these loses its shortcut: a combination must not trigger two actions.
        let combinations = Set(taken.map { combination($0.code) })
        for action in ShortcutAction.allCases where !taken.contains(where: { $0.action == action }) {
            if let keys = action.current(d), combinations.contains(keys) { d.set("", forKey: action.prefKey) }
        }
        for item in taken { d.set(combination(item.code).stored, forKey: item.action.prefKey) }
        d.set(true, forKey: Pref.captureShortcuts)
        return true
    }

    /// Restores macOS shortcuts and previous local action shortcuts. Later user changes are preserved.
    @discardableResult
    static func giveBack(_ d: UserDefaults = .standard, system: SystemHotKeyStore = .macOS) -> Bool {
        guard let backup = Backup(plist: d.dictionary(forKey: Pref.systemShortcutsBackup)), let now = system.read(),
              system.write(restored(now, from: backup.system)) else { return false }
        for item in taken where d.string(forKey: item.action.prefKey) == combination(item.code).stored {
            if let old = backup.actions[item.action.rawValue] {
                d.set(old, forKey: item.action.prefKey)
            } else {
                d.removeObject(forKey: item.action.prefKey)
            }
        }
        d.set(backup.captureShortcuts, forKey: Pref.captureShortcuts)
        d.removeObject(forKey: Pref.systemShortcutsBackup)
        return true
    }

    /// The Settings click: explains the changes and asks for confirmation.
    static func confirmAdopt() -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Use ⇧⌘3, ⇧⌘4 and ⇧⌘5 in Beiral?")
        var text = String(localized: "⇧⌘3 will capture the screen, ⇧⌘4 an area and ⇧⌘5 opens All-in-One. The three macOS capture shortcuts are turned off until you give them back, right here. They stay off with Beiral closed. The copy ones (⌃⇧⌘3 and ⌃⇧⌘4) remain with macOS.")
        if Rival.printou.isRunning {
            text += String(localized: "\n\nPrintou is open: if it uses the same keys, close it or change its shortcuts.")
        }
        if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier?.lowercased().contains("cleanshot") == true }) {
            text += String(localized: "\n\nCleanShot is open and uses the same keys: close it or change its shortcuts.")
        }
        alert.informativeText = text
        // A ↩ from someone typing must not change Mac shortcuts: confirmation requires a click.
        alert.addButton(withTitle: String(localized: "Use in Beiral")).keyEquivalent = ""
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func failed() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Couldn’t change the macOS shortcuts")
        alert.informativeText = String(localized: "Nothing was changed. You can do it by hand in System Settings > Keyboard > Keyboard Shortcuts > Screenshots.")
        alert.runModal()
    }
}

/// Reading and writing macOS shortcuts, separated so tests cannot touch them.
struct SystemHotKeyStore {
    var read: () -> [String: Any]?
    var write: ([String: Any]) -> Bool

    static var macOS: SystemHotKeyStore {
        let domain = SystemShortcuts.domain as CFString
        let real = SystemShortcuts.domain == "com.apple.symbolichotkeys"
        let key = "AppleSymbolicHotKeys" as CFString
        return SystemHotKeyStore(
            read: {
                CFPreferencesAppSynchronize(domain)
                let value = CFPreferencesCopyAppValue(key, domain)
                // Never changed: no key exists. If the value is not a dictionary, avoid overwriting it.
                return value == nil ? [:] : value as? [String: Any]
            },
            write: { all in
                CFPreferencesSetAppValue(key, all as CFDictionary, domain)
                guard CFPreferencesAppSynchronize(domain) else { return false }
                guard real else { return true }
                // Makes macOS reload without logging out.
                let apply = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings")
                guard FileManager.default.isExecutableFile(atPath: apply.path) else { return true }
                let p = Process()
                p.executableURL = apply
                p.arguments = ["-u"]
                if (try? p.run()) != nil { p.waitUntilExit() }
                return true
            })
    }
}
