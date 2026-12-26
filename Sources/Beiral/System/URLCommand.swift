import AppKit

/// `beiral://` links for Shortcuts, scripts, and launchers. Require the option in Settings > Shortcuts.
/// Legacy action names are also accepted: existing users only need to change the start of the link.
///
/// beiral://captureArea        beiral://recordScreen     beiral://openCaptureHistory
/// beiral://toggle             beiral://add?text=Oi      beiral://add?path=/a&path=/b
enum URLCommand: Equatable {
    static let scheme = "beiral"
    /// Shortcuts and scripts using the old name still work.
    static let schemes = [scheme, "meunotch"]

    case capture(CaptureAction)
    case captureArea(AfterCapture)
    case closePins, pinLast, pauseRecording, restartRecording, stopRecording, toggleCamera, settings
    case showTray, hideNotch, toggleTray, addClipboard, restoreTray, clearTray
    case addText(String), addLink(URL), addFiles([URL])

    init?(_ url: URL, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) {
        guard Self.schemes.contains(url.scheme?.lowercased() ?? "") else { return nil }
        let name = (url.host() ?? url.path).trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func values(_ key: String) -> [String] { items.filter { $0.name == key }.compactMap(\.value) }
        switch name {
        case "show": self = .showTray
        case "hide": self = .hideNotch
        case "toggle": self = .toggleTray
        case "clipboard": self = .addClipboard
        case "restore": self = .restoreTray
        case "clear": self = .clearTray
        case "settings": self = .settings
        case "add":
            if let link = values("url").first, let parsed = URL(string: link),
               ["http", "https"].contains(parsed.scheme?.lowercased() ?? "") {
                self = .addLink(parsed)
            } else if !values("path").isEmpty {
                // Only existing items; exclude entire system or home folders and hidden items (keys).
                let files = values("path").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
                    .filter { exists($0) && Self.accepts($0) }
                guard !files.isEmpty else { return nil }
                self = .addFiles(files)
            } else if let text = values("text").first, !text.isEmpty {
                self = .addText(text)
            } else {
                return nil
            }
        default:
            guard let command = Self.commands[name] else { return nil }
            self = command
        }
    }

    /// Reject `/`, top-level folders, the home folder and its ancestors, `~/Library`, entire volumes,
    /// and any path with a hidden component. Resolve symlinks first.
    static func accepts(_ file: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        // Lowercase: the Mac's disk is case-insensitive, so "~/library" is the same folder.
        let parts = file.standardizedFileURL.resolvingSymlinksInPath().pathComponents.map { $0.lowercased() }
        let homeParts = home.resolvingSymlinksInPath().pathComponents.map { $0.lowercased() }
        if parts.count <= 2 || homeParts.starts(with: parts) { return false }
        if parts.count == 3, parts[1] == "volumes" { return false }
        if parts.starts(with: homeParts + ["library"]) { return false }
        return !parts.contains { $0.hasPrefix(".") }
    }

    /// Commands that discard ongoing work require a click first.
    @MainActor private func confirmed() -> Bool {
        let title: String, button: String
        switch self {
        case .clearTray: (title, button) = (String(localized: "Empty the Shelf?"), String(localized: "Empty"))
        case .restartRecording where RecordingController.shared.isActive: (title, button) = (String(localized: "Restart the recording?"), String(localized: "Start Over"))
        default: return true
        }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = String(localized: "A beiral:// link asked for this. What leaves goes to the Trash.")
        // A ↩ from someone typing does not confirm.
        alert.addButton(withTitle: button).keyEquivalent = ""
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Lowercase action names, including legacy aliases.
    private static let commands: [String: URLCommand] = {
        var all: [String: URLCommand] = [:]
        for action in CaptureAction.allCases { all[action.rawValue.lowercased()] = .capture(action) }
        let printou: [String: URLCommand] = [
            "capturearea": .capture(.area), "capturewindow": .capture(.window), "capturefullscreen": .capture(.fullscreen),
            "capturepreviousarea": .capture(.previous), "selftimer": .capture(.timer), "allinone": .capture(.allInOne),
            "scrollingcapture": .capture(.scroll), "capturetext": .capture(.text), "recordscreen": .capture(.record),
            "recordgif": .capture(.recordGIF), "restorelastcapture": .capture(.restore),
            "toggledesktopicons": .capture(.desktopIcons), "opencapturehistory": .capture(.history),
            "captureareapin": .capture(.pinArea), "pinchooseimage": .capture(.pinImage),
            "annotateopenfile": .capture(.editor), "annotateclipboard": .capture(.clipboardImage),
            "captureareacopy": .captureArea(AfterCapture(copy: true)), "captureareasave": .captureArea(AfterCapture(save: true)),
            "captureareaannotate": .captureArea(AfterCapture(annotate: true)),
            "closeallpins": .closePins, "pinlastcapture": .pinLast, "pauserecording": .pauseRecording,
            "restartrecording": .restartRecording, "stoprecording": .stopRecording, "togglecamera": .toggleCamera,
        ]
        all.merge(printou) { _, new in new }
        return all
    }()

    /// The module used by the link.
    var module: AppModule? {
        switch self {
        case .showTray, .toggleTray, .addClipboard, .restoreTray, .clearTray, .addText, .addLink, .addFiles: .tray
        case .capture, .captureArea, .closePins, .pinLast, .pauseRecording, .restartRecording, .stopRecording, .toggleCamera: .capture
        case .hideNotch, .settings: nil
        }
    }

    @MainActor func run() {
        if let module, !module.isOn() {
            return CaptureNotice.info(String(localized: "\(module.title): module off (Settings > Modules)."))
        }
        guard confirmed() else { return }
        switch self {
        case .capture(let action): CaptureCoordinator.shared.perform(action)
        case .captureArea(let after): CaptureCoordinator.shared.captureArea(after: after)
        case .closePins: PinWindow.closeAll()
        case .pinLast: CaptureCoordinator.shared.pinLast()
        case .pauseRecording: RecordingController.shared.togglePause()
        case .restartRecording: RecordingController.shared.restart()
        case .stopRecording: RecordingController.shared.stop()
        case .toggleCamera: RecordingController.shared.toggleCamera()
        case .settings: SettingsWindowController.shared.show()
        case .showTray: Self.showTray(held: true)
        case .hideNotch: NotchManager.current?.closeAll()
        case .toggleTray:
            if NotchManager.current?.isAnyOpen == true { NotchManager.current?.closeAll() } else { Self.showTray(held: true) }
        case .addClipboard:
            add(from: ClipboardHistory.defaultPasteboard)
        case .restoreTray:
            TrayStore.shared.restoreLastRemoved()
            Self.showTray()
        case .clearTray: TrayStore.shared.clear()
        case .addText(let text): addString(text)
        case .addLink(let url): addString(url.absoluteString)
        case .addFiles(let files):
            TrayStore.shared.add(files, stack: files.count > 1) { if $0 > 0 { Self.showTray() } }
        }
    }

    @MainActor private static func showTray(held: Bool = false) {
        NotificationCenter.default.post(name: .beiralShowTray, object: nil, userInfo: ["held": held])
    }

    @MainActor private func add(from pasteboard: NSPasteboard) {
        if !TrayIntake.add(from: pasteboard, completion: { if $0 { Self.showTray() } }) {
            CaptureNotice.info(String(localized: "There’s nothing to keep in the Shelf."))
        }
    }

    @MainActor private func addString(_ text: String) {
        Task { if await TrayIntake.add(text: text) { Self.showTray() } }
    }

    /// A link received from the system. When disabled, the API only shows a notice.
    @MainActor static func handle(_ url: URL, _ d: UserDefaults = .standard) {
        // macOS Share is an explicit user click, independent of the API: it works with the API disabled.
        // Only read the area prepared by the extension.
        if let id = TrayShare.id(from: url) { return TrayShare.receive(id) }
        guard d.bool(forKey: Pref.urlAPI) else {
            return CaptureNotice.info(String(localized: "The URL API is off (Settings > Shortcuts)."))
        }
        guard let command = URLCommand(url) else { return CaptureNotice.info(String(localized: "Unknown Beiral link.")) }
        command.run()
    }
}
