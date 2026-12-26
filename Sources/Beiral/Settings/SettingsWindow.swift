import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ServiceManagement

@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    private let router = SettingsRouter()

    /// Opens the requested page; without one, stays on the current page.
    func show(page: SettingsPage? = nil) {
        if let page { router.page = page }
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(router: router)))
            w.title = String(localized: "Beiral Settings")
            w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            w.setContentSize(NSSize(width: 700, height: 520))
            w.isReleasedWhenClosed = false
            w.center()
            window = w
            // Release the window on close so its pages stop checking permissions.
            var token: NSObjectProtocol?
            token = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                if let token { NotificationCenter.default.removeObserver(token) }
                MainActor.assumeIsolated { self?.window = nil }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor
final class SettingsRouter: ObservableObject {
    @Published var page: SettingsPage = .general { didSet { if !moving && oldValue != page { back.append(oldValue); forward = [] } } }
    /// Visited pages for the back and forward buttons.
    @Published private(set) var back: [SettingsPage] = []
    @Published private(set) var forward: [SettingsPage] = []
    private var moving = false

    func goBack() { move(from: \.back, to: \.forward) }
    func goForward() { move(from: \.forward, to: \.back) }

    private func move(from: ReferenceWritableKeyPath<SettingsRouter, [SettingsPage]>, to: ReferenceWritableKeyPath<SettingsRouter, [SettingsPage]>) {
        guard let next = self[keyPath: from].popLast() else { return }
        self[keyPath: to].append(page)
        moving = true
        page = next
        moving = false
    }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, modules, appearance, behavior, shortcuts, displays, music, hud, activities, lock, tray, capture, clipboard, calendar, widgets, messages, agents, permissions, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .modules: String(localized: "Modules")
        case .appearance: String(localized: "Appearance")
        case .shortcuts: String(localized: "Shortcuts")
        case .behavior: String(localized: "Behavior")
        case .displays: String(localized: "Displays")
        case .music: String(localized: "Music")
        case .hud: "HUD"
        case .activities: String(localized: "Live Activities")
        case .lock: String(localized: "Lock Screen")
        case .tray: String(localized: "Shelf")
        case .capture: String(localized: "Capture")
        case .clipboard: String(localized: "Clipboard")
        case .calendar: String(localized: "Calendar")
        case .widgets: String(localized: "Home and Widgets")
        case .messages: String(localized: "Messages")
        case .agents: String(localized: "Agents")
        case .permissions: String(localized: "Permissions")
        case .about: String(localized: "About")
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .modules: "switch.2"
        case .appearance: "paintbrush"
        case .shortcuts: "keyboard"
        case .behavior: "cursorarrow.motionlines"
        case .displays: "display.2"
        case .music: "music.note"
        case .hud: "speaker.wave.2"
        case .activities: "livephoto"
        case .lock: "lock.display"
        case .tray: "tray.fill"
        case .capture: "camera.viewfinder"
        case .clipboard: "doc.on.clipboard"
        case .calendar: "calendar"
        case .widgets: "square.grid.2x2"
        case .messages: "message.fill"
        case .agents: "sparkles"
        case .permissions: "hand.raised"
        case .about: "info.circle"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var router: SettingsRouter
    private var page: SettingsPage { router.page }
    @State private var query = ""

    var body: some View {
        NavigationSplitView {
            let matches = SettingsIndex.search(query)
            List(selection: Binding(get: { router.page }, set: { p in
                // Defer to the next cycle: the list writes during rendering, when publishing has undefined behavior.
                if let p { DispatchQueue.main.async { router.page = p } }
            })) {
                ForEach(matches) { m in
                    VStack(alignment: .leading, spacing: 2) {
                        Label(m.page.title, systemImage: m.page.symbol)
                        if !m.hits.isEmpty {
                            Text(m.hits.prefix(3).joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2).padding(.leading, 28)
                        }
                    }
                    .tag(m.page)
                }
                if matches.isEmpty { Text("No results.").foregroundStyle(.secondary) }
            }
            .searchable(text: $query, placement: .sidebar, prompt: "Search Settings")
            // Enter opens the first matching page.
            .onSubmit(of: .search) { if let first = SettingsIndex.search(query).first { router.page = first.page } }
            .navigationSplitViewColumnWidth(210)
        } detail: {
            Form { pageContent }
                .formStyle(.grouped)
                .navigationTitle(page.title)
                // Without this, one page's scroll position would carry over to the next.
                .id(page)
                .toolbar {
                    ToolbarItemGroup(placement: .navigation) {
                        Button { router.goBack() } label: { Image(systemName: "chevron.left") }
                            .disabled(router.back.isEmpty).help("Back").accessibilityLabel("Back")
                        Button { router.goForward() } label: { Image(systemName: "chevron.right") }
                            .disabled(router.forward.isEmpty).help("Forward").accessibilityLabel("Forward")
                    }
                }
        }
        .frame(minWidth: 680, minHeight: 440)
    }

    @ViewBuilder private var pageContent: some View {
        switch page {
        case .general: GeneralSettings()
        case .modules: ModuleSettings()
        case .appearance: AppearanceSettings()
        case .shortcuts: ShortcutSettings()
        case .behavior: BehaviorSettings()
        case .displays: DisplaySettings()
        case .music: MusicSettings()
        case .hud: HUDSettings()
        case .activities: ActivitySettings()
        case .lock: LockScreenSettings()
        case .tray: TraySettings()
        case .capture: CaptureSettingsPage()
        case .clipboard: ClipboardSettings()
        case .calendar: CalendarSettings()
        case .widgets: WidgetSettings()
        case .messages: MessageSettings()
        case .agents: AgentSettings()
        case .permissions: PermissionSettings()
        case .about: AboutSettings()
        }
    }
}

private struct GeneralSettings: View {
    @AppStorage(Pref.showMenuBarIcon) private var menuIcon = true
    @State private var confirmReset = false

    var body: some View {
        Section("System") {
            LoginItemRows()
            LanguageRows()
            Toggle("Show icon in the menu bar", isOn: $menuIcon)
                .onChange(of: menuIcon) { _, on in
                    (NSApp.delegate as? AppDelegate)?.setMenuBarIconVisible(on)
                }
        }
        Section("Reset and Quit") {
            LabeledContent("Reset All Settings") {
                Button("Reset…", role: .destructive) { confirmReset = true }
            }
            LabeledContent("Quit Beiral") {
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .alert("Reset all settings?", isPresented: $confirmReset) {
            Button("Reset and Relaunch", role: .destructive) { Self.resetAndRelaunch() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Settings go back to their defaults and Beiral relaunches; Terminal sessions are ended. Notes, to-dos, files and history stay, as does what protects your data: clipboard, Messages and their notices, agents and approvals, copied links, update notice and privacy.")
        }
    }

    private static func resetAndRelaunch() {
        // Before deleting anything: "Back to editor" cancels the entire reset.
        guard AppDelegate.confirmDiscardingEdits() else { return }
        // Restore default shortcuts: without returning them to macOS, ⇧⌘3 through 5 would have no handler.
        if SystemShortcuts.isAdopted(), !SystemShortcuts.giveBack() {
            AppDelegate.keepEdits()
            return SystemShortcuts.failed()
        }
        // The cached forecast includes the location, so remove it from disk too.
        WeatherService.shared.use(.none)
        Preferences.resetAll()
        // Services read settings at launch: relaunching applies everything at once.
        do { try Relaunch.reopenAfterExit() } catch {
            NSAlert(error: error).runModal()
            return
        }
        NSApp.terminate(nil)
    }
}

private struct BehaviorSettings: View {
    @AppStorage(Pref.openOnHover) private var hover = true
    @AppStorage(Pref.openDelay) private var openDelay = 0.0
    @AppStorage(Pref.closeDelay) private var closeDelay = 0.18
    @AppStorage(Pref.hapticOnOpen) private var haptic = true
    @AppStorage(Pref.keepOpenTyping) private var typing = true
    @AppStorage(Pref.openWorkspace) private var openWorkspace = Workspace.nook.rawValue
    @AppStorage(Pref.clipboardHistory) private var clipboardHistory = true
    @AppStorage(Pref.gesturesVertical) private var vertical = true
    @AppStorage(Pref.gesturesHorizontal) private var horizontal = true
    @AppStorage(Pref.gesturesInvert) private var invert = false
    @AppStorage(Pref.lockWhileTyping) private var lockTyping = false
    @AppStorage(Pref.hoverPeek) private var hoverPeek = true
    @AppStorage(Pref.autoUnhide) private var autoUnhide = true

    var body: some View {
        Section("Opening and Closing") {
            Picker("When opening, show", selection: $openWorkspace) {
                Text("The last area used").tag(Pref.lastWorkspace)
                // A disabled area disappears from the list unless it is selected.
                ForEach(Workspace.allCases.filter { $0 == .terminal || $0.isAvailable || $0.rawValue == openWorkspace }) {
                    Text($0.title).tag($0.rawValue)
                }
                if clipboardHistory || openWorkspace == Pref.openClipboard {
                    Text("Clipboard").tag(Pref.openClipboard)
                }
            }
            // Outside the Home row, the widget in the Widgets area displays history.
            .onChange(of: openWorkspace) { _, new in
                if new == Pref.openClipboard { UserDefaults.standard.set(true, forKey: WidgetKind.clipboard.prefKey) }
            }
            Toggle("Open on hover", isOn: $hover)
            LabeledContent("Delay before opening") {
                Slider(value: $openDelay, in: 0...1, step: 0.05) { EmptyView() }
                Text("\(openDelay, specifier: "%.2f") s").monospacedDigit().frame(width: 52)
            }
            .disabled(!hover)
            LabeledContent("Stays open after leaving") {
                // No `step`: 200 tick marks would cover the control. Round to hundredths (default: 0.18 s).
                Slider(value: Binding(get: { closeDelay }, set: { closeDelay = ($0 * 100).rounded() / 100 }), in: 0...2) { EmptyView() }
                Text("\(closeDelay, specifier: "%.2f") s").monospacedDigit().frame(width: 52)
            }
            Toggle("Haptic feedback on opening and on dropping files", isOn: $haptic)
        }
        Section("Gestures (two fingers over the notch)") {
            Toggle("Swipe down to open, up to close", isOn: $vertical)
            Toggle("Swipe sideways to change track", isOn: $horizontal)
            Toggle("Invert sides", isOn: $invert).disabled(!horizontal)
            Text("With the notch closed, swiping up dismisses the music and notices; swiping down brings them back. Swiping left skips to the next track. Over a scrolling list, the swipe only scrolls.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Closed Notch") {
            Toggle("Show a summary when hovering the sides", isOn: $hoverPeek)
            Text("Over the artwork or a notice, the name appears; over the bars, the pause button. The middle, at the camera cutout, still opens the notch.")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("Bring dismissed music back when the track changes", isOn: $autoUnhide)
        }
        Section("Typing") {
            Toggle("Don’t close while I’m typing", isOn: $typing)
            Toggle("Lock the notch while I’m typing", isOn: $lockTyping)
            Text("While locked, it doesn’t close even with a click outside. ⌘L, the padlock in the header or a right-click on the notch lock and unlock it; Esc in a field also closes it.")
                .font(.callout).foregroundStyle(.secondary)
            Text("After the first letter in a notch field, it stays open even with the pointer outside. It closes when you click outside, switch to another window or press Esc (in Terminal, Esc goes to Terminal).")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct DisplaySettings: View {
    @AppStorage(Pref.displays) private var displays = DisplayChoice.allScreens.rawValue
    @AppStorage(Pref.fullscreenMode) private var fullscreen = FullscreenMode.notch.rawValue
    @AppStorage(Pref.islandMode) private var island = IslandMode.auto.rawValue
    @State private var screens = NSScreen.screens

    private var chosen: Set<String> { Preferences.chosenDisplays }

    /// Automatic shows the behavior used on the main display.
    private var previewIsland: Bool {
        switch IslandMode(rawValue: island) ?? .auto {
        case .always: true
        case .never: false
        case .auto: NSScreen.screens.first.map { NotchGeometry(screen: $0).isIsland } ?? false
        }
    }

    private func binding(for screen: NSScreen) -> Binding<Bool> {
        Binding(
            get: { screen.stableID.map(chosen.contains) ?? false },
            set: { on in
                guard let id = screen.stableID else { return }
                var ids = chosen
                if on { ids.insert(id) } else { ids.remove(id) }
                UserDefaults.standard.set(ids.sorted(), forKey: Pref.chosenDisplays)
                screens = NSScreen.screens  // force the indicator to refresh
            })
    }

    var body: some View {
        Section("Where to Show the Notch") {
            Picker("Displays", selection: $displays) {
                ForEach(DisplayChoice.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.radioGroup)
        }
        Section("Connected displays") {
            ForEach(screens, id: \.self) { s in
                if displays == DisplayChoice.chosen.rawValue {
                    Toggle(isOn: binding(for: s)) {
                        VStack(alignment: .leading) {
                            Text(s.localizedName)
                            Text(Self.kind(of: s)).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    LabeledContent(s.localizedName, value: Self.kind(of: s))
                }
            }
            if displays == DisplayChoice.chosen.rawValue {
                Text("Check the displays that will have the notch. With none checked, the main display is used.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        Section("Full Screen") {
            Picker("Keep the notch over full-screen apps", selection: $fullscreen) {
                ForEach(FullscreenMode.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Text("\((FullscreenMode(rawValue: fullscreen) ?? .notch).caption) Applies per display: only the display where the app is in full screen counts.")
                .font(.callout).foregroundStyle(.secondary)
        }
        if fullscreen != FullscreenMode.all.rawValue {
            Section("Show even in full screen") {
                ForEach(FullscreenItem.allCases) { FullscreenToggle(item: $0) }
                Text("An item that is on appears over the app only while it lasts; in full screen the notch doesn’t open on hover, only on click. With permission requests off, the agent asks in its own terminal.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        Section("Notch Shape") {
            IslandPreview(island: previewIsland)
            Picker("Camera island", selection: $island) {
                ForEach(IslandMode.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Text("The island is the notch detached from the edge, with rounded corners. In Automatic it appears on displays whose camera is an island; on external displays, choose “Always island” if you prefer that look.")
                .font(.callout).foregroundStyle(.secondary)
        }
        NotchlessSettings()
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screens = NSScreen.screens
        }
    }

    private static func kind(of s: NSScreen) -> String {
        s.safeAreaInsets.top > 0 ? String(localized: "with notch") : String(localized: "no notch")
    }
}

private struct FullscreenToggle: View {
    let item: FullscreenItem
    @AppStorage private var on: Bool

    init(item: FullscreenItem) {
        self.item = item
        _on = AppStorage(wrappedValue: item.defaultValue, item.prefKey)
    }

    var body: some View { Toggle(item.title, isOn: $on) }
}

/// Music and Calendar: enable the area in the menu and open the notch directly to it.
struct AreaSettings: View {
    let area: Workspace
    let text: String
    @AppStorage private var shown: Bool
    @AppStorage(Pref.openWorkspace) private var openWorkspace = Workspace.nook.rawValue

    init(area: Workspace, key: String, text: String) {
        self.area = area
        self.text = text
        _shown = AppStorage(wrappedValue: true, key)
    }

    var body: some View {
        Section("Area in the notch") {
            Toggle("Show \(area.title) in the areas menu", isOn: $shown)
            // Only one area can be the starting point: deselecting returns to Home.
            Toggle("Open the notch on \(area.title)", isOn: Binding(
                get: { openWorkspace == area.rawValue },
                set: { openWorkspace = $0 ? area.rawValue : Workspace.nook.rawValue }))
                .disabled(!shown)
            Text(text).font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct MusicSettings: View {
    @AppStorage(Pref.musicInClosedNotch) private var closedMusic = true
    @AppStorage(Pref.songPeek) private var songPeek = true
    @AppStorage(Pref.hideMusicWhenFront) private var hideWhenFront = false
    @AppStorage(Pref.inactivityTimeout) private var timeout = 10.0
    @AppStorage(Pref.realtimeSpectrum) private var spectrum = false
    @AppStorage(Pref.mediaSource) private var source = MediaSource.system.rawValue
    @AppStorage(Pref.playerAction) private var action = PlayerAction.shuffle.rawValue
    @AppStorage(Pref.lyrics) private var lyrics = false
    @AppStorage(Pref.playerLayout) private var layout = PlayerLayout.expanded.rawValue
    @State private var hasPermission = SpectrumAnalyzer.hasPermission
    /// macOS only prompts once: after the first request, use System Settings.
    @AppStorage(Pref.screenAudioAsked) private var asked = false

    var body: some View {
        AreaSettings(area: .music, key: Pref.musicArea,
                     text: String(localized: "The player on its own, in a menu area, with the same layout and media source as Home."))
        Section("Now Playing") {
            Toggle("Show music with the notch closed", isOn: $closedMusic)
            Toggle("Show the title when the track changes", isOn: $songPeek).disabled(!closedMusic)
            Toggle("Hide when the music app is in front", isOn: $hideWhenFront).disabled(!closedMusic)
            LabeledContent("After pausing, disappear in") {
                Slider(value: $timeout, in: 0...60, step: 1) { EmptyView() }
                Text("\(Int(timeout)) s").monospacedDigit().frame(width: 52)
            }
            .onChange(of: timeout) { _, _ in ClosedMusicService.shared.timeoutChanged() }
            .disabled(!closedMusic)
            Text("Works with any player that shows up in macOS “Now Playing” (Spotify, Apple Music, browsers, VLC…). Swipe two fingers sideways, over the player or the closed notch, to change tracks.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Player") {
            Picker("Media source", selection: $source) {
                ForEach(MediaSource.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Picker("Player layout", selection: $layout) {
                ForEach(PlayerLayout.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Picker("Extra button", selection: $action) {
                ForEach(PlayerAction.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Text("With Spotify or Apple Music, Beiral shows only that app, through Apple Events. The extra button appears where the player allows it: shuffle and repeat in Music and Spotify, like in Music. The first time, macOS asks for the Automation permission.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Lyrics") {
            Toggle("Show synced lyrics", isOn: $lyrics)
            Text("With this on, the title, artist, album and duration of the song in the player are sent to LRCLIB (lrclib.net), a community lyrics database. In browsers and other non-music players, only what reports the album is sent (ordinary videos don’t). When there are lyrics, an “L” appears next to the title.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("On the Closed Notch") {
            VisualizationOptions()
        }
        .disabled(!closedMusic)
        Section("Music bars") {
            Toggle("Real-time audio spectrum", isOn: $spectrum)
            if spectrum && !hasPermission {
                HStack {
                    Label("The Screen & System Audio Recording permission is missing.", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                    Spacer()
                    if asked {
                        Button("Open Settings") { NSWorkspace.shared.open(AppPermission.screenAudio.settingsURL) }
                    } else {
                        Button("Grant") {
                            AppPermission.screenAudio.request()
                            hasPermission = SpectrumAnalyzer.hasPermission
                        }
                    }
                }
            }
            Text("The bars then follow the actual sound, capturing system audio only while music is playing and the notch is visible (it stops with a full-screen app). Without the permission, or with the option off, they use a simulated animation. After granting it, relaunch Beiral.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .onAppear { hasPermission = SpectrumAnalyzer.hasPermission }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasPermission = SpectrumAnalyzer.hasPermission
        }
    }
}

private struct VisualizationOptions: View {
    @AppStorage(Pref.musicVisual) private var visual = MusicVisual.bars.rawValue
    @AppStorage(Pref.visualColors) private var colors = true
    @AppStorage(Pref.artworkRadius) private var radius = 5.0
    @ObservedObject private var gifs = GIFStore.shared
    @State private var error: String?

    var body: some View {
        let kind = MusicVisual(rawValue: visual) ?? .bars
        let gif = gifs.image
        VisualizationPreview(visual: kind, radius: radius, gif: gif)
        Picker("Visualizer", selection: $visual) {
            ForEach(MusicVisual.allCases) { Text($0.title).tag($0.rawValue) }
        }
        if kind == .gif {
            LabeledContent("Your GIF") {
                HStack {
                    Text(gif == nil ? "None (keeps the bars)" : "Chosen").foregroundStyle(.secondary)
                    Button("Choose…", action: choose)
                    if gif != nil { Button("Remove") { try? FileManager.default.removeItem(at: CustomGIF.url); gifs.reload() } }
                }
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
        } else {
            Toggle("Use the artwork color", isOn: $colors)
        }
        LabeledContent("Artwork corners") {
            Slider(value: $radius, in: 0...12, step: 1) { EmptyView() }
            Text("\(Int(radius))").monospacedDigit().frame(width: 52)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.gif]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try CustomGIF.install(url); error = nil } catch { self.error = error.localizedDescription }
        gifs.reload()
    }
}

private struct HUDSettings: View {
    @AppStorage(Pref.hudEnabled) private var enabled = true
    @AppStorage(Pref.hudStyle) private var style = HUDStyle.classic.rawValue
    @AppStorage(Pref.hudLabels) private var labels = true
    @AppStorage(Pref.hudColors) private var colors = true
    @AppStorage(Pref.hudAllScreens) private var allScreens = false
    @AppStorage(Pref.volumeSound) private var sound = VolumeSound.system.rawValue
    @AppStorage(Pref.hudVolume) private var volume = true
    @AppStorage(Pref.hudBrightness) private var brightness = true
    @AppStorage(Pref.hudCapsLock) private var caps = true
    @AppStorage(Pref.hudReplaceSystem) private var replace = false
    @State private var trusted = HUDService.hasAccessibility

    var body: some View {
        Section("HUD in the Notch") {
            Toggle("Show volume, brightness and Caps Lock in the notch", isOn: $enabled)
            HUDPreview(style: HUDStyle(rawValue: style) ?? .classic, labels: labels)
                .opacity(enabled ? 1 : 0.4)
            Picker("Style", selection: $style) {
                ForEach(HUDStyle.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .disabled(!enabled)
            Text("Classic opens a segmented bar below the notch; Inline uses the sides of the notch, at camera height. With the notch open, the HUD appears in the header.")
                .font(.callout).foregroundStyle(.secondary)
            if style == HUDStyle.inline.rawValue {
                Toggle("Write Volume, Brightness and Caps Lock next to the icon", isOn: $labels).disabled(!enabled)
            }
            Toggle("Colors in the volume bar", isOn: $colors).disabled(!enabled)
            Toggle("Show on all displays", isOn: $allScreens).disabled(!enabled)
            SettingsText(String(localized: "When off, the HUD appears only on displays that have the Beiral notch (Settings > Displays)."))
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("What to Show") {
            Toggle("Volume", isOn: $volume)
            Toggle("Brightness", isOn: $brightness)
            Toggle("Caps Lock", isOn: $caps)
        }
        .disabled(!enabled)
        Section("System HUD") {
            Toggle("Replace the macOS HUD", isOn: $replace)
                .onChange(of: replace) { _, on in
                    if on && !HUDService.hasAccessibility { HUDService.requestAccessibility() }
                }
                .disabled(!enabled)
            if replace && enabled && !trusted {
                HStack {
                    Label("The Accessibility permission is missing.", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                    Spacer()
                    Button("Grant") {
                        HUDService.requestAccessibility()
                        trusted = HUDService.hasAccessibility
                    }
                }
            }
            Picker("Sound when changing the volume", selection: $sound) {
                ForEach(VolumeSound.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .disabled(!enabled || !replace)
            Text("“Like macOS” follows System Settings > Sound. Holding ⇧ while changing the volume inverts the choice for that press. At zero, the sound is muted.")
                .font(.callout).foregroundStyle(.secondary)
            Text("With the permission, Beiral intercepts the volume, mute and brightness keys (⇧⌥ together take smaller steps) and the macOS HUD stops appearing. Without it, the notch still shows the HUD, but along with the system one.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .task {
            // macOS does not notify permission changes: check again while the page is open.
            while !Task.isCancelled {
                trusted = HUDService.hasAccessibility
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

private struct PermissionSettings: View {
    var body: some View {
        Section {
            Text("All of them are optional: each one only unlocks the feature described. macOS asks once; after a denial, the change is made in System Settings. Some only take effect after relaunching Beiral.")
                .font(.callout).foregroundStyle(.secondary)
            PermissionRows()
        }
        Section {
            Button("View the Welcome Tour") { AppWindowController.showTour() }
        }
    }
}

/// What the About page states about the app, besides the version.
enum AboutInfo {
    static let license = "MIT"
    static let website = URL(string: "https://lucasruon.github.io/beiral/")!
    static let repository = URL(string: "https://github.com/\(UpdateChecker.repository)")!
}

private struct AboutSettings: View {
    @AppStorage(Pref.updateCheck) private var updates = true
    @AppStorage(Pref.updateSkipped) private var skipped = ""
    @ObservedObject private var checker = UpdateChecker.shared

    var body: some View {
        Section {
            LabeledContent("Version", value: AppVersion.current)
            Text("A handy area in the notch for files, notes and the day’s activities.")
                .foregroundStyle(.secondary)
            Button("What’s New") { AppWindowController.showNews() }
            LabeledContent("License", value: AboutInfo.license)
            Link("Website", destination: AboutInfo.website)
            Link("Source Code on GitHub", destination: AboutInfo.repository)
        }
        Section("Updates") {
            Toggle("Notify me when there is a new version", isOn: $updates)
                .onChange(of: updates) { _, _ in checker.preferenceChanged() }
            if updates { ActivitiesOffNotice(what: String(localized: "the new version only shows up here and in the menu bar")) }
            LabeledContent {
                Button("Check Now") { checker.check() }.disabled(!updates || checker.state == .checking)
            } label: {
                status
            }
            if checker.available != nil, let message = checker.failureMessage { Text(message).foregroundStyle(.secondary) }
            if !skipped.isEmpty {
                LabeledContent("Version \(skipped) no longer appears in the notch") {
                    Button("Notify Again") {
                        skipped = ""
                        UserDefaults.standard.removeObject(forKey: Pref.updateNotified)
                        checker.preferenceChanged()
                    }
                }
            }
            if checker.available != nil {
                LabeledContent("To update, run in Terminal") {
                    Button("Copy Command") {
                        NSPasteboard.general.clearForOwnWrite()
                        NSPasteboard.general.setString(UpdateChecker.updateCommand, forType: .string)
                    }
                }
                Text(UpdateChecker.updateCommand).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            }
            Text("Once a day Beiral checks the latest public release on GitHub without sending usage data. It doesn’t download or install anything.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Privacy") {
            Text("Beiral collects no usage data and has no server of its own. It only uses the internet to fetch the music artwork when the player gives just the address, to download the video you ask for (yt-dlp), to fetch the Weather widget forecast from Open-Meteo (if you turn it on), the song lyrics and the previews of the links you copy (if you turn them on) and to check for a new version on GitHub. What your shortcuts, scripts and Terminal do is up to you.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var status: some View {
        switch checker.state {
        case .available(let v):
            Label("Version \(v) available", systemImage: "arrow.down.circle.fill").foregroundStyle(.blue)
        case .checking: Text("Checking…")
        case .upToDate: Text("You’re on the latest version.")
        case .failed(let why): Text(why).foregroundStyle(.orange)
        case .idle:
            Text(checker.lastCheck.map { "Last checked: \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Not checked yet")
                .foregroundStyle(.secondary)
        }
    }
}

private struct ActivitySettings: View {
    @AppStorage(Pref.liveActivities) private var enabled = true
    @AppStorage(Pref.laBattery) private var battery = true
    @AppStorage(Pref.laBluetooth) private var bluetooth = false
    @AppStorage(Pref.laDownloads) private var downloads = false
    @AppStorage(Pref.laTimer) private var timer = true
    @AppStorage(Pref.bluetoothCard) private var headsetCard = true
    @AppStorage(Pref.secondBubble) private var bubble = true
    @AppStorage(Pref.musicInClosedNotch) private var musicClosed = true
    @AppStorage(Pref.closedStyle) private var closedStyle = ClosedStyle.compact.rawValue
    @State private var minutes = 5.0
    @ObservedObject private var timerService = TimerService.shared

    var body: some View {
        Section("Live Activities") {
            Toggle("Show activities in the notch", isOn: $enabled)
            ActivityPreview(activity: ActivityPreview.battery, style: ClosedStyle(rawValue: closedStyle) ?? .compact, bubble: bubble)
                .opacity(enabled ? 1 : 0.4)
            Toggle("Second bubble next to the notch", isOn: $bubble).disabled(!enabled)
            Text("When two things are happening (for example, a download and music), the second one comes out of the notch as a bubble.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("What to Show") {
            Toggle("Battery (charger, full charge, low battery)", isOn: $battery)
            Toggle("Headphones and Bluetooth accessories (AirPods…)", isOn: $bluetooth)
            if bluetooth { BluetoothDeniedNotice() }
            Toggle("Downloads (Safari, Chrome, Firefox, Arc…)", isOn: $downloads)
            Toggle("Running timers and stopwatch", isOn: $timer)
            Toggle("Music playing on the closed notch", isOn: $musicClosed)
        }
        .disabled(!enabled)
        Section("Battery") {
            BatteryOptions()
        }
        .disabled(!enabled || !battery)
        Section("Headphones") {
            Toggle("Card with the battery level on connect, which then collapses", isOn: $headsetCard)
            Text("The macOS notice still appears: there is no public way for an app to hide it. The Inline style has no card.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .disabled(!enabled || !bluetooth)
        Section("Downloads") {
            DownloadOptions(browserOn: enabled && downloads)
        }
        Section("Timers") {
            HStack {
                Stepper(value: $minutes, in: 1...180, step: 1) { Text("\(Int(minutes)) min") }
                Spacer()
                Button("Stopwatch") { timerService.startStopwatch() }.disabled(timerService.isFull)
                Button("Start") { timerService.start(minutes: minutes) }.disabled(timerService.isFull)
            }
            if !timerService.timers.isEmpty {
                LabeledContent("\(timerService.timers.count) in the notch") {
                    Button("Stop All") { timerService.cancelAll() }
                }
            }
            Text("Names, custom durations and the ruler are in the Timers widget. Hover the time next to the closed notch to pause or cancel. When it ends, a card opens under the notch with Stop and Repeat, even with the countdown off.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section {
            Text("When you turn on Downloads or Headphones, macOS asks for the matching permission. Downloads reads only the names and sizes of the temporary files in the folder; Headphones uses the system Bluetooth and shows the battery when macOS reports it (AirPods, Beats and some other headphones).")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct BatteryOptions: View {
    @AppStorage(Pref.batteryPlugged) private var plugged = true
    @AppStorage(Pref.batteryUnplugged) private var unplugged = true
    @AppStorage(Pref.batteryFull) private var full = true
    @AppStorage(Pref.batteryLowWarn) private var lowWarn = true
    @AppStorage(Pref.batteryLow) private var low = 20

    var body: some View {
        Toggle("When the charger is connected", isOn: $plugged)
        Toggle("When the charger is disconnected", isOn: $unplugged)
        Toggle("When the charge reaches 100%", isOn: $full)
        Toggle("When the battery gets low", isOn: $lowWarn)
        Stepper("Low battery from \(low)%", value: $low, in: 5...50, step: 5).disabled(!lowWarn)
    }
}

private struct DownloadOptions: View {
    /// Browser downloads. The card also applies to videos downloaded by link, which are independent of them.
    let browserOn: Bool
    @AppStorage(Pref.downloadStyle) private var style = DownloadStyle.ring.rawValue
    @AppStorage(Pref.downloadCard) private var card = true
    @AppStorage(Pref.downloadReveal) private var reveal = true
    @AppStorage(Pref.closedStyle) private var closedStyle = ClosedStyle.compact.rawValue

    var body: some View {
        let current = DownloadStyle(rawValue: style) ?? .ring
        ActivityPreview(activity: ActivityPreview.download, style: ClosedStyle(rawValue: closedStyle) ?? .compact)
        Picker("Next to the notch", selection: $style) {
            ForEach(DownloadStyle.allCases) { Text($0.title).tag($0.rawValue) }
        }
        .pickerStyle(.segmented)
        .disabled(!browserOn)
        Text("\(current.caption). The percentage and time remaining depend on the browser reporting the total size (Safari does); without it, the size downloaded so far is shown.")
            .font(.callout).foregroundStyle(.secondary)
        Toggle("Card when a download or link video finishes", isOn: $card)
        Toggle("Click the card to show the file in Finder", isOn: $reveal).disabled(!card || !browserOn)
    }
}

private struct TraySettings: View {
    @AppStorage(Pref.trayDoubleCopy) private var doubleCopy = false
    @AppStorage(Pref.trayShortcutGestures) private var gestures = true
    @AppStorage(Pref.traySkipKey) private var skipKey = DragSkipKey.function
    @AppStorage(Pref.trayDragFormat) private var dragFormat = DragFormat.none
    @State private var ignoredApps = DragRules.ignored()
    @State private var pdfState = PDFService().state
    @State private var pdfError: String?
    @AppStorage(Pref.trayOpenOnDrag) private var openOnDrag = true
    @AppStorage(Pref.trayPocket) private var pocket = true
    @AppStorage(Pref.trayVideoDownload) private var video = true
    @AppStorage(Pref.videoQuality) private var videoQuality = VideoQuality.auto
    @AppStorage(Pref.videoFolder) private var videoFolder = ""
    @AppStorage(Pref.videoAutoTrim) private var autoTrim = false
    @ObservedObject private var videos = VideoHistory.shared
    @AppStorage(Pref.trayMenuBadge) private var badge = true
    @AppStorage(Pref.trayList) private var asList = false
    @AppStorage(Pref.trayBeside) private var beside = false
    @AppStorage(Pref.trayBesideStyle) private var besideStyle = TrayBesideStyle.count
    @AppStorage(Pref.pocketInstant) private var instant = false
    @AppStorage(Pref.pocketSensitivity) private var sensitivity = ShakeSensitivity.normal
    @AppStorage(Pref.pocketAutoHide) private var autoHide = false
    @AppStorage(Pref.pocketShortcut) private var shortcut = true
    @AppStorage(Pref.pocketMultiple) private var multiple = false
    @AppStorage(Pref.pocketRestore) private var restore = true
    @AppStorage(Pref.pocketSync) private var sync = false
    @ObservedObject private var pockets = PocketStore.shared
    @AppStorage(Pref.convertQuality) private var quality = FileConverter.Quality.high
    @ObservedObject private var store = TrayStore.shared

    private func setIgnored(_ apps: [String]) {
        ignoredApps = apps
        UserDefaults.standard.set(apps, forKey: Pref.trayIgnoredApps)
    }

    private func addIgnoredApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = String(localized: "Ignore")
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier,
              !ignoredApps.contains(id) else { return }
        setIgnored(ignoredApps + [id])
    }

    private func appName(_ id: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { FileManager.default.displayName(atPath: $0.path) } ?? id
    }

    var body: some View {
        Section("Shelf") {
            Toggle("Open the Shelf when files are dragged to the notch", isOn: $openOnDrag)
            Toggle("Show the file count in the menu bar", isOn: $badge)
            Toggle("Show the files next to the closed notch", isOn: $beside)
            if beside {
                Picker("Next to the notch", selection: $besideStyle) {
                    ForEach(TrayBesideStyle.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("Icon and counter shows how many files the Shelf holds. Thumbnails shows the first three, which you can drag from there.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Picker("View files as", selection: $asList) {
                Text("Grid").tag(false)
                Text("List").tag(true)
            }
            .pickerStyle(.segmented)
            LabeledContent("Stored files", value: "\(store.items.count)")
            Button("Show Folder in Finder") { NSWorkspace.shared.open(store.directory) }
            Text("Files dropped on the Shelf are copied into Beiral’s folder; the originals aren’t moved. Links and text become web shortcuts and TXT files, and come out as link and text again when dragged. Files dropped together form a stack. Click to select (AirDrop and Convert act on the selected ones, or on all); double-click opens; right-click pins, stacks, splits, renames and compresses. Empty leaves the pinned ones, and the undo button brings back the last removed.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Dragging") {
            Picker("While holding this key, dragging opens neither the notch nor a Basket", selection: $skipKey) {
                ForEach(DragSkipKey.allCases) { Text($0.title).tag($0) }
            }
            Picker("When dragging an image out, also offer", selection: $dragFormat) {
                ForEach(DragFormat.allCases) { Text($0.title).tag($0) }
            }
            LabeledContent("Apps in which dragging opens nothing") {
                Button("Add App…") { addIgnoredApp() }
            }
            ForEach(ignoredApps, id: \.self) { id in
                LabeledContent(appName(id)) {
                    Button("Remove") { setIgnored(ignoredApps.filter { $0 != id }) }
                }
            }
        }
        Section("Size") {
            TunableSlider(String(localized: "Shelf width"), .trayWidth, preview: .area(.tray)) { String(localized: "\(Int($0.rounded())) cells") }
            Text("The Shelf width doesn’t depend on the Home widgets. With the areas menu set to “In the notch”, it never gets narrower than the menu needs.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Convert") {
            Picker("Quality", selection: $quality) {
                ForEach(FileConverter.Quality.allCases) { Text($0.title).tag($0) }
            }
            Text("Images, PDF, documents (DOCX, DOC, RTF, ODT, TXT), audio and video, all on your Mac. Medium and Small shrink images and videos, so you can convert a file to the same format just to make it smaller. WebP and GIF use cwebp and ffmpeg, if already installed.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Basket") {
            Toggle("Shaking what I’m dragging opens a Basket", isOn: $pocket)
            Toggle("Appear as soon as I start dragging", isOn: $instant).disabled(!pocket)
            Picker("Shake sensitivity", selection: $sensitivity) {
                ForEach(ShakeSensitivity.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(!pocket || instant)
            Toggle("Shortcut \(ShortcutAction.pocket.label) to open, hide and bring back", isOn: $shortcut)
            Toggle("Minimize by itself after 8 seconds without the pointer", isOn: $autoHide)
                .onChange(of: autoHide) { _, _ in PocketController.shared.autoHideChanged() }
            Toggle("Allow several Baskets at once", isOn: $multiple)
            Toggle("Restore Baskets when Beiral opens", isOn: $restore)
            Toggle("Copy into the Shelf what goes into a Basket", isOn: $sync)
            LabeledContent("\(pockets.minimized.count) minimized Basket(s)") {
                Button("Show") { PocketController.shared.showAll() }.disabled(pockets.minimized.isEmpty)
                Button("Close All", role: .destructive) { pockets.closeAll() }.disabled(pockets.filled.isEmpty)
            }
            Text("The Basket moves nothing: it keeps the path of the files so you can drop them later. Closing the Basket leaves the originals where they are.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Ways In") {
            Toggle("⌘C twice in a row stores in the Shelf", isOn: $doubleCopy)
            Toggle("On the Shelf shortcut (\(ShortcutAction.tray.label)): double-tap stores what was copied; holding restores the last removed",
                   isOn: $gestures)
            Toggle("“Beiral” in the PDF menu of print dialogs", isOn: Binding(
                get: { pdfState == .installed },
                set: { on in
                    do { if on { try PDFService().install() } else { try PDFService().remove() }; pdfError = nil }
                    catch { pdfError = error.localizedDescription }
                    pdfState = PDFService().state
                }))
            if let pdfError { Text(pdfError).font(.callout).foregroundStyle(.orange) }
            Text("You can also use Share > Beiral, “Open With > Beiral” in Finder, the Services menu (“Add to Beiral Shelf”) and the Shelf’s + button (paste or import from iPhone or iPad). For Beiral to appear in Share, turn it on once in System Settings > General > Login Items & Extensions > Sharing.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Keyboard in the Shelf") {
            Text("After clicking an item: Space shows Quick Look, ↩ opens, ⌘C copies, ⌘V pastes in, ⌘A selects all, Delete moves to Trash, ⌘Z restores, the arrows move (with ⇧, extend) and Esc clears the selection.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Download Video from Copied Link") {
            Toggle("Offer the download when a video link is copied", isOn: $video)
            if VideoDownloader.ytdlp == nil {
                Label("yt-dlp isn’t installed on this Mac; without it the offer doesn’t appear.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
            Picker("Quality", selection: $videoQuality) {
                ForEach(VideoQuality.available(ffmpeg: VideoTrimmer.ffmpeg != nil)) { Text($0.title).tag($0) }
            }
            LabeledContent("Save to") {
                HStack {
                    Text(videoFolder.isEmpty ? String(localized: "Downloads") : (videoFolder as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle).help(videoFolder.isEmpty ? VideoFolder.downloads.path : videoFolder)
                    Button("Choose…") { VideoFolder.choose() }
                    if !videoFolder.isEmpty { Button("Use Downloads") { videoFolder = "" } }
                }
            }
            if !videoFolder.isEmpty, VideoFolder.current().path != videoFolder {
                Label("The chosen folder isn’t available; videos go to Downloads.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
            Toggle("Open the trim editor when the download finishes", isOn: $autoTrim)
            LabeledContent("\(videos.available.count) video(s) in history") {
                Button("Open Videos…") { AppWindowController.showVideos() }
            }
            Text("Works with YouTube, Vimeo, TikTok, Instagram, X, Facebook, Reddit and others. The video is saved as MP4; in Automatic quality, at the highest resolution the Mac plays without converting (usually 1080p). Uses the yt-dlp and ffmpeg already installed; Beiral installs nothing. Trimming creates a new file and doesn’t change the original.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct MessageSettings: View {
    @AppStorage(Pref.messages) private var enabled = true
    @AppStorage(Pref.laMessages) private var activity = true
    @AppStorage(Pref.messagesHideText) private var hideText = false
    @AppStorage(Pref.messageStyle) private var style = MessageStyle.card.rawValue
    @AppStorage(Pref.messageSeconds) private var seconds = 10
    @AppStorage(Pref.messageQuiet) private var quiet = true
    @AppStorage(Pref.closedStyle) private var closedStyle = ClosedStyle.compact.rawValue
    @ObservedObject private var store = MessagesStore.shared
    @ObservedObject private var contacts = ContactNames.shared

    var body: some View {
        Section("Messages") {
            Toggle("Show messages in the notch", isOn: $enabled)
            Toggle("Notify on the closed notch when a message arrives", isOn: $activity).disabled(!enabled)
            if enabled { ActivitiesOffNotice(what: String(localized: "no message notice appears")) }
            Picker("How to notify", selection: $style) {
                ForEach(MessageStyle.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented).disabled(!enabled || !activity)
            Picker("Show for", selection: $seconds) {
                ForEach(MessageStyle.durations, id: \.self) { Text("\($0) s").tag($0) }
            }
            .pickerStyle(.segmented).disabled(!enabled || !activity)
            Toggle("Hide the text in the notice", isOn: $hideText).disabled(!enabled || !activity)
            Toggle("Don’t notify with the Messages app in front", isOn: $quiet).disabled(!enabled || !activity)
            ActivityPreview(activity: ActivityPreview.message(hidden: hideText, style: MessageStyle(rawValue: style) ?? .card),
                            style: ClosedStyle(rawValue: closedStyle) ?? .compact)
                .opacity(enabled && activity ? 1 : 0.4)
            Text("Hover the notice to make it wait. Close it with the X or by swiping sideways. Conversations with “Hide Alerts” on in Messages don’t notify. Hiding the text is useful when sharing your screen.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("macOS Banner") {
                Button("Open Notifications") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
                }
            }
            Text("The macOS notice appears too; if you only want the notch one, turn off Messages banners there.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Reads the local database of the Messages app (iMessage, SMS and RCS), read-only, and sends through Messages itself. Beiral sends nothing to any server. Voice notes and attachment copies are kept in Pictures/Beiral and deleted after a day. Turning this off stops reading and clears the area right away.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Permissions") {
            LabeledContent("Full Disk Access") {
                HStack {
                    Text(!enabled ? "Off" : store.access == .ok ? LocalizedStringKey("granted.masculine") : store.access == .denied ? "Required" : "Checking")
                        .foregroundStyle(store.access == .ok ? .green : .secondary)
                    Button("Open System Settings") { MessagesStore.openFullDiskAccess() }
                    Button("Check") { store.retryAccess() }
                }
            }
            LabeledContent("Contacts (names instead of numbers)") {
                HStack {
                    Text(contacts.isAuthorized ? String(localized: "granted.masculine", defaultValue: "Granted") : String(localized: "notGranted.masculine", defaultValue: "Not granted")).foregroundStyle(contacts.isAuthorized ? .green : .secondary)
                    if !contacts.isAuthorized { Button("Grant") { contacts.request() } }
                }
            }
            .onAppear { contacts.refreshStatus() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in contacts.refreshStatus() }
            Text("Full Disk Access is required by macOS to read ~/Library/Messages. Add Beiral in Privacy & Security > Full Disk Access and relaunch the app if the area keeps asking. On the first reply, macOS also asks for permission for Beiral to control the Messages app.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct AgentSettings: View {
    @AppStorage(Pref.agents) private var enabled = true
    @AppStorage(Pref.agentApprovals) private var approvals = true
    @AppStorage(Pref.agentCopilotApprovals) private var copilotApprovals = false
    @AppStorage(Pref.agentReplyWindow) private var replyWindow = 0
    @AppStorage(Pref.laAgents) private var activity = true
    @AppStorage(Pref.agentSound) private var sound = false
    @AppStorage(Pref.agentPrivacy) private var privacy = false
    @AppStorage(Pref.agentShowSpeed) private var showSpeed = true
    @AppStorage(Pref.agentShowTokens) private var showTokens = true
    @AppStorage(Pref.agentShowDuration) private var showDuration = true
    @AppStorage(Pref.agentShowModel) private var showModel = true
    @AppStorage(Pref.agentPrimary) private var primary = AgentKind.claude.rawValue
    @AppStorage(Pref.agentLimitRing) private var limitRing = false
    @AppStorage(Pref.agentDoneSeconds) private var doneSeconds = DoneCardTime.short.rawValue
    @State private var statusline = false
    @State private var installed: [AgentKind: Bool] = [:]
    @State private var outdated: [AgentKind: Bool] = [:]
    @State private var error: String?
    @ObservedObject private var store = AgentStore.shared

    var body: some View {
        Section("AI Agents") {
            Toggle("Follow agents in the notch", isOn: $enabled)
            Toggle("Show the agent working on the closed notch", isOn: $activity).disabled(!enabled)
            if enabled { ActivitiesOffNotice(what: String(localized: "only approval requests appear on the closed notch")) }
            Toggle("Remaining-limit ring around the indicator", isOn: $limitRing).disabled(!enabled || !activity)
            Toggle("Play a sound when an agent needs you or finishes", isOn: $sound).disabled(!enabled)
            Toggle("Approve requests, questions and plans in the notch", isOn: $approvals).disabled(!enabled)
            Toggle("Privacy mode: hide prompts and commands", isOn: $privacy).disabled(!enabled)
            Toggle("Include Copilot CLI requests", isOn: $copilotApprovals).disabled(!enabled || !approvals)
            Text("Applies to Claude Code and Codex. Copilot is separate because it consults the notch before every tool that isn’t read-only, even the ones you already allowed. Cursor, Antigravity and Grok have no permission request hook: the notch only follows them.")
                .font(.callout).foregroundStyle(.secondary)
            Picker("Completion card stays open", selection: $doneSeconds) {
                ForEach(DoneCardTime.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .disabled(!enabled)
            Picker("Wait for your reply when the agent finishes", selection: $replyWindow) {
                Text("Don’t wait").tag(0)
                Text("30 seconds").tag(30)
                Text("1 minute").tag(60)
                Text("5 minutes").tag(300)
            }
            .disabled(!enabled)
            Text("While waiting, the finished session gets a field in the Agents area and what you type goes back to the agent. Meanwhile, its terminal shows the hook running (Esc ends it).")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("What Each Session Shows") {
            Toggle("Speed (tokens per second)", isOn: $showSpeed)
            Toggle("Tokens and estimated cost", isOn: $showTokens)
            Toggle("Duration", isOn: $showDuration)
            Toggle("Model", isOn: $showModel)
            Picker("Main agent", selection: $primary) {
                ForEach(AgentKind.withUsage) { Text($0.title).tag($0.rawValue) }
            }
            Text("The main one comes first in Usage, Limits, Overview and the AI Usage widget. The closed notch ring shows the tightest limit of the agent that is working; for Claude Code it needs the status line below.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .disabled(!enabled)
        AgentStyleSettings().disabled(!enabled)
        Section("Claude Limits") {
            LabeledContent("Claude Code status line") {
                HStack {
                    Text(statusline ? String(localized: "installed.feminine", defaultValue: "Installed") : String(localized: "notInstalled.feminine", defaultValue: "Not installed")).foregroundStyle(statusline ? .green : .secondary)
                    if statusline {
                        Button("Remove") { run { try HookInstaller.uninstallStatusline(); AgentUsage.shared.refreshClaudeLimits() } }
                    } else {
                        Button("Install") { run { try HookInstaller.installStatusline() } }
                    }
                }
            }
            Text("Claude Code only reports the 5-hour and 7-day limits to its status line (Pro and Max plans). Installing puts in ~/.claude/settings.json a script that saves that reading in Beiral and calls the status line you already had; Remove gives it back. No password or credential is read, and nothing leaves the Mac. Codex limits come from its own logs, with nothing to install.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Agents and Hooks") {
            ForEach(AgentKind.allCases) { k in
                AgentHookRow(kind: k, installed: installed[k] == true, outdated: outdated[k] == true, enabled: enabled) { run($0) }
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            LabeledContent("Receiver") {
                Text(store.isServing ? "Listening" : "Stopped").foregroundStyle(store.isServing ? .green : .secondary)
            }
            Text("Install adds hooks to the agent’s file: ~/.claude/settings.json, ~/.codex/hooks.json, ~/.cursor/hooks.json, ~/.copilot/hooks/\(Rename.oldName.lowercased()).json, ~/.gemini/config/hooks.json or ~/.grok/hooks/\(Rename.oldName.lowercased()).json (what’s already there is kept, with a copy of the original next to it, suffixed .\(Rename.oldName.lowercased())-backup). The hooks call a script that only passes the event on to Beiral and does nothing if it is closed. Sessions already open need to be restarted. “Outdated” means the interruption, subagent and task notices are missing: click Update. In Codex, confirm the new hook in /hooks on first use.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        statusline = HookInstaller.statuslineInstalled()
        for k in AgentKind.allCases {
            installed[k] = HookInstaller.isInstalled(k)
            outdated[k] = HookInstaller.isOutdated(k)
        }
    }

    private func run(_ action: () throws -> Void) {
        do { try action(); error = nil } catch { self.error = String(localized: "Couldn’t change the file: \(error.localizedDescription)") }
        refresh()
    }
}

/// Animation styles, each with a preview.
private struct AgentStyleSettings: View {
    @AppStorage(Pref.agentThinkingIcon) private var icon = ThinkingIcon.orbits.rawValue
    @AppStorage(Pref.agentTaskEffect) private var effect = TaskEffect.dots.rawValue
    @AppStorage(Pref.agentChartParticles) private var particles = false

    var body: some View {
        Section("Animations") {
            LabeledContent("Thinking icon") {
                HStack(spacing: 8) {
                    ForEach(ThinkingIcon.allCases) { style in
                        card(style.title, selected: icon == style.rawValue) { icon = style.rawValue } preview: {
                            ThinkingIndicator(color: .green, size: 22, lineWidth: 2.5, style: style)
                        }
                    }
                }
            }
            LabeledContent("Task effect") {
                HStack(spacing: 8) {
                    ForEach(TaskEffect.allCases) { style in
                        card(style.title, selected: effect == style.rawValue) { effect = style.rawValue } preview: {
                            TaskEffectBar(color: .green, style: style).frame(width: 74)
                        }
                    }
                }
            }
            Toggle("Particles in the usage chart", isOn: $particles)
            Text("The icon appears while an agent works and the effect, in its session. Particles draw the line and area charts when the Usage page opens. With “Reduce motion”, everything stays still.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func card(_ title: String, selected: Bool, _ pick: @escaping () -> Void,
                      @ViewBuilder preview: () -> some View) -> some View {
        Button(action: pick) {
            VStack(spacing: 4) {
                preview().frame(width: 92, height: 34).background(.black, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(title).font(.caption)
            }
            .padding(4)
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(selected ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// One agent: tracking toggle and its hooks.
private struct AgentHookRow: View {
    let kind: AgentKind
    let installed: Bool
    let outdated: Bool
    let enabled: Bool
    let run: (() throws -> Void) -> Void
    @AppStorage private var follow: Bool

    init(kind: AgentKind, installed: Bool, outdated: Bool, enabled: Bool, run: @escaping (() throws -> Void) -> Void) {
        self.kind = kind
        self.installed = installed
        self.outdated = outdated
        self.enabled = enabled
        self.run = run
        _follow = AppStorage(wrappedValue: true, Preferences.agentKey(kind))
    }

    var body: some View {
        LabeledContent {
            HStack {
                Text(installed ? (outdated ? "Outdated" : "Installed") : "Not installed")
                    .foregroundStyle(installed ? (outdated ? .orange : .green) : .secondary)
                if outdated { Button("Update") { run { try HookInstaller.install(kind) } } }
                if installed {
                    Button("Remove") { run { try HookInstaller.uninstall(kind) } }
                } else {
                    Button("Install") { run { try HookInstaller.install(kind) } }
                }
            }
        } label: {
            Toggle(kind.title, isOn: $follow).disabled(!enabled)
        }
    }
}

private struct WidgetSettings: View {
    @AppStorage(Pref.widgetsRevision) private var revision = 0
    @AppStorage(Pref.pomoFocus) private var focus = 25
    @AppStorage(Pref.pomoShort) private var short = 5
    @AppStorage(Pref.pomoLong) private var long = 15
    @AppStorage(Pref.pomoAutoStart) private var autoStart = false
    @AppStorage(Pref.pomoFocusSound) private var focusSound = AmbientSound.off.rawValue
    @AppStorage(Pref.pomoBreakSound) private var breakSound = AmbientSound.off.rawValue
    @AppStorage(Pref.ambientVolume) private var ambientVolume = 0.5
    @AppStorage(Pref.timerSound) private var alarm = AlarmSound.bell.rawValue
    @AppStorage(Pref.terminalTheme) private var theme = "dark"
    @AppStorage(Pref.terminalFont) private var font = ""
    @AppStorage(Pref.terminalFontSize) private var fontSize = 11
    @State private var fonts: [String] = []

    @ObservedObject private var nook = NookStore.shared

    var body: some View {
        Section("Home Row") {
            let items = nook.visible
            ForEach(Array(items.enumerated()), id: \.element) { index, item in
                HStack {
                    Label(item.title, systemImage: item.symbol)
                    Text("\(item.cells) cells").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button { nook.move(item, to: index - 1) } label: { Image(systemName: "arrow.up") }
                        .disabled(index == 0).help("Further left")
                    Button { nook.move(item, to: index + 1) } label: { Image(systemName: "arrow.down") }
                        .disabled(index == items.count - 1).help("Further right")
                    Button { nook.remove(item) } label: { Image(systemName: "minus.circle") }.help("Remove from Home")
                }
                .buttonStyle(.borderless)
            }
            HStack {
                Menu("Add to Home") {
                    ForEach(nook.missing) { item in Button(item.title) { nook.add(item); revision += 1 } }
                }
                .disabled(nook.missing.isEmpty)
                .fixedSize()
                Spacer()
                Button("Restore Default") { nook.restoreDefaults(); revision += 1 }
            }
            Toggle("Show dividers between widgets", isOn: $nook.dividers)
            Text("The first in the list is on the left. In the notch, right-click and choose Edit Workspace to drag the widgets. The open notch grows with the row, up to the screen width; what doesn’t fit scrolls sideways.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Widgets On") {
            ForEach(WidgetKind.allCases) { k in
                Toggle(isOn: Binding(
                    get: { UserDefaults.standard.bool(forKey: k.prefKey) },
                    set: {
                        UserDefaults.standard.set($0, forKey: k.prefKey); revision += 1
                        // The row just above shows only enabled modules.
                        nook.modulesChanged()
                        if k == .prompter && !$0 { PrompterWindowController.shared.close() }
                        if k == .weather && !$0 { WeatherService.shared.forget() }
                    })) {
                    Label(k.title, systemImage: k.symbol)
                }
            }
            LabeledContent("Turning off the Clipboard widget doesn’t stop the history") {
                Button("Clipboard…") { SettingsWindowController.shared.show(page: .clipboard) }
            }
            Text("A widget that is off disappears from Home and the Widgets area. The ones that are on but not in the row (Terminal and Prompter, always) are in the Widgets area.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Pomodoro") {
            Stepper("Focus: \(focus) min", value: $focus, in: 1...120)
            Stepper("Short break: \(short) min", value: $short, in: 1...60)
            Stepper("Long break: \(long) min", value: $long, in: 1...120)
            Toggle("Start the next phase automatically", isOn: $autoStart)
            Picker("Sound during breaks", selection: $breakSound) {
                ForEach(AmbientSound.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Picker("Sound during focus", selection: $focusSound) {
                ForEach(AmbientSound.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Slider(value: $ambientVolume, in: 0.05...1) { Text("Volume of these sounds") }
        }
        .onChange(of: [breakSound, focusSound]) { _, _ in PomodoroService.shared.updateAmbient() }
        .onChange(of: ambientVolume) { _, _ in PomodoroService.shared.updateAmbient() }
        Section("End sound (timers and Pomodoro)") {
            Picker("Sound", selection: $alarm) {
                ForEach(AlarmSound.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .onChange(of: alarm) { _, _ in AlarmSound.current.play() }
            Button(String(localized: "play.sound", defaultValue: "Play")) { AlarmSound.current.play() }
        }
        .onChange(of: focus) { _, _ in PomodoroService.shared.refreshDurations(.focus) }
        .onChange(of: short) { _, _ in PomodoroService.shared.refreshDurations(.shortBreak) }
        .onChange(of: long) { _, _ in PomodoroService.shared.refreshDurations(.longBreak) }
        Section("Terminal") {
            Picker("Theme", selection: $theme) {
                ForEach(TerminalTheme.all) { Text($0.name).tag($0.id) }
            }
            Picker("Font", selection: $font) {
                Text("System (SF Mono)").tag("")
                ForEach(fonts, id: \.self) { Text($0).tag($0) }
            }
            Stepper("Size: \(fontSize) pt", value: $fontSize, in: TerminalFont.sizes)
            let preview = TerminalTheme.named(theme)
            Text(String(localized: "~ $ ls -la   Action 0O 1lI |"))
                .font(Font(TerminalFont.font(family: font, size: fontSize)))
                .foregroundStyle(Color(nsColor: NSColor(hex: preview.foreground)))
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: NSColor(hex: preview.background)), in: RoundedRectangle(cornerRadius: 8))
            TerminalOptionSettings()
        }
        .onAppear { if fonts.isEmpty { fonts = TerminalFont.families() } }
        PrompterSettings()
        MirrorSettings()
        PulseSettings()
        ActionSettings()
        WeatherSettings()
        Section("Permissions") {
            Text("Calendar and Reminders ask for macOS permission when you click to allow it in the widget; Mirror asks for the Camera the first time you turn the mirror on.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
