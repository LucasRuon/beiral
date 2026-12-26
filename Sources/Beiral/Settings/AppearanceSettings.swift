import SwiftUI

/// A slider with its value, applied immediately, and a reset to default.
struct TunableSlider: View {
    let title: String
    let tunable: Tunable
    let step: Double
    /// What the actual notch shows while the value changes.
    let preview: NotchPreview?
    var text: (Double) -> String = { "\(Int($0.rounded()))" }
    @AppStorage private var value: Double
    @State private var dragging = false

    init(_ title: String, _ tunable: Tunable, step: Double = 1, preview: NotchPreview? = nil, text: ((Double) -> String)? = nil) {
        self.title = title
        self.tunable = tunable
        self.step = step
        self.preview = preview
        if let text { self.text = text }
        _value = AppStorage(wrappedValue: tunable.standard, tunable.key)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(text(value)).monospacedDigit().foregroundStyle(.secondary)
                Button("Default") { value = tunable.standard }
                    .controlSize(.small)
                    .disabled(abs(value - tunable.standard) < step / 2)
                    .accessibilityLabel("\(title): default")
            }
            // No `step` on the slider: tick marks would cover the track.
            Slider(value: Binding(get: { value }, set: { value = ($0 / step).rounded() * step }), in: tunable.range) { EmptyView() } onEditingChanged: { on in
                dragging = on
                show()
            }
                .labelsHidden()
                .accessibilityLabel(title)
        }
        .onChange(of: value) { _, _ in show() }
        .onDisappear { if dragging { dragging = false; show() } }
    }

    private func show() {
        if let preview { NotchManager.current?.preview(preview, held: dragging) }
    }
}

/// Home width: follow the widgets until the slider is adjusted.
private struct NookWidthSlider: View {
    @AppStorage(Pref.nookWidth) private var chosen: Double?
    @ObservedObject private var nook = NookStore.shared
    @State private var dragging = false
    private static let step = 10.0

    /// Outside this range, moving the slider would have no effect.
    private var range: ClosedRange<Double> {
        let bounds = Tunable.nookWidth.range
        return NookLayout.sliderRange(for: nook.visible, limit: NotchManager.current?.maxOpenWidth ?? bounds.upperBound,
                                      bounds: bounds)
    }
    private var value: Double {
        let v = chosen ?? Double(NotchManager.current?.nookWidth ?? NookLayout.notchWidth(for: nook.visible, limit: range.upperBound))
        return min(max(v, range.lowerBound), range.upperBound)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Home width")
                Spacer()
                Text(chosen == nil ? "Automatic (\(Int(value.rounded())))" : "\(Int(value.rounded()))")
                    .monospacedDigit().foregroundStyle(.secondary)
                Button(String(localized: "automatic.feminine", defaultValue: "Automatic")) { chosen = nil }
                    .controlSize(.small)
                    .disabled(chosen == nil)
                    .accessibilityLabel("Home width: automatic")
            }
            // Without two distinct widths the control is disabled; the extra step avoids an empty range.
            let top = range.lowerBound == range.upperBound ? range.lowerBound + Self.step : range.upperBound
            Slider(value: Binding(get: { value }, set: { chosen = NookLayout.snap($0, to: Self.step, in: range) }),
                   in: range.lowerBound...top) { EmptyView() } onEditingChanged: { on in
                dragging = on
                show()
            }
                .labelsHidden()
                .disabled(range.lowerBound == range.upperBound)
                .accessibilityLabel("Home width")
        }
        .onChange(of: chosen) { _, _ in show() }
        .onDisappear { if dragging { dragging = false; show() } }
    }

    private func show() { NotchManager.current?.preview(.area(.nook), held: dragging) }
}

private func signed(_ v: Double) -> String { v == 0 ? "0" : String(format: "%+.0f", v) }

struct AppearanceSettings: View {
    @AppStorage(Pref.style) private var style = NotchStyle.classic.rawValue
    @AppStorage(Pref.closedStyle) private var closedStyle = ClosedStyle.compact.rawValue
    @AppStorage(Tunable.glassLevel.key) private var glass = Tunable.glassLevel.standard
    @AppStorage(Pref.animationSpeed) private var speed = AnimationSpeed.normal.rawValue
    @AppStorage(Pref.showWorkspaceMenu) private var showMenu = true
    @AppStorage(Pref.menuStyle) private var menuStyle = MenuStyle.compact.rawValue
    @AppStorage(Pref.showWorkspaceNames) private var names = false
    @AppStorage(Pref.roundButtons) private var round = true

    @AppStorage(Pref.matchResolution) private var matchResolution = true

    static let keys = [Pref.matchResolution, Pref.style, Pref.closedStyle, Pref.animationSpeed, Pref.showWorkspaceMenu, Pref.menuStyle,
                       Pref.showWorkspaceNames, Pref.roundButtons, Tunable.glassLevel.key, Pref.nookWidth, Tunable.openWidth.key,
                       Tunable.openHeight.key, Tunable.closedInlineSide.key, Tunable.closedCompactExtra.key, Tunable.notchWidth.key, Tunable.notchHeight.key, Tunable.contentMargin.key]

    /// The built-in display's scale factor, if different from 100%.
    private static func scaledPercent(_ on: Bool) -> Int? {
        guard on, let k = NSScreen.screens.map(NotchGeometry.scale(of:)).first(where: { $0 != 1 }) else { return nil }
        return Int((k * 100).rounded())
    }

    var body: some View {
        Section("Notch Style") {
            OpenStylePreview(style: NotchStyle(rawValue: style) ?? .classic, glass: glass)
            Picker("Open notch", selection: $style) {
                ForEach(NotchStyle.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .onChange(of: style) { _, _ in NotchManager.current?.preview(.open) }
            TunableSlider(String(localized: "Glass level"), .glassLevel, step: 0.05, preview: .open) { "\(Int(($0 * 100).rounded()))%" }
                .disabled(style != NotchStyle.glass.rawValue)
            ClosedStylePreview(style: ClosedStyle(rawValue: closedStyle) ?? .compact)
            Picker("Closed notch", selection: $closedStyle) {
                ForEach(ClosedStyle.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Text("Compact shows an icon and short text. Inline writes the name to the left of the camera and the value to the right (music with title and artist), in a wider band that covers part of the menu bar.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Animation") {
            Picker("Open and close speed", selection: $speed) {
                ForEach(AnimationSpeed.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .onChange(of: speed) { _, _ in NotchManager.current?.demo() }
        }
        Section("Areas Menu") {
            Toggle("Show the areas menu", isOn: $showMenu)
            Picker("Menu style", selection: $menuStyle) {
                ForEach(MenuStyle.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .disabled(!showMenu)
            .onChange(of: menuStyle) { _, _ in NotchManager.current?.demo() }
            Toggle("Show names in the menu", isOn: $names)
                .disabled(!showMenu || menuStyle == MenuStyle.icons.rawValue || menuStyle == MenuStyle.dots.rawValue)
            Text("“In the notch” sits in the header; the others float below the open notch. Without the menu, switch areas with keyboard shortcuts.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Open Notch Size") {
            NookWidthSlider()
            TunableSlider(String(localized: "Width of other areas"), .openWidth, step: 10, preview: .generalWidth)
            TunableSlider(String(localized: "Height"), .openHeight, step: 4, preview: .open)
            SettingsText(String(localized: "The notch opens to show the size while you adjust it. Automatic, the Home width follows the widgets; smaller than they need, they shrink together to fit. Music has a fixed width, and the Shelf width is in Settings > Shelf."))
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Closed Notch Size") {
            if closedStyle == ClosedStyle.inline.rawValue {
                TunableSlider(String(localized: "Width of each side"), .closedInlineSide, step: 5, preview: .closedSides)
            } else {
                TunableSlider(String(localized: "Width of each side"), .closedCompactExtra, step: 2, preview: .closedSides, text: signed)
            }
            TunableSlider(String(localized: "Center width"), .notchWidth, preview: .closed, text: signed)
            TunableSlider(String(localized: "Closed notch height"), .notchHeight, preview: .closed, text: signed)
            Text("The sides appear with music or activities; notices with buttons don’t get narrower than the default. The center and height start from the camera cutout, measured by the system (0): smaller than it, no difference is visible.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Resolution") {
            Toggle("Fit to screen resolution", isOn: $matchResolution)
            Text("On the Mac display in resolutions such as “More Space”, the notch keeps its physical size and stays proportional to the cutout.")
                .font(.callout).foregroundStyle(.secondary)
            if let percent = Self.scaledPercent(matchResolution) {
                Text("Your display uses a scaled resolution, so the notch is drawn at \(percent)%.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        Section("Interface") {
            Toggle("Round buttons in the header", isOn: $round)
            TunableSlider(String(localized: "Content margin"), .contentMargin, preview: .open)
            LabeledContent("Style, animation, menu, sizes and interface") {
                Button("Restore Defaults") { Self.keys.forEach { UserDefaults.standard.removeObject(forKey: $0) } }
            }
        }
    }
}

/// Displays without a camera cutout: what replaces the empty notch.
struct NotchlessSettings: View {
    @AppStorage(Pref.emptyNotch) private var empty = EmptyNotch.handle.rawValue
    @AppStorage(Pref.handleTransparent) private var transparent = false
    @AppStorage(Pref.handleOnHover) private var onHover = false

    var body: some View {
        let mode = EmptyNotch(rawValue: empty) ?? .full
        Section("Displays Without a Notch") {
            Picker("With the notch empty, show", selection: $empty) {
                ForEach(EmptyNotch.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            TunableSlider(String(localized: "Handle width"), .handleWidth, step: 2).disabled(mode == .full)
            TunableSlider(String(localized: "Handle height"), .handleHeight).disabled(mode == .full)
            Toggle("Transparent handle", isOn: $transparent).disabled(mode != .handle)
            Toggle("Show the handle only on hover", isOn: $onHover).disabled(mode != .handle)
            Text("With music, activity or HUD the notch appears in full. With “Nothing”, the handle area still opens the notch. The handle applies where Beiral is present (choose the displays above).")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct ShortcutSettings: View {
    @AppStorage(Pref.workspaceShortcuts) private var areas = true
    @AppStorage(Pref.clipboardShortcut) private var clipboard = true
    @AppStorage(Pref.pocketShortcut) private var pocket = true
    @AppStorage(Pref.clipboardStackShortcut) private var stack = true
    @AppStorage(Pref.musicArea) private var musicArea = true
    @AppStorage(Pref.calendarArea) private var calendarArea = true
    @AppStorage(Pref.captureArea) private var captureArea = true
    @AppStorage(Pref.captureShortcuts) private var shots = true
    @AppStorage(Pref.urlAPI) private var urlAPI = false
    @State private var adopted = SystemShortcuts.isAdopted()

    var body: some View {
        let _ = (musicArea, calendarArea, captureArea)
        Section("Notch Areas") {
            Toggle("Area Shortcuts", isOn: $areas)
            // In menu order (new actions are appended to the internal list).
            ForEach(Workspace.allCases.compactMap { ShortcutAction(rawValue: $0.rawValue) }) { action in
                ShortcutRow(action: action).disabled(!areas || action.workspace?.isAvailable == false)
            }
            Text("The same shortcut closes it; opened from the keyboard, the notch stays until the pointer passes over it or you click outside.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Capture") {
            Toggle("Capture Shortcuts", isOn: $shots)
            ForEach(ShortcutAction.allCases.filter { $0.captureAction != nil }) { action in
                ShortcutRow(action: action).disabled(!shots)
            }
            if Rival.printou.isRunning {
                Text("Printou is open and uses the same shortcuts: Beiral only registers them when it is closed.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        Section("macOS Capture Shortcuts") {
            LabeledContent("⇧⌘3, ⇧⌘4 and ⇧⌘5") {
                Button(adopted ? "Give Back to macOS" : "Use in Beiral…", action: toggleSystemShortcuts)
                    .disabled(!adopted && !AppModule.capture.isOn())
            }
            Text(!adopted ? "They currently belong to macOS. Nothing changes without your click, and you can give them back whenever you want."
                 : shots ? "They now belong to Beiral: screen, area and All-in-One. The macOS ones are off."
                 : "These keys do nothing: the macOS ones are off and so are the capture shortcuts here. Turn them on above or give them back to macOS.")
                .font(.callout).foregroundStyle(adopted && !shots ? Color.orange : .secondary)
        }
        Section("URL API") {
            Toggle("Accept beiral:// links", isOn: $urlAPI)
            Text("For Shortcuts, scripts and launchers: beiral://captureArea, beiral://recordScreen, beiral://openCaptureHistory, beiral://add?text=Hi. With it on, any app can open these links.")
                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        }
        Section("Others") {
            Toggle("Clipboard shortcut", isOn: $clipboard)
            ShortcutRow(action: .clipboard).disabled(!clipboard)
            Toggle("Stack shortcut", isOn: $stack)
            ShortcutRow(action: .stack).disabled(!stack)
            Toggle("Basket shortcut", isOn: $pocket)
            ShortcutRow(action: .pocket).disabled(!pocket)
        }
        Section {
            Text("Click the shortcut and type the new combination. Esc cancels; ⌫ leaves it without a shortcut. macOS combinations and those that are only ⌘ + key are refused. ⌘L (lock the open notch) is fixed.")
                .font(.callout).foregroundStyle(.secondary)
            Button("Restore Defaults") {
                // Without returning them to macOS, ⇧⌘3 through 5 would have no handler.
                if adopted { toggleSystemShortcuts() }
                ShortcutAction.allCases.forEach { UserDefaults.standard.removeObject(forKey: $0.prefKey) }
            }
        }
    }

    private func toggleSystemShortcuts() {
        if adopted {
            if !SystemShortcuts.giveBack() { SystemShortcuts.failed() }
        } else if SystemShortcuts.confirmAdopt(), !SystemShortcuts.adopt() {
            SystemShortcuts.failed()
        }
        adopted = SystemShortcuts.isAdopted()
    }
}

/// A row with the shortcut recorder.
private struct ShortcutRow: View {
    let action: ShortcutAction
    @AppStorage private var stored: String
    @State private var monitor: Any?
    @State private var problem: String?
    @State private var hovering = false
    private var recording: Bool { monitor != nil }
    /// The effective value: the default disappears if another action has recorded it. Reading `stored` redraws the row
    /// on changes.
    private var effective: KeyShortcut? { _ = stored; return action.current() }

    init(action: ShortcutAction) {
        self.action = action
        _stored = AppStorage(wrappedValue: action.standard.stored, action.prefKey)
    }

    var body: some View {
        LabeledContent(action.title) {
            VStack(alignment: .trailing, spacing: 2) {
                HStack {
                    Button(recording ? String(localized: "Type the shortcut…") : effective?.label ?? String(localized: "No shortcut")) {
                        recording ? stop() : record()
                    }
                    .monospacedDigit()
                    .onHover { hovering = $0 }
                    .accessibilityLabel("Shortcut for \(action.title)")
                    Button("Default") { use(action.standard) }
                        .controlSize(.small)
                        .disabled(stored == action.standard.stored)
                }
                if let problem { Text(problem).font(.callout).foregroundStyle(.orange) }
                else if WorkspaceHotKeys.shared.failed.contains(action) {
                    Text("Another app already uses this shortcut.").font(.callout).foregroundStyle(.orange)
                }
            }
        }
        .onDisappear(perform: stop)
        // Switching apps or windows cancels: global shortcuts are suspended only while recording here.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
    }

    private func use(_ keys: KeyShortcut) {
        if let p = keys.problem(for: action, others: ShortcutAction.all(), system: KeyShortcut.systemShortcuts()) {
            problem = p.message
        } else {
            problem = nil
            stored = keys.stored
        }
    }

    private func record() {
        problem = nil
        WorkspaceHotKeys.shared.isSuspended = true
        // Clicking elsewhere cancels; clicking the button itself lets its action cancel.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { event in
            guard event.type == .keyDown else {
                if !hovering { DispatchQueue.main.async { stop() } }
                return event
            }
            let keys = KeyShortcut(event: event)
            if keys.modifiers == 0 && event.keyCode == 53 {
                stop()
            } else if keys.modifiers == 0 && (event.keyCode == 51 || event.keyCode == 117) {
                stored = ""
                stop()
            } else {
                use(keys)
                if problem == nil { stop() }
            }
            return nil
        }
    }

    private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        WorkspaceHotKeys.shared.isSuspended = false
    }
}
