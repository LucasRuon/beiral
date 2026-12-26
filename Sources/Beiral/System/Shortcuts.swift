import AppKit
import Carbon.HIToolbox

/// A key combination using its key code and Carbon modifiers.
struct KeyShortcut: Equatable, Hashable {
    let code: Int
    let modifiers: Int

    static let mask = controlKey | optionKey | shiftKey | cmdKey
    static let shiftCommand = shiftKey | cmdKey
    static let controlOption = controlKey | optionKey

    init(code: Int, modifiers: Int) {
        self.code = code
        self.modifiers = modifiers & Self.mask
    }

    /// "code:modifiers"; empty means "no shortcut".
    var stored: String { "\(code):\(modifiers)" }

    init?(stored: String) {
        let parts = stored.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        self.init(code: parts[0], modifiers: parts[1])
    }

    init(event: NSEvent) {
        let f = event.modifierFlags
        var m = 0
        if f.contains(.control) { m |= controlKey }
        if f.contains(.option) { m |= optionKey }
        if f.contains(.shift) { m |= shiftKey }
        if f.contains(.command) { m |= cmdKey }
        self.init(code: Int(event.keyCode), modifiers: m)
    }

    var label: String {
        var s = ""
        if modifiers & controlKey != 0 { s += "⌃" }
        if modifiers & optionKey != 0 { s += "⌥" }
        if modifiers & shiftKey != 0 { s += "⇧" }
        if modifiers & cmdKey != 0 { s += "⌘" }
        return s + Self.keyName(code)
    }

    private static let named: [Int: String] = [
        kVK_Space: String(localized: "Space"), kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘",
        kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    ]
    static let functionKeys: [Int] = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13,
        kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
    ]

    /// The key's name on the current keyboard layout.
    static func keyName(_ code: Int) -> String {
        if let name = named[code] { return name }
        if let i = functionKeys.firstIndex(of: code) { return "F\(i + 1)" }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return String(localized: "key \(code)") }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { bytes in
            UCKeyTranslate(bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress!, UInt16(code), UInt16(kUCKeyActionDisplay), 0,
                           UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return String(localized: "key \(code)") }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }

    enum Problem: Equatable {
        case needsModifier, apps, system, taken(ShortcutAction)
        var message: String {
            switch self {
            case .needsModifier: String(localized: "Add ⌃ or ⌘ (or an F key).")
            case .apps: String(localized: "⌘ alone with a key belongs to apps. Add ⌃, ⌥ or ⇧.")
            case .system: String(localized: "That shortcut belongs to macOS.")
            case .taken(let a): String(localized: "Already used by “\(a.title)”.")
            }
        }
    }

    /// Combinations macOS uses even when they do not appear in its shortcut list.
    static let reserved: Set<KeyShortcut> = [
        KeyShortcut(code: kVK_ANSI_Q, modifiers: controlKey | cmdKey),            // lock screen
        KeyShortcut(code: kVK_ANSI_Q, modifiers: shiftKey | cmdKey),              // log out
        KeyShortcut(code: kVK_ANSI_Q, modifiers: optionKey | shiftKey | cmdKey),
        KeyShortcut(code: kVK_Escape, modifiers: optionKey | cmdKey),             // force quit
        KeyShortcut(code: kVK_Tab, modifiers: shiftKey | cmdKey),
        KeyShortcut(code: kVK_ANSI_3, modifiers: shiftKey | cmdKey),              // screenshots
        KeyShortcut(code: kVK_ANSI_4, modifiers: shiftKey | cmdKey),
        KeyShortcut(code: kVK_ANSI_5, modifiers: shiftKey | cmdKey),
        KeyShortcut(code: kVK_ANSI_Z, modifiers: shiftKey | cmdKey),              // redo
        KeyShortcut(code: kVK_Space, modifiers: controlKey),                      // input source
        KeyShortcut(code: kVK_Space, modifiers: controlKey | cmdKey),             // emoji
        KeyShortcut(code: kVK_ANSI_F, modifiers: controlKey | cmdKey),            // full screen
        KeyShortcut(code: kVK_ANSI_D, modifiers: controlKey | cmdKey),            // dictionary
    ]

    /// Currently enabled system shortcuts (System Settings > Keyboard).
    static func systemShortcuts() -> Set<KeyShortcut> {
        var out: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&out) == noErr, let list = out?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return Set(list.compactMap { entry in
            guard entry[kHISymbolicHotKeyEnabled as String] as? Bool == true,
                  let code = entry[kHISymbolicHotKeyCode as String] as? Int,
                  let mods = entry[kHISymbolicHotKeyModifiers as String] as? Int else { return nil }
            return KeyShortcut(code: code, modifiers: mods)
        })
    }

    /// Why this combination cannot be the shortcut for `action`; `nil` if it can.
    func problem(for action: ShortcutAction, others: [ShortcutAction: KeyShortcut], system: Set<KeyShortcut>) -> Problem? {
        let isFunction = Self.functionKeys.contains(code)
        if !isFunction && modifiers & (controlKey | cmdKey) == 0 { return .needsModifier }
        if modifiers == cmdKey { return .apps }
        if Self.reserved.contains(self) || system.contains(self) { return .system }
        if let other = others.first(where: { $0.key != action && $0.value == self }) { return .taken(other.key) }
        return nil
    }
}

/// What can be opened by keyboard. Append new actions: their position is the system shortcut identifier.
enum ShortcutAction: String, CaseIterable, Identifiable {
    case nook, tray, widgets, messages, agents, clipboard, pocket, terminal, music, calendar, stack
    case capture, shotArea, shotWindow, shotFullscreen, shotPrevious, shotAllInOne, shotTimer, shotRestore
    case shotRecord, shotScroll, shotText, shotDesktopIcons, shotHistory, shotPin
    var id: String { rawValue }
    var prefKey: String { "shortcut." + rawValue }
    var workspace: Workspace? { Workspace(rawValue: rawValue) }

    var title: String {
        switch self {
        case .clipboard: String(localized: "Clipboard")
        case .pocket: String(localized: "Basket")
        case .stack: String(localized: "Stack")
        case .shotArea: String(localized: "Capture Area")
        case .shotWindow: String(localized: "Capture Window")
        case .shotFullscreen: String(localized: "Capture Screen")
        case .shotPrevious: String(localized: "Capture Previous Area")
        case .shotAllInOne: String(localized: "All-in-One")
        case .shotTimer: String(localized: "Capture with Timer")
        case .shotRestore: String(localized: "Reopen Last Capture")
        case .shotScroll: String(localized: "Scrolling Capture")
        case .shotText: String(localized: "Copy Text from Screen")
        case .shotDesktopIcons: String(localized: "Hide Desktop Icons")
        case .shotHistory: String(localized: "Capture History")
        case .shotPin: String(localized: "Pin Image to Screen")
        case .shotRecord: String(localized: "Record Screen or Stop")
        default: workspace?.title ?? rawValue
        }
    }

    var standard: KeyShortcut {
        let code = switch self {
        case .nook: kVK_ANSI_1
        case .tray: kVK_ANSI_2
        case .widgets: kVK_ANSI_3
        case .messages: kVK_ANSI_4
        case .agents: kVK_ANSI_5
        case .clipboard: kVK_ANSI_6
        case .pocket: kVK_ANSI_8
        case .terminal: kVK_ANSI_7
        // Numbers 1 through 8 already belonged to other actions: users keep their familiar shortcuts.
        case .music: kVK_ANSI_9
        case .calendar: kVK_ANSI_0
        case .stack: kVK_ANSI_P
        case .capture: kVK_ANSI_C
        // Capture shortcuts use the familiar ⌃⇧ modifiers to avoid relearning them.
        case .shotArea: kVK_ANSI_4
        case .shotWindow: kVK_ANSI_5
        case .shotFullscreen: kVK_ANSI_3
        case .shotPrevious: kVK_ANSI_6
        case .shotAllInOne: kVK_ANSI_2
        case .shotTimer: kVK_ANSI_1
        case .shotRestore: kVK_ANSI_0
        case .shotText: kVK_ANSI_7
        case .shotScroll: kVK_ANSI_8
        // No default shortcut for desktop icons.
        case .shotDesktopIcons: kVK_ANSI_I
        case .shotHistory: kVK_ANSI_H
        case .shotPin: kVK_ANSI_F
        case .shotRecord: kVK_ANSI_9
        }
        return KeyShortcut(code: code, modifiers: controlKey | (captureAction == nil ? cmdKey : shiftKey))
    }

    /// The capture action triggered by this shortcut.
    var captureAction: CaptureAction? {
        switch self {
        case .shotArea: .area
        case .shotWindow: .window
        case .shotFullscreen: .fullscreen
        case .shotPrevious: .previous
        case .shotAllInOne: .allInOne
        case .shotTimer: .timer
        case .shotRestore: .restore
        case .shotScroll: .scroll
        case .shotText: .text
        case .shotDesktopIcons: .desktopIcons
        case .shotHistory: .history
        case .shotPin: .pinImage
        case .shotRecord: .record
        default: nil
        }
    }

    static func capture(_ action: CaptureAction) -> ShortcutAction? {
        allCases.first { $0.captureAction == action }
    }

    /// `nil`: no shortcut.
    func current(_ d: UserDefaults = .standard) -> KeyShortcut? {
        // The app registers each action's default (`Preferences.factory`): an equal value means "not selected".
        if let saved = d.string(forKey: prefKey), saved != standard.stored { return KeyShortcut(stored: saved) }
        // The default does not take a combination already saved for another action.
        return Self.allCases.contains { $0 != self && d.string(forKey: $0.prefKey) == standard.stored } ? nil : standard
    }

    /// For interface text.
    var label: String { current()?.label ?? String(localized: "no shortcut") }

    static func all(_ d: UserDefaults = .standard) -> [ShortcutAction: KeyShortcut] {
        Dictionary(uniqueKeysWithValues: allCases.compactMap { a in a.current(d).map { (a, $0) } })
    }

    /// The master toggle for this shortcut (areas follow it too).
    func isEnabled(_ d: UserDefaults = .standard) -> Bool {
        switch self {
        case .clipboard: d.bool(forKey: Pref.clipboardShortcut) && d.bool(forKey: Pref.clipboardHistory)
        case .pocket: d.bool(forKey: Pref.pocketShortcut) && AppModule.tray.isOn(d)
        case .shotArea, .shotWindow, .shotFullscreen, .shotPrevious, .shotAllInOne, .shotTimer, .shotRestore,
             .shotScroll, .shotText, .shotDesktopIcons, .shotHistory, .shotPin, .shotRecord:
            d.bool(forKey: Pref.captureShortcuts) && AppModule.capture.isOn(d)
        case .stack: d.bool(forKey: Pref.clipboardStackShortcut) && d.bool(forKey: Pref.clipboardHistory)
        default: d.bool(forKey: Pref.workspaceShortcuts) && (workspace?.isAvailable(d) ?? true)
        }
    }
}
