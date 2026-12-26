import AppKit

/// When a drag should not open the notch or a Basket: the modifier key to hold and the ignored apps. Dropping onto
/// an already open notch still works.
enum DragSkipKey: String, CaseIterable, Identifiable {
    case function, shift, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .function: "fn"
        case .shift: "⇧"
        case .none: String(localized: "none.feminine", defaultValue: "None")
        }
    }
    var flag: NSEvent.ModifierFlags? {
        switch self {
        case .function: .function
        case .shift: .shift
        case .none: nil
        }
    }
}

@MainActor
enum DragRules {
    /// The frontmost app when the button went down: where the drag started.
    private(set) static var source: String?

    static func mouseDown() {
        source = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    static func ignored(_ d: UserDefaults = .standard) -> [String] {
        d.stringArray(forKey: Pref.trayIgnoredApps) ?? []
    }

    nonisolated static func suppressed(flags: NSEvent.ModifierFlags, apps: [String?], key: DragSkipKey,
                                       ignored: [String]) -> Bool {
        if let flag = key.flag, flags.contains(flag) { return true }
        return apps.contains { app in app.map(ignored.contains) ?? false }
    }

    /// Applies to the current drag.
    static func suppressesDrag(_ d: UserDefaults = .standard) -> Bool {
        let key = DragSkipKey(rawValue: d.string(forKey: Pref.traySkipKey) ?? "") ?? .function
        return suppressed(flags: NSEvent.modifierFlags,
                          apps: [source, NSWorkspace.shared.frontmostApplication?.bundleIdentifier],
                          key: key, ignored: ignored(d))
    }
}
