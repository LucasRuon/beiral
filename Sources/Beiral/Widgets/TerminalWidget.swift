import AppKit
import SwiftTerm
import SwiftUI

/// Terminal colors: background, text, cursor, and the 16 ANSI colors (0xRRGGBB).
struct TerminalTheme: Identifiable, Equatable {
    let id: String
    let name: String
    let background: UInt32
    let foreground: UInt32
    let caret: UInt32
    let ansi: [UInt32]

    static let all: [TerminalTheme] = [
        TerminalTheme(id: "dark", name: String(localized: "Dark"), background: 0x0A0A0A, foreground: 0xEBEBEB, caret: 0x32D74B,
                      ansi: [0x000000, 0xC23621, 0x25BC24, 0xADAD27, 0x492EE1, 0xD338D3, 0x33BBC8, 0xCBCCCD,
                             0x818383, 0xFC391F, 0x31E722, 0xEAEC23, 0x5833FF, 0xF935F8, 0x14F0F0, 0xE9EBEB]),
        TerminalTheme(id: "midnight", name: String(localized: "Midnight"), background: 0x0F1526, foreground: 0xD6DEF0, caret: 0x7AA2F7,
                      ansi: [0x1B2238, 0xF7768E, 0x9ECE6A, 0xE0AF68, 0x7AA2F7, 0xBB9AF7, 0x7DCFFF, 0xC0CAF5,
                             0x565F89, 0xFF9AAB, 0xB9E08A, 0xF2C988, 0x9AB8FF, 0xD0B5FF, 0xA4DDFF, 0xE6ECFF]),
        TerminalTheme(id: "solarized-dark", name: String(localized: "Solarized Dark"), background: 0x002B36, foreground: 0x93A1A1, caret: 0x93A1A1,
                      ansi: solarized),
        TerminalTheme(id: "solarized-light", name: String(localized: "Solarized Light"), background: 0xFDF6E3, foreground: 0x586E75, caret: 0x586E75,
                      ansi: solarized),
        TerminalTheme(id: "phosphor", name: String(localized: "Phosphor"), background: 0x020A02, foreground: 0x5CFF7A, caret: 0x5CFF7A,
                      ansi: [0x0B1F0B, 0xFF6B5B, 0x3FE05C, 0xC8F25A, 0x3FB58A, 0x8FE0A0, 0x6DFFC0, 0xB8FFC4,
                             0x2F6B38, 0xFF8F82, 0x74FF8C, 0xE2FF85, 0x66DDB0, 0xB6F5C2, 0x9CFFD8, 0xE6FFE9]),
    ]

    /// The published Solarized palette (Ethan Schoonover), in ANSI order.
    private static let solarized: [UInt32] = [0x073642, 0xDC322F, 0x859900, 0xB58900, 0x268BD2, 0xD33682, 0x2AA198, 0xEEE8D5,
                                              0x002B36, 0xCB4B16, 0x586E75, 0x657B83, 0x839496, 0x6C71C4, 0x93A1A1, 0xFDF6E3]

    static func named(_ id: String?) -> TerminalTheme { all.first { $0.id == id } ?? all[0] }
}

/// Terminal font: an installed monospaced family, or the system font (empty name).
enum TerminalFont {
    static let sizes = 8...20
    static func families() -> [String] {
        let manager = NSFontManager.shared
        let names = manager.availableFontNames(with: .fixedPitchFontMask) ?? []
        return Set(names.compactMap { NSFont(name: $0, size: 11)?.familyName }.filter { !$0.hasPrefix(".") })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    static func font(family: String, size: Int) -> NSFont {
        let size = CGFloat(min(max(size, sizes.lowerBound), sizes.upperBound))
        if !family.isEmpty, let f = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) { return f }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

enum TerminalCursor: String, CaseIterable, Identifiable {
    case block, bar, underline
    var id: String { rawValue }
    var title: String {
        switch self {
        case .block: String(localized: "Block")
        case .bar: String(localized: "Bar")
        case .underline: String(localized: "Underline")
        }
    }
    func style(blink: Bool) -> SwiftTerm.CursorStyle {
        switch self {
        case .block: blink ? .blinkBlock : .steadyBlock
        case .bar: blink ? .blinkBar : .steadyBar
        case .underline: blink ? .blinkUnderline : .steadyUnderline
        }
    }
}

enum TerminalFolder {
    /// The shell's starting directory: the selected folder if it still exists, otherwise the home directory.
    static func resolve(_ saved: String, home: String = NSHomeDirectory()) -> String {
        let path = saved.trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty else { return home }
        let full = path == "~" ? home : path.hasPrefix("~/") ? home + path.dropFirst() : path
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: full, isDirectory: &isFolder) && isFolder.boolValue ? full : home
    }
}

/// Terminal in the area menu: only when the widget is enabled.
enum TerminalMenu {
    static func isOn(_ d: UserDefaults = .standard) -> Bool {
        d.bool(forKey: Pref.terminalInMenu) && d.bool(forKey: WidgetKind.terminal.prefKey)
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// Single shell session for the Terminal widget. Lives for the app's lifetime, so switching widgets or closing the
/// notch does not terminate running commands.
@MainActor
final class TerminalSession: NSObject, ObservableObject, LocalProcessTerminalViewDelegate {
    static let shared = TerminalSession()
    /// Does a session already exist? Accessing `shared` would create the terminal view unnecessarily.
    private(set) static var exists = false

    @Published private(set) var title = "zsh"
    @Published private(set) var exited = false
    let view: LocalProcessTerminalView
    private var started = false
    /// Current theme, family, and size: preferences notify on any change, and reapplying them resizes the shell.
    private var applied = ""

    private override init() {
        view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 520, height: 160))
        super.init()
        Self.exists = true
        view.processDelegate = self
        applyAppearance()
        // The session lives for the app's lifetime: nothing to remove.
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyAppearance() }
        }
    }

    private func applyAppearance() {
        let d = UserDefaults.standard
        let theme = TerminalTheme.named(d.string(forKey: Pref.terminalTheme))
        let family = d.string(forKey: Pref.terminalFont) ?? "", size = d.integer(forKey: Pref.terminalFontSize)
        let cursor = TerminalCursor(rawValue: d.string(forKey: Pref.terminalCursor) ?? "") ?? .block
        let blink = d.bool(forKey: Pref.terminalBlink), meta = d.bool(forKey: Pref.terminalOptionMeta)
        let key = "\(theme.id)|\(family)|\(size)|\(cursor.rawValue)|\(blink)|\(meta)"
        guard key != applied else { return }
        applied = key
        view.font = TerminalFont.font(family: family, size: size == 0 ? 11 : size)
        view.installColors(theme.ansi.map { hex in
            SwiftTerm.Color(red8: UInt16(hex >> 16 & 0xFF), green8: UInt16(hex >> 8 & 0xFF), blue8: UInt16(hex & 0xFF))
        })
        view.nativeBackgroundColor = NSColor(hex: theme.background)
        view.nativeForegroundColor = NSColor(hex: theme.foreground)
        view.caretColor = NSColor(hex: theme.caret)
        view.optionAsMetaKey = meta
        view.setCursorStyle(cursor.style(blink: blink))
        view.needsDisplay = true
    }

    func startIfNeeded() {
        // Session requested while the previous one was still exiting: start after it terminates.
        if ending { startAfterEnd = true; return }
        guard !started else { return }
        started = true
        exited = false
        // After a reset (asynchronous in SwiftTerm), the cursor returns to its default: reapply the appearance.
        applied = ""
        applyAppearance()
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        var env = Terminal.getEnvironmentVariables(termName: "xterm-256color")
        // SwiftTerm already sets LANG; replace it with language_REGION.UTF-8 (the raw identifier may include "@rg=…").
        let lang = Locale.current.language.languageCode?.identifier ?? "en"
        let region = Locale.current.region?.identifier ?? "US"
        env.removeAll { $0.hasPrefix("LANG=") }
        // Use the locale only if macOS recognizes it (pt_US, for example, does not exist); otherwise use en_US.
        let candidate = "\(lang)_\(region)"
        env.append("LANG=\(Locale.availableIdentifiers.contains(candidate) ? candidate : "en_US").UTF-8")
        view.startProcess(executable: shell, args: ["-l"], environment: env,
                          execName: "-" + (shell as NSString).lastPathComponent,
                          currentDirectory: TerminalFolder.resolve(UserDefaults.standard.string(forKey: Pref.terminalDirectory) ?? ""))
        title = (shell as NSString).lastPathComponent
    }

    private var restartPending = false
    private var ending = false
    private var startAfterEnd = false

    /// With "keep open" disabled, closing the notch terminates the shell and anything running in it.
    func notchClosed() {
        guard !UserDefaults.standard.bool(forKey: Pref.terminalKeepOpen) else { return }
        if started && !exited {
            ending = true
            startAfterEnd = false
            hangUp()
        } else {
            clear()
        }
    }

    /// Clear the screen and history for the next session.
    private func clear() {
        started = false
        exited = false
        title = "zsh"
        view.resetToInitialState()
    }

    /// Interactive shells ignore SIGTERM (sent by `terminate()`): use SIGHUP, then SIGKILL if still running. Start the
    /// new shell only after the old one actually exits (in `processTerminated`).
    func restart() {
        if started && !exited {
            restartPending = true
            hangUp()
        } else {
            started = false
            startIfNeeded()
        }
    }

    private func hangUp() {
        let pid = view.process.shellPid
        guard pid > 0 else { return }
        kill(pid, SIGHUP)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated {
                // The PID stays the same only while that shell has not exited.
                if let self, self.restartPending || self.ending, self.view.process.shellPid == pid { kill(pid, SIGKILL) }
            }
        }
    }

    func focus() { view.window?.makeFirstResponder(view) }

    // MARK: LocalProcessTerminalViewDelegate
    nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        Task { @MainActor in self.title = title.isEmpty ? "zsh" : title }
    }
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated func processTerminated(source: TerminalView, exitCode: Int32?) {
        Task { @MainActor in
            self.exited = true; self.started = false
            if self.ending {
                self.ending = false; self.restartPending = false
                self.clear()
                // The reset is only queued: start the new shell (which reapplies the cursor) after it.
                if self.startAfterEnd {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MainActor.assumeIsolated {
                        if self.startAfterEnd { self.startAfterEnd = false; self.startIfNeeded() }
                    } }
                }
                return
            }
            if self.restartPending { self.restartPending = false; self.startIfNeeded() }
        }
    }
}

private struct TerminalHost: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        let tv = TerminalSession.shared.view
        tv.removeFromSuperview()
        tv.frame = container.bounds
        tv.autoresizingMask = [.width, .height]
        container.addSubview(tv)
        return container
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Embedded terminal (SwiftTerm) running the user's login shell.
struct TerminalWidget: View {
    @ObservedObject private var session = TerminalSession.shared

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "terminal.fill").font(.system(size: 10))
                Text(session.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                Spacer()
                if session.exited {
                    Text("Session ended").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Button {
                    session.restart(); session.focus()
                } label: {
                    Label(session.exited ? "New Session" : "Restart", systemImage: "arrow.clockwise")
                        .font(.system(size: 10))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.white.opacity(0.12), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(.white.opacity(0.85))
            TerminalHost()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .onAppear {
            session.startIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { session.focus() }
        }
    }
}
