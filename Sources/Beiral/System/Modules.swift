import AppKit

/// Modules toggled in Settings > Modules. Disabled modules leave no timer, monitor, or shortcut active,
/// and never request permissions.
enum AppModule: String, CaseIterable, Identifiable {
    case tray, clipboard, capture, messages, agents
    var id: String { rawValue }

    /// Messages, agents, and the clipboard keep their existing preference keys.
    var prefKey: String {
        switch self {
        case .tray: Pref.trayModule
        case .clipboard: Pref.clipboardHistory
        case .capture: Pref.captureModule
        case .messages: Pref.messages
        case .agents: Pref.agents
        }
    }

    func isOn(_ d: UserDefaults = .standard) -> Bool { d.object(forKey: prefKey) as? Bool ?? true }

    var title: String {
        switch self {
        case .tray: String(localized: "Shelf")
        case .clipboard: String(localized: "Clipboard")
        case .capture: String(localized: "Capture and recording")
        case .messages: String(localized: "Messages")
        case .agents: String(localized: "AI Agents")
        }
    }

    var symbol: String {
        switch self {
        case .tray: "tray.fill"
        case .clipboard: "doc.on.clipboard"
        case .capture: "camera.viewfinder"
        case .messages: "message.fill"
        case .agents: "sparkles"
        }
    }

    var summary: String {
        switch self {
        case .tray: String(localized: "Files, text and links kept in the notch, Baskets and video downloads.")
        case .clipboard: String(localized: "History of what you copy, Clipboard panel, direct paste and Stack.")
        case .capture: String(localized: "Captures, scrolling, image and video editor, screen recording and pinned images.")
        case .messages: String(localized: "Messages app conversations and their notices.")
        case .agents: String(localized: "Claude Code, Codex and other agents in the notch.")
        }
    }

    /// What macOS will request, and when. Enabling the module requests nothing.
    var permissions: String {
        switch self {
        case .tray: String(localized: "No permission needed.")
        case .clipboard: String(localized: "Accessibility only to paste directly into the app; without it, the item is just copied.")
        case .capture: String(localized: "Screen Recording on the first capture; Microphone and Camera only if you turn them on while recording.")
        case .messages: String(localized: "Full Disk Access to read conversations; Automation on the first reply.")
        case .agents: String(localized: "Nothing until you install the hooks in Settings > Agents.")
        }
    }
}

/// Apps Beiral replaces. While running, they keep their shortcuts; Beiral never quits them.
enum Rival: String, CaseIterable, Identifiable {
    case prancheta, printou, ledge, entalhe
    var id: String { rawValue }

    var bundleID: String {
        switch self {
        case .prancheta: "com.lucasruon.Prancheta"
        case .printou: "app.printou.Printou"
        case .ledge: "io.github.lucasruon.ledge"
        case .entalhe: "io.github.lucasruon.entalhe.prototipo"
        }
    }

    var name: String {
        switch self {
        case .prancheta: "Prancheta"
        case .printou: "Printou"
        case .ledge: "Ledge"
        case .entalhe: "Entalhe"
        }
    }

    var module: AppModule {
        switch self {
        case .prancheta: .clipboard
        case .printou: .capture
        case .ledge, .entalhe: .tray
        }
    }

    var warning: String {
        switch self {
        case .prancheta: String(localized: "Prancheta is open: both keep what you copy.")
        case .printou: String(localized: "Printou is open: the capture shortcuts stay with it.")
        case .ledge: String(localized: "Ledge is open: when you drag a file, both shelves appear.")
        case .entalhe: String(localized: "Entalhe is open: both occupy the notch.")
        }
    }

    /// Each app's default shortcuts (Beiral cannot read shortcuts customized within those apps).
    var shortcuts: Set<KeyShortcut> {
        switch self {
        case .prancheta: [KeyShortcut(code: 9, modifiers: KeyShortcut.shiftCommand),     // ⇧⌘V
                          KeyShortcut(code: 8, modifiers: KeyShortcut.shiftCommand)]     // ⇧⌘C
        case .printou: Set(ShortcutAction.allCases.filter { $0.captureAction != nil }.map(\.standard))
        case .ledge: [KeyShortcut(code: 49, modifiers: KeyShortcut.controlOption)]       // ⌃⌥Space
        case .entalhe: []
        }
    }

    /// Running apps, identified by their bundle identifiers.
    static func running(in bundleIDs: Set<String>) -> [Rival] {
        allCases.filter { bundleIDs.contains($0.bundleID) }
    }

    @MainActor static var running: [Rival] {
        allCases.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).isEmpty }
    }

    @MainActor var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }

    /// Whether Beiral should leave this shortcut unregistered: all capture shortcuts for a competing capture app;
    /// for other apps, the combinations they use.
    /// `adopted`: combinations transferred from macOS; releasing them would leave the keys without a function.
    static func claims(_ keys: KeyShortcut, action: ShortcutAction, running: [Rival], adopted: Set<KeyShortcut> = []) -> Bool {
        running.contains { $0 == .printou && action.captureAction != nil && !adopted.contains(keys) || $0.shortcuts.contains(keys) }
    }
}

/// Apply module toggles that reading the setting alone cannot handle, and warn about older apps.
@MainActor
final class ModuleService {
    static let shared = ModuleService()

    private var applied: [AppModule: Bool] = [:]
    private var announced: Set<Rival> = []
    private var defaultsObserver: NSObjectProtocol?
    private var appWatcher: NSKeyValueObservation?

    private static var current: [AppModule: Bool] {
        Dictionary(uniqueKeysWithValues: AppModule.allCases.map { ($0, $0.isOn()) })
    }

    func start() {
        guard defaultsObserver == nil else { return }
        TrayDoubleCopy.shared.start()
        applied = Self.current
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
        appWatcher = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.announceRivals() } }
        }
        // After the notch is onscreen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated {
                self?.announceRivals()
                self?.announceDuplicate()
            }
        }
    }

    private func sync() {
        let now = Self.current
        let changed = AppModule.allCases.filter { now[$0] != applied[$0] }
        guard !changed.isEmpty else { return }
        // Before applying: code here may write settings and reenter this method.
        applied = now
        for module in changed { apply(module, on: now[module] == true) }
        TrayDoubleCopy.shared.sync()
        NookStore.shared.modulesChanged()
        for c in NotchManager.current?.controllers ?? [] where !c.model.workspace.isAvailable
            && c.model.workspace != .widgets && c.model.workspace != .terminal {
            c.model.workspace = .nook
        }
        announceRivals()
    }

    private func apply(_ module: AppModule, on: Bool) {
        switch module {
        case .tray:
            PocketController.shared.sync()
            // Stop any download: its only "Cancel" button is in the area being removed.
            if !on {
                if case .downloading = VideoDownloader.shared.job?.phase { VideoDownloader.shared.cancel() }
                VideoDownloader.shared.dismiss()
            }
        case .capture:
            // When reenabled, offer to recover the unfinished recording.
            if on { Task { await RecordingController.shared.offerRecovery() } }
            else { Self.stopCapture() }
        case .clipboard:
            if !on { ClipShelfController.shared.hide() }
        // Messages and agents already follow their own settings.
        case .messages, .agents: break
        }
    }

    /// Stop anything in progress. Keep open editors and thumbnails: they contain the user's work.
    private static func stopCapture() {
        _ = CaptureCountdown.cancel()
        ScrollingCaptureSession.current?.cancel()
        AllInOneBar.close()
        SelectionSession.current?.finish(nil)
        // If recording, save what has been recorded so far.
        Task { await RecordingController.shared.finishBeforeQuit() }
        PinWindow.closeAll()
        if DesktopIcons.shared.isHidden { DesktopIcons.shared.toggle() }
        AppWindowController.captureHistory.close()
        // Without the module, ⇧⌘3 through 5 would have no handler.
        if SystemShortcuts.isAdopted(), !SystemShortcuts.giveBack() { SystemShortcuts.failed() }
    }

    /// A notch notice once per launch for each older app running with its corresponding module enabled.
    /// "A, B, and C" / "A, B e C".
    static func list(_ names: [String], language: AppLanguage = .current) -> String {
        names.formatted(.list(type: .and).locale(language.locale))
    }

    private func announceRivals() {
        let running = Rival.running
        announced.formIntersection(running)
        let new = running.filter { $0.module.isOn() && !announced.contains($0) }
        guard !new.isEmpty else { return }
        announced.formUnion(new)
        Self.notice(new.count == 1 ? new[0].warning
                    : String(localized: "\(Self.list(new.map(\.name))) are open (Settings > Modules)"))
    }

    /// Two copies of Beiral duplicate everything (two notches, two histories being recorded).
    private func announceDuplicate() {
        guard let id = Bundle.main.bundleIdentifier,
              NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 else { return }
        Self.notice(String(localized: "Another copy of Beiral is open. Close one of them."))
    }

    private static func notice(_ text: String) {
        LiveActivityService.shared.post(LiveActivity(id: "modules", kind: .capture, symbol: "square.stack.3d.up.badge.automatic",
                                                     tint: .orange, title: "Beiral", detail: text, priority: 55), duration: 6)
    }
}
