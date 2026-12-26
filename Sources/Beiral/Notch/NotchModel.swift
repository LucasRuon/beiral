import AppKit
import SwiftUI
import Combine

enum Workspace: String, CaseIterable, Identifiable {
    case nook, music, calendar, tray, capture, widgets, messages, agents, terminal
    var id: String { rawValue }
    var title: String {
        switch self {
        case .nook: String(localized: "Home")
        case .music: String(localized: "Music")
        case .calendar: String(localized: "Calendar")
        case .tray: String(localized: "Shelf")
        case .capture: String(localized: "Capture")
        case .widgets: String(localized: "Widgets")
        case .messages: String(localized: "Messages")
        case .agents: String(localized: "Agents")
        case .terminal: String(localized: "Terminal")
        }
    }
    var symbol: String {
        switch self {
        case .nook: "house.fill"
        case .music: "play.fill"
        case .calendar: "calendar"
        case .tray: "tray.fill"
        case .capture: "camera.viewfinder"
        case .widgets: "square.grid.2x2.fill"
        case .messages: "message.fill"
        case .agents: "sparkles"
        case .terminal: "terminal.fill"
        }
    }
    /// Music and Calendar are enabled by default with their own toggles; Terminal is only an area when added to the
    /// menu.
    var isAvailable: Bool { isAvailable(.standard) }

    func isAvailable(_ d: UserDefaults) -> Bool {
        switch self {
        case .tray: AppModule.tray.isOn(d)
        case .messages: AppModule.messages.isOn(d)
        case .agents: AppModule.agents.isOn(d)
        case .music: d.object(forKey: Pref.musicArea) as? Bool ?? true
        case .calendar: d.object(forKey: Pref.calendarArea) as? Bool ?? true
        case .terminal: TerminalMenu.isOn(d)
        case .capture: AppModule.capture.isOn(d) && d.object(forKey: Pref.captureArea) as? Bool ?? true
        case .nook, .widgets: true
        }
    }

    /// Areas with widths in cells; `nil` uses the general width. The player alone is as wide as the default Shelf.
    var widthCells: Double? {
        switch self {
        case .tray: Tunable.trayWidth.value()
        case .music: Tunable.trayWidth.standard
        default: nil
        }
    }
}

/// Remember the user's area before the app opens another one automatically.
struct WorkspaceHome {
    private var detour: (shown: Workspace, home: Workspace)?

    /// The app is about to show `ws` automatically.
    mutating func leave(_ current: Workspace, to ws: Workspace) -> Workspace {
        if current != ws { detour = (ws, current) }   // already there: keep the previous detour, if any
        return ws
    }

    /// Area for the next normal opening. If the user switched areas in the meantime, honor their choice.
    mutating func back(from current: Workspace) -> Workspace {
        defer { detour = nil }
        if let d = detour, d.shown == current { return d.home }
        return current
    }
}

extension EnvironmentValues {
    /// The notch displaying the activity (`nil` in previews).
    @Entry var notchModel: NotchModel?
}

/// State of one notch (one per display).
@MainActor
final class NotchModel: ObservableObject {
    enum State { case closed, open }

    /// Update without recreating the notch when the display merely moves on the desk.
    var geometry: NotchGeometry
    /// Locked open (⌘L or "lock while typing"): moving or clicking outside does not close it.
    @Published var isLocked = false
    /// The pointer is over a closed notch tab (or the card it opened).
    @Published var hoverZone: ClosedZone?
    @Published private(set) var state: State = .closed
    @Published var workspace: Workspace = .nook {
        willSet { if newValue != workspace && isOpen { onAreaWillChange?() } }
        didSet { if workspace != .nook { finishEditing() } }
    }
    /// Width changes with the area: the window records the notch's position to avoid closing under the pointer.
    var onAreaWillChange: (() -> Void)?
    /// Measured area menu width when placed in the header ("In notch").
    @Published var headerMenuWidth: CGFloat = 0
    /// Home edit mode: dim the screen behind the gallery and keep the notch open until ✕, an outside click, or Esc.
    @Published var isEditingNook = false {
        didSet { if !isEditingNook { nookDrag = nil } }
    }
    @Published var nookDrag: NookDrag?
    /// The row as currently displayed, including the widget being dragged.
    var nookRow: [NookItem] { NookLayout.preview(NookStore.shared.visible, drag: nookDrag) }
    /// ✕ or a background click: exit editing and close the notch.
    var onExitEditing: (() -> Void)?
    /// The notch shrinks after editing, possibly leaving the button outside: the window decides whether to keep it
    /// open.
    var onEditFinished: (() -> Void)?
    /// Editing started: the window takes keyboard focus, or Esc would go to the frontmost app.
    var onEditStarted: (() -> Void)?
    /// Lock button and menu: the window handles locking and unlocking.
    var onToggleLock: (() -> Void)?

    /// End editing (✕, Esc, outside click, or area change).
    func finishEditing() {
        guard isEditingNook else { return }
        isEditingNook = false
        onEditFinished?()
    }
    private var home = WorkspaceHome()
    @Published var hoveringClosed = false

    /// Opened by Settings to preview size changes: follow the control without the slow opening spring animation.
    @Published var isPreviewing = false
    /// The closed notch sides are being adjusted: show sample content if they are empty.
    @Published var closedSample = false
    var showsSample: Bool { closedSample && !isOpen && !showsHUD && closedActivity == nil && !showsClosedMusic }

    /// A full-screen app is on this display, so the notch should get out of the way: show only items the user allowed.
    @Published var isFullscreen = false

    private var cancellables = Set<AnyCancellable>()

    init(geometry: NotchGeometry) {
        self.geometry = geometry
        // Republish music changes because the closed notch width depends on them.
        NowPlayingService.shared.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        HUDService.shared.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        LiveActivityService.shared.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        ClosedMusicService.shared.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // The open notch width depends on the row's contents.
        NookStore.shared.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    /// The HUD (volume, brightness, Caps Lock) briefly occupies the closed notch.
    var showsHUD: Bool { !isOpen && hudVisible }
    /// When the notch is open, the HUD becomes a capsule in the header.
    var showsHeaderHUD: Bool { isOpen && hudVisible }
    private var hudVisible: Bool { HUDService.shared.isShowing && allows(.hud) }

    func allows(_ item: FullscreenItem) -> Bool { !isFullscreen || item.isOn() }

    /// Nothing to show over the full-screen app: hide the entire window.
    var isHidden: Bool { isFullscreen && !isOpen && !showsHUD && closedActivity == nil && !showsClosedMusic }

    var isOpen: Bool { state == .open }

    /// Show music in the closed notch (artwork on the left, bars on the right).
    var showsClosedMusic: Bool {
        UserDefaults.standard.bool(forKey: Pref.musicInClosedNotch)
            && allows(.music)
            && NowPlayingService.shared.track != nil && ClosedMusicService.shared.present
    }

    /// Card below the closed notch: the newly changed track, or a summary of the hovered item.
    enum Peek: Equatable {
        case song(title: String, artist: String)
        case activity(LiveActivity)
    }

    var peek: Peek? {
        guard !isOpen, !showsHUD else { return nil }
        let hovering = hoverZone == .leading || hoverZone == .card
        if let a = closedActivity {
            // Recording already shows everything in the strip: a summary would only take up recorded screen space.
            guard Preferences.hoverPeek, a.kind != .recording, !ActivityLayout.isCard(a, style: Preferences.closedStyle) else { return nil }
            return hovering || hoverZone == .trailing ? .activity(a) : nil
        }
        guard showsClosedMusic, let t = NowPlayingService.shared.track,
              hovering || ClosedMusicService.shared.changed else { return nil }
        return .song(title: t.title, artist: t.artist)
    }

    /// Activity occupying the closed notch (hidden while the HUD is visible or the notch is open).
    var closedActivity: LiveActivity? { showsHUD || isOpen ? nil : activities.first }

    /// Activities on this display, in descending priority order.
    private var activities: [LiveActivity] {
        var all = LiveActivityService.shared.visible
        // Without the second bubble, the persistent Shelf shortcut would hide the music.
        if !Preferences.secondBubble && showsClosedMusic { all.removeAll { $0.kind == .trayFiles } }
        return isFullscreen ? all.filter { allows($0.kind.fullscreenItem) } : all
    }

    /// Currently visible content: the notch activity and bubble activity. The rest of the queue does not count.
    var shownActivities: [LiveActivity] {
        guard let first = closedActivity else { return [] }
        let second = hasBubbleRoom ? activities.dropFirst().first : nil
        return [first] + (second.map { [$0] } ?? [])
    }

    /// Music is visible in the notch or bubble, rather than hidden behind activities.
    var musicInSight: Bool {
        showsClosedMusic && (closedActivity == nil || (hasBubbleRoom && activities.count == 1))
    }

    /// The notch has an activity and room for a bubble beside it (the summary card only hides it briefly).
    private var hasBubbleRoom: Bool {
        guard Preferences.secondBubble, let first = closedActivity else { return false }
        return !ActivityLayout.isCard(first, style: Preferences.closedStyle)
    }

    /// Second bubble beside the notch: another activity or, if none, music.
    var bubble: SecondBubble.Content? {
        // A larger card hides the bubble; it returns when the card closes.
        guard Preferences.secondBubble, peek == nil, let first = closedActivity,
              !ActivityLayout.isCard(first, style: Preferences.closedStyle) else { return nil }
        if let a = activities.dropFirst().first { return .activity(a) }
        if showsClosedMusic { return .music(NowPlayingService.shared.artwork) }
        return nil
    }

    /// Identify bubble content to recreate it (and animate again) when it changes.
    var bubbleKey: String {
        switch bubble {
        case .activity(let a): "a-\(a.id)"
        case .music: "music"
        case nil: ""
        }
    }

    /// Bubble rectangle in screen coordinates for the pointer hit area.
    var bubbleRect: NSRect? {
        guard bubble != nil else { return nil }
        let d = ActivityLayout.bubbleDiameter(notch: geometry.notchSize)
        let f = geometry.screen.frame, k = geometry.scale
        let x = f.midX + (closedSize.width / 2 + ActivityLayout.bubbleGap) * k
        return NSRect(x: x, y: f.maxY - (geometry.topGap + d + 2) * k, width: d * k, height: (d + 2) * k)
    }

    var closedSize: CGSize {
        let s = stripSize
        guard peek != nil else { return s }
        return CGSize(width: max(s.width, ActivityLayout.peekWidth), height: s.height + ActivityLayout.peekHeight)
    }

    /// The strip at camera height (the closed notch without the card below).
    var stripSize: CGSize {
        let n = geometry.notchSize
        if showsHUD { return HUDLayout.size(notch: n, style: Preferences.hudStyle, labels: Preferences.hudLabels) }
        if let a = closedActivity { return ActivityLayout.size(notch: n, activity: a, style: Preferences.closedStyle) }
        guard showsClosedMusic || showsSample else { return geometry.idleSize }
        if Preferences.closedStyle == .inline { return CGSize(width: n.width + 2 * ActivityLayout.inlineWing, height: n.height) }
        // A "tab" on each side as tall as the notch.
        return CGSize(width: n.width + 2 * (n.height + 12 + ActivityLayout.compactExtra), height: n.height)
    }

    var openSize: CGSize { CGSize(width: openWidth(for: workspace), height: openHeight(for: workspace)) }

    /// Content Calendar needs to show (0 with no events): its area grows accordingly.
    @Published var calendarContentHeight: CGFloat = 0 {
        // Shrinking above the pointer must not close the notch: use the same tolerance as an area change.
        willSet { if newValue < calendarContentHeight && isOpen && workspace == .calendar { onAreaWillChange?() } }
    }

    /// How far an agent's questions exceed the default height: grow the area by this amount, up to the limit.
    @Published var agentsOverflow: CGFloat = 0 {
        willSet { if newValue < agentsOverflow && isOpen && workspace == .agents { onAreaWillChange?() } }
    }

    static func agentsHeight(overflow: CGFloat, limit: CGFloat) -> CGFloat {
        let base = NotchGeometry.openHeight
        return min(base + overflow.rounded(.up), max(base, min(440, limit)))
    }

    func openHeight(for ws: Workspace) -> CGFloat {
        if ws == .agents { return Self.agentsHeight(overflow: agentsOverflow, limit: geometry.maxOpenHeight) }
        guard ws == .calendar else { return NotchGeometry.openHeight }
        return CalendarLayout.areaHeight(content: calendarContentHeight,
                                         header: max(geometry.notchSize.height, 30),
                                         margin: Tunable.contentMargin.value(),
                                         base: NotchGeometry.openHeight, limit: geometry.maxOpenHeight)
    }

    /// Each area has its own width: Home follows the row, Shelf and Music use cells, and others use the general width.
    func openWidth(for ws: Workspace) -> CGFloat {
        let inHeader = Preferences.showWorkspaceMenu && !Preferences.menuStyle.floats
        // On the right, the lock and HUD need space while visible (the gear alone always fits).
        var trailing: CGFloat = isLocked || showsHeaderHUD ? 28 : 0
        if isLocked { trailing += 36 }
        if showsHeaderHUD { trailing += HeaderHUD.width + 8 }
        let floor = NookLayout.headerFloor(side: max(inHeader ? headerMenuWidth : 0, trailing), notch: geometry.notchSize.width)
        let general = CGFloat(Tunable.openWidth.value())
        if ws == .nook {
            return NookLayout.notchWidth(for: nookRow, limit: geometry.maxOpenWidth,
                                         minimum: general, chosen: Tunable.nookWidth.chosen().map { CGFloat($0) }, headerFloor: floor)
        }
        return NookLayout.areaWidth(cells: ws.widthCells, general: general,
                                    headerFloor: floor, limit: geometry.maxOpenWidth)
    }

    /// An empty closed notch on a display without a cutout: draw a handle (or nothing) in its place.
    var isIdleHandle: Bool {
        !isOpen && !geometry.hasNotch && Preferences.emptyNotch != .full && !showsHUD && closedActivity == nil
            && !showsClosedMusic && !showsSample && peek == nil
    }

    var showsFloatingMenu: Bool { isOpen && Preferences.showWorkspaceMenu && Preferences.menuStyle.floats }
    /// Measured floating menu width, so the hit area does not swallow clicks beside it.
    var floatingMenuWidth: CGFloat = 0

    /// The open notch and optional menu directly below it (screen coordinates). `margin` expands the boundary.
    func openContains(_ p: NSPoint, margin: CGSize = .zero) -> Bool {
        let body = geometry.rect(for: openSize)
        if body.insetBy(dx: -margin.width, dy: -margin.height).contains(p) { return true }
        guard showsFloatingMenu else { return false }
        let w = floatingMenuWidth * geometry.scale, h = MenuStyle.floatingHeight * geometry.scale
        return NSRect(x: body.midX - w / 2, y: body.minY - h, width: w, height: h)
            .insetBy(dx: -margin.width, dy: -margin.height).contains(p)
    }

    var currentSize: CGSize { isOpen ? openSize : closedSize }

    static var openAnimation: Animation {
        .spring(response: 0.42 * Preferences.animationSpeed.factor, dampingFraction: 0.78)
    }
    static var closeAnimation: Animation {
        .spring(response: 0.38 * Preferences.animationSpeed.factor, dampingFraction: 0.95)
    }

    /// `preferred`: false when the caller already chose an area (shortcut), so the starting area does not override it.
    func open(preferred: Bool = true) {
        guard state != .open else { return }
        let back = home.back(from: workspace)
        let wanted = preferred ? Preferences.clipboardStart(inRow: NookStore.shared.visible.contains(.clipboard))
            ?? Preferences.openWorkspace ?? back : back
        let ws = wanted.isAvailable ? wanted : .nook
        if ws != workspace { workspace = ws }
        present()
    }

    /// Right-click the notch to open Home in edit mode.
    func editNook() {
        guard !isFullscreen else { return }
        withAnimation(Self.openAnimation) {
            open(showing: .nook)
            isEditingNook = true
        }
        onEditStarted?()
    }

    /// "Reply" on the card: open the conversation with keyboard focus in the field.
    func reply(to chat: Int64) {
        // In full screen, the card appears only if allowed: treat this click like a click on its body.
        let store = MessagesStore.shared
        if chat >= 0 { store.select(chat); store.replyRequest = chat }
        LiveActivityService.shared.remove("message")
        _ = home.back(from: workspace)
        workspace = .messages
        present()
        onReply?()
    }

    /// The window takes keyboard focus and keeps the notch open while typing.
    var onReply: (() -> Void)?

    /// Open based on the closed notch's content: a new message opens its conversation; an agent (working, done, or
    /// waiting for you) opens Agents. `onBubble`: use the second bubble's content.
    func openFromClosed(onBubble: Bool = false) {
        var source = closedActivity
        if onBubble { if case .activity(let a) = bubble { source = a } else { source = nil } }
        var target: Workspace?
        if let a = source, a.kind == .message, let id = a.target.flatMap(Int64.init) {
            MessagesStore.shared.select(id)
            target = .messages
        } else if source?.kind == .conversion {
            target = .tray
        } else if source?.kind == .agent || source?.kind == .agentApproval {
            target = .agents
        } else if source?.kind == .event || source?.kind == .eventNow {
            // Wherever Calendar is: in the Home row, its own area, or Widgets.
            if NookStore.shared.visible.contains(.calendar) {
                target = .nook
            } else if Workspace.calendar.isAvailable {
                target = .calendar
            } else if UserDefaults.standard.bool(forKey: WidgetKind.calendar.prefKey) {
                UserDefaults.standard.set(WidgetKind.calendar.rawValue, forKey: Pref.widgetSelected)
                target = .widgets
            }
        }
        // The notification's target takes precedence over the preferred area.
        guard let target, state != .open else { return open() }
        _ = home.back(from: workspace)
        workspace = target
        present()
    }

    private func present() {
        guard state != .open else { return }
        if Preferences.hapticOnOpen {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        withAnimation(Self.openAnimation) { state = .open }
    }

    /// Open an app-selected area (drag, video link), or switch to it if already open; the next normal opening returns
    /// to the previous area.
    func open(showing ws: Workspace) {
        let from = state == .closed ? home.back(from: workspace) : workspace
        workspace = home.leave(from, to: ws)
        present()
    }

    func close() {
        guard state != .closed else { return }
        isEditingNook = false
        isLocked = false
        withAnimation(Self.closeAnimation) { state = .closed }
    }

    func toggle() { isOpen ? close() : open() }
}
