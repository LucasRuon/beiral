import SwiftUI

/// A Live Activity: ongoing work or a recent event shown in the closed notch.
struct LiveActivity: Identifiable, Equatable {
    enum Kind: String, CaseIterable {
        case battery, bluetooth, download, videoDownload, timer, timerDone, event, eventNow, agent, agentApproval, message, unlock, update, conversion, trayFiles, capture, recording
        /// Preference enabling the source (nil = always visible).
        var prefKey: String? {
            switch self {
            case .battery: Pref.laBattery
            case .bluetooth: Pref.laBluetooth
            case .download: Pref.laDownloads
            // User-requested video: show progress even with browser downloads disabled.
            case .videoDownload: nil
            case .timer: Pref.laTimer
            // User-started timer: always show completion (previously the sound played without a visible source).
            case .timerDone: nil
            case .event, .eventNow: Pref.calendarCountdown
            case .agent: Pref.laAgents
            // The approval card follows only "Approve from Notch": otherwise the hook would wait for an invisible card.
            case .agentApproval: Pref.agentApprovals
            case .message: Pref.laMessages
            case .unlock: Pref.unlockAnimation
            case .update: Pref.updateCheck
            // User-requested conversion: always visible.
            case .conversion: nil
            case .trayFiles: Pref.trayBeside
            // Feedback for a user-requested capture.
            case .capture: nil
            // Always show recording status so recording cannot go unnoticed.
            case .recording: nil
            }
        }

        /// Determines whether it appears over a full-screen app.
        var fullscreenItem: FullscreenItem {
            switch self {
            case .battery: .battery
            case .bluetooth: .bluetooth
            case .download, .videoDownload: .downloads
            case .timer: .timer
            case .timerDone: .timerDone
            case .event, .eventNow: .calendar
            case .agent: .agents
            case .agentApproval: .approvals
            case .message: .messages
            case .unlock: .unlock
            case .update: .updates
            case .conversion, .capture: .conversion
            case .trayFiles: .trayFiles
            case .recording: .recording
            }
        }

        /// Feedback for a user request: visible even with the activity master switch disabled.
        private var ignoresMasterSwitch: Bool {
            self == .agentApproval || self == .timerDone || self == .videoDownload || self == .conversion || self == .trayFiles || self == .capture || self == .recording
        }

        func isAllowed(master: Bool, _ d: UserDefaults = .standard) -> Bool {
            (master || ignoresMasterSwitch) && (prefKey.map(d.bool(forKey:)) ?? true)
        }
    }

    /// Card below the closed notch, in addition to side text.
    enum Card: Equatable {
        /// Completed download.
        case download(URL, reveal: Bool)
        /// Video downloaded from a link: thumbnail, Copy and Show in Finder.
        case video(URL)
        /// Headphones just connected (nil = macOS has not reported battery levels yet).
        case headset(AccessoryBattery.Headset?)
        /// New version: Update, Remind, Skip.
        case update(String)
        /// New message: photo, text and Reply (data comes from `notice`).
        case message
        /// Conversion or ZIP completion (summary comes from `detail`).
        case converted
    }

    let id: String
    var kind: Kind
    var symbol: String
    var tint: Color = .white
    /// Full name (timer completion card, scrolling).
    var title: String
    /// Short text on the right side.
    var detail: String
    /// 0...1 draws a progress ring instead of the standalone icon.
    var progress: Double?
    /// Higher priority appears first; the second becomes the bubble.
    var priority: Int
    /// What to open when clicking or opening the notch (conversation ID for messages).
    var target: String? = nil
    /// Right-side value in Inline style, where the title is already on the left (nil = `detail`).
    var inlineDetail: String? = nil
    /// Estimated time remaining, when available (downloads).
    var eta: String? = nil
    var card: Card? = nil
    /// Messages only.
    var notice: MessageNotice? = nil

    /// Dismissal applies to this subject in this state: a completed timer reappears.
    var dismissKey: String { "\(id)|\(kind.rawValue)" }
    /// Permission requests cannot be dismissed (the agent waits), nor can active recordings.
    var isDismissible: Bool { kind != .agentApproval && kind != .recording }
}

/// Collect active activities, expire transient ones, and choose which occupies the notch or becomes a bubble.
@MainActor
final class LiveActivityService: ObservableObject {
    static let shared = LiveActivityService()

    private(set) var all: [LiveActivity] = [] { didSet { refreshVisible() } }
    private var order: [String: Int] = [:]
    private var counter = 0
    private var expiry: [String: DispatchWorkItem] = [:]
    private var lifetime: [String: TimeInterval] = [:]
    /// Hovering participants: the activity cannot expire while anyone is hovering.
    private var holders: [String: Set<ObjectIdentifier>] = [:]

    private init() {}

    private var prefsObserver: NSObjectProtocol?
    private var lastMonitorState: [Bool] = []

    /// Toggle each monitor immediately based on master and per-type preferences, without reopening the app.
    /// Disabled monitors do nothing and request no permission (Bluetooth and Downloads request only when enabled).
    func syncMonitors() {
        let on = Preferences.liveActivitiesEnabled
        let d = UserDefaults.standard
        let state = [on && d.bool(forKey: Pref.laBattery), on && d.bool(forKey: Pref.laBluetooth), on && d.bool(forKey: Pref.laDownloads)]
        guard state != lastMonitorState else { return }
        lastMonitorState = state
        if state[0] { BatteryMonitor.shared.start() } else { BatteryMonitor.shared.stop() }
        if state[1] { BluetoothMonitor.shared.start() } else { BluetoothMonitor.shared.stop() }
        if state[2] { DownloadsMonitor.shared.start() } else { DownloadsMonitor.shared.stop() }
    }

    func start() {
        syncMonitors()
        if prefsObserver == nil {
            prefsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncMonitors(); self?.refreshVisible() }
            }
        }
        if ProcessInfo.processInfo.environment["BEIRAL_DEBUG"] != nil { DebugActivities.install() }
    }

    /// Activities allowed by preferences, in descending priority.
    /// Cached: read repeatedly on every mouse movement.
    @Published private(set) var visible: [LiveActivity] = []

    private func refreshVisible() {
        let on = Preferences.liveActivitiesEnabled
        let new = Self.arrange(all, order: order) { $0.kind.isAllowed(master: on) && !dismissed.contains($0.dismissKey) }
        if new != visible { visible = new }
    }

    /// Activities dismissed with an upward swipe.
    private var dismissed = Set<String>()
    var hasDismissed: Bool { !dismissed.isEmpty }

    /// Dismiss visible activities. Timer completion is dismissed permanently.
    @discardableResult
    func dismiss(_ shown: [LiveActivity]) -> Bool {
        let gone = shown.filter(\.isDismissible)
        guard !gone.isEmpty else { return false }
        for a in gone where a.kind == .timerDone { ActivityControls.stop(a) }
        for a in gone where a.kind != .timerDone { dismissed.insert(a.dismissKey) }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { refreshVisible() }
        return true
    }

    func restoreDismissed() {
        guard !dismissed.isEmpty else { return }
        dismissed = []
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { refreshVisible() }
    }

    /// Restore a dismissed activity without changing its queue position.
    func undismiss(_ id: String) {
        let kept = dismissed.filter { !$0.hasPrefix(id + "|") }
        guard kept != dismissed else { return }
        dismissed = kept
        refreshVisible()
    }

    /// Filter and sort: highest priority first, then earliest arrival.
    nonisolated static func arrange(_ all: [LiveActivity], order: [String: Int], allowed: (LiveActivity) -> Bool) -> [LiveActivity] {
        all.filter(allowed).sorted { ($0.priority, order[$1.id] ?? 0) > ($1.priority, order[$0.id] ?? 0) }
    }

    /// Publish or update an activity. `duration` makes it disappear automatically.
    func post(_ a: LiveActivity, duration: TimeInterval? = nil) {
        guard a.kind.prefKey.map(UserDefaults.standard.bool(forKey:)) ?? true else { return }
        // Identical updates (timer posts twice per second, text changes once) neither redraw the notch nor restart animations.
        if duration == nil, expiry[a.id] == nil, all.first(where: { $0.id == a.id }) == a { return }
        // New transient content (another message in the same conversation) reappears even after dismissal.
        if duration != nil, dismissed.remove(a.dismissKey) != nil { refreshVisible() }
        if order[a.id] == nil { counter += 1; order[a.id] = counter }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            if let i = all.firstIndex(where: { $0.id == a.id }) { all[i] = a } else { all.append(a) }
        }
        expiry[a.id]?.cancel()
        expiry[a.id] = nil
        lifetime[a.id] = duration
        if let duration, holders[a.id, default: []].isEmpty { expire(a.id, after: duration) }
    }

    private func expire(_ id: String, after seconds: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in self?.remove(id) }
        expiry[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Pointer entered or left a transient activity. After leaving, it remains for a few seconds.
    func hold(_ id: String, by owner: AnyObject, _ on: Bool) {
        let who = ObjectIdentifier(owner)
        if on {
            guard lifetime[id] != nil, holders[id, default: []].insert(who).inserted else { return }
            expiry[id]?.cancel(); expiry[id] = nil
        } else {
            guard holders[id]?.remove(who) != nil, holders[id]?.isEmpty == true, let total = lifetime[id] else { return }
            expire(id, after: min(total, 3))
        }
    }

    func remove(_ id: String) {
        expiry[id]?.cancel()
        expiry[id] = nil
        lifetime[id] = nil
        holders[id] = nil
        order[id] = nil
        // Finished: the next activity with the same name is distinct and appears again.
        dismissed = dismissed.filter { !$0.hasPrefix(id + "|") }
        guard all.contains(where: { $0.id == id }) else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { all.removeAll { $0.id == id } }
    }
}

/// Closed notch sizes with an activity.
enum ActivityLayout {
    static var compactExtra: CGFloat { Tunable.closedCompactExtra.value() }
    static var wing: CGFloat { 96 + compactExtra }
    static let cardExtraHeight: CGFloat = 58
    static let approvalExtraHeight: CGFloat = 84
    static var inlineWing: CGFloat { Tunable.closedInlineSide.value() }
    static let peekHeight: CGFloat = 38
    static let peekWidth: CGFloat = 340
    static let bubbleGap: CGFloat = 8

    /// Activity opens a card below the notch. New versions do not fit Inline style and always use a card.
    static func isCard(_ a: LiveActivity, style: ClosedStyle) -> Bool {
        // New versions do not fit Inline; messages follow their selected style.
        if case .update = a.card { return true }
        if case .message = a.card { return true }
        return (a.card != nil && style == .compact) || isCard(a.kind, style: style)
    }

    /// Based only on type: permission requests, plus timer completion and meetings in Compact style.
    static func isCard(_ kind: LiveActivity.Kind, style: ClosedStyle) -> Bool {
        kind == .agentApproval || ((kind == .timerDone || kind == .eventNow) && style == .compact)
    }

    static func size(notch: CGSize, activity: LiveActivity, style: ClosedStyle = .compact) -> CGSize {
        if let card = activity.card, isCard(activity, style: style) {
            switch card {
            case .download: return CGSize(width: max(notch.width + 80, 320), height: notch.height + cardExtraHeight + 8)
            case .video: return CGSize(width: max(notch.width + 180, 400), height: notch.height + cardExtraHeight + 8)
            case .headset: return CGSize(width: max(notch.width + 160, 390), height: notch.height + cardExtraHeight + 8)
            case .update: return CGSize(width: max(notch.width + 140, 380), height: notch.height + cardExtraHeight + 8)
            case .message: return CGSize(width: max(notch.width + 180, 410), height: notch.height + cardExtraHeight + 8)
            case .converted: return CGSize(width: max(notch.width + 140, 380), height: notch.height + cardExtraHeight + 8)
            }
        }
        if activity.kind == .timerDone || activity.kind == .eventNow, style == .compact {
            return CGSize(width: max(notch.width + 60, 300), height: notch.height + cardExtraHeight)
        }
        if activity.kind == .agentApproval {
            return CGSize(width: max(notch.width + 140, 380), height: notch.height + approvalExtraHeight)
        }
        return CGSize(width: notch.width + 2 * (style == .inline ? inlineSide(for: activity.kind) : wing), height: notch.height)
    }

    /// Activities with buttons or thumbnails cannot fit a side narrower than the default.
    static func inlineSide(for kind: LiveActivity.Kind) -> CGFloat {
        switch kind {
        case .timerDone, .eventNow, .recording, .trayFiles, .download: max(inlineWing, Tunable.closedInlineSide.standard)
        default: inlineWing
        }
    }

    static func bubbleDiameter(notch: CGSize) -> CGFloat { notch.height - 4 }
}

/// Shortcuts to trigger activities without real events (only with BEIRAL_DEBUG=1 in the environment).
/// `notifyutil -p beiral.debug.<battery|bluetooth|download|timer|timerdone|clear>` (Darwin notification)
@MainActor
enum DebugActivities {
    private static let names = ["battery", "bluetooth", "download", "timer", "timerdone", "timers2", "timerpause", "pomodoro", "event", "eventnow", "agentinstall", "agentuninstall", "lock", "unlock", "lockscreen", "message", "messagecompact", "fullscreen", "headphones", "hud", "alldisplays", "downloaddone", "headsetcard", "updatecard", "batterylow", "clear", "tour", "news", "update", "menu", "notes", "todos", "droplink", "clipshelf", "tray"]
        + AppModule.allCases.map { "module-\($0.rawValue)" }
        + SettingsPage.allCases.map { "settings-\($0.rawValue)" }
        + ["capture"] + CaptureAction.allCases.map { "capture-\($0.rawValue)" }
        + ["rec-pause", "rec-stop", "rec-restart", "rec-camera"]
    static func install() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        for name in names {
            CFNotificationCenterAddObserver(center, UnsafeRawPointer(bitPattern: 1), { _, _, cfName, _, _ in
                guard let raw = cfName?.rawValue as String? else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { DebugActivities.fire(String(raw.dropFirst("beiral.debug.".count))) } }
            }, "beiral.debug.\(name)" as CFString, nil, .deliverImmediately)
        }
    }
    fileprivate static func fire(_ name: String) {
        let s = LiveActivityService.shared
        switch name {
        case "battery": BatteryMonitor.shared.announce(.pluggedIn, percent: 64)
        case "bluetooth": BluetoothMonitor.shared.announce(name: "AirPods Pro", symbol: "airpodspro")
        case "download": s.post(DownloadsMonitor.activity(name: "ubuntu-26.04-desktop.iso", progress: 0.42, detail: "42%"))
        case "timer": TimerService.shared.start(minutes: 1, name: String(localized: "Test timer"))
        case "timerdone": TimerService.shared.finishFirst()
        case "timers2":
            TimerService.shared.start(minutes: 3, name: String(localized: "Tea"))
            TimerService.shared.startStopwatch(name: String(localized: "Meeting"))
        case "timerpause": if let t = TimerService.shared.timers.first { TimerService.shared.toggle(t.id) }
        case "pomodoro": PomodoroService.shared.toggle()
        case "event": EventCountdownService.shared.debugEvent(in: 70)
        case "eventnow": EventCountdownService.shared.debugEvent(in: -5)
        case "agentinstall": for k in AgentKind.allCases { try? HookInstaller.install(k) }
        case "agentuninstall": for k in AgentKind.allCases { try? HookInstaller.uninstall(k) }
        case "clipshelf": ClipShelfController.shared.toggle()
        // Toggle the module as in Settings.
        case let n where n.hasPrefix("module-"):
            if let module = AppModule(rawValue: String(n.dropFirst("module-".count))) {
                UserDefaults.standard.set(!module.isOn(), forKey: module.prefKey)
            }
        // Open Tray with keyboard focus, as after clicking an item.
        case "tray":
            NotificationCenter.default.post(name: .beiralShowTray, object: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { NotchManager.current?.beginTyping() }
        case "capture": WorkspaceHotKeys.shared.onPress?(.capture)
        case let n where n.hasPrefix("capture-"):
            CaptureAction(rawValue: String(n.dropFirst("capture-".count))).map { CaptureCoordinator.shared.perform($0) }
        case "rec-pause": RecordingController.shared.togglePause()
        case "rec-stop": RecordingController.shared.stop()
        case "rec-restart": RecordingController.shared.restart()
        case "rec-camera": RecordingController.shared.toggleCamera()
        case "lock": LockScreenService.shared.didLock()
        case "unlock": LockScreenService.shared.didLock(); LockScreenService.shared.didUnlock()
        case "lockscreen": LockScreenOverlay.shared.preview()
        // Test notice without a database: check layout, close button, swipe and Reply.
        case "message", "messagecompact":
            s.post(MessagesStore.activity(title: String(localized: "Sample Ana"), text: String(localized: "Are you coming tonight? Bring the charger."), hidden: false,
                                          style: name == "message" ? .card : .compact,
                                          notice: MessageNotice(chat: -1, handle: "+5500000000000", more: 0)),
                   duration: MessageStyle.duration(UserDefaults.standard.integer(forKey: Pref.messageSeconds)))
        // Read the actual battery of the first headphones known to the system.
        case "headphones":
            if let h = AccessoryBattery.headsets().first { BluetoothMonitor.shared.announce(name: h.name, symbol: "airpods", battery: h) }
        case "downloaddone":
            let url = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent(String(localized: "annual-report.pdf"))
            DownloadsMonitor.shared.announceDone(url)
        case "headsetcard":
            BluetoothMonitor.shared.announce(name: "AirPods Pro", symbol: "airpodspro",
                                             battery: .init(name: "AirPods Pro", left: 84, right: 79, caseLevel: 55), card: true)
        case "updatecard": UpdateChecker.shared.announce("9.9.9", force: true)
        case "batterylow": BatteryMonitor.shared.announce(.low, percent: 18)
        case "hud": HUDService.shared.show(HUDEvent(kind: .volume, value: 0.62))
        case "fullscreen": FullscreenMonitor.shared.forced.toggle()
        case "tour": AppWindowController.showTour()
        // Toggle "all displays": demonstrate that the existing notch is not recreated.
        case "alldisplays":
            let all = Preferences.displays == .allScreens
            UserDefaults.standard.set((all ? DisplayChoice.notchScreen : .allScreens).rawValue, forKey: Pref.displays)
        case "menu": (NSApp.delegate as? AppDelegate)?.openStatusMenu()
        case "news": AppWindowController.showNews()
        case "notes": AppWindowController.showNotes()
        case "todos": AppWindowController.showTodos()
        // Same path as dropping a link into Tray, without dragging.
        case "droplink": TrayStore.shared.add(providers: [NSItemProvider(object: URL(string: "https://youtu.be/S2N3tsawsjE")! as NSURL)])
        case "update": UpdateChecker.shared.check(manual: true)
        case _ where name.hasPrefix("settings-"):
            if let page = SettingsPage(rawValue: String(name.dropFirst("settings-".count))) { SettingsWindowController.shared.show(page: page) }
        default:
            EventCountdownService.shared.debugClear()
            TimerService.shared.cancelAll()
            PomodoroService.shared.reset()
            for a in s.all { s.remove(a.id) }
        }
    }
}
