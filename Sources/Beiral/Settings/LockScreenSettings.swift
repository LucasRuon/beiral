import SwiftUI

struct LockScreenSettings: View {
    @AppStorage(Pref.lockWidgets) private var enabled = false
    @AppStorage(Pref.lockMusic) private var music = true
    @AppStorage(Pref.lockArtwork) private var artwork = false
    @AppStorage(Pref.lockBackground) private var background = true
    @AppStorage(Pref.lockLayout) private var layout = LockLayout.centered.rawValue
    @AppStorage(Pref.lockLyrics) private var lyrics = false
    @AppStorage(Pref.lockLyricsSize) private var lyricsSize = LockLyricsSize.medium.rawValue
    @AppStorage(Pref.lockPosition) private var position = LockLayoutMath.defaultPosition
    @AppStorage(Pref.lockBattery) private var battery = true
    @AppStorage(Pref.lockTimers) private var timers = true
    @AppStorage(Pref.lockCalendar) private var calendar = false
    @AppStorage(Pref.lockTodos) private var todos = false
    @AppStorage(Pref.lockAgents) private var agents = false
    @AppStorage(Pref.lockStatusRow) private var statusRow = false
    @AppStorage(LockStatus.event.key) private var rowEvent = true
    @AppStorage(Pref.lockVolumeControl) private var volumeControl = false
    @AppStorage(Pref.lockBrightnessControl) private var brightnessControl = false
    @AppStorage(Pref.lockVolumeIndicator) private var volumeIndicator = false
    @AppStorage(Pref.lockBrightnessIndicator) private var brightnessIndicator = false
    @AppStorage(Pref.lockAwake) private var awake = LockAwakeMode.never.rawValue
    @AppStorage(Pref.lockGlass) private var glass = false
    @AppStorage(Pref.lockDarker) private var darker = false
    @AppStorage(Pref.unlockSound) private var sound = true
    @AppStorage(Pref.lockSoundName) private var lockSound = ""
    @AppStorage(Pref.unlockSoundName) private var unlockSound = "Blow"
    @AppStorage(Pref.unlockAnimation) private var unlockAnimation = true
    @ObservedObject private var events = CalendarService.shared
    private let available = LockScreenOverlay.shared.isAvailable
    private let sounds = SystemSounds.names()

    var body: some View {
        if available {
            Section("On the Lock Screen") {
                Toggle("Show music and widgets while the Mac is locked", isOn: $enabled)
                Text("Uses a private macOS API, which may change in an update: if it disappears, nothing is shown. Whatever is on below is visible to anyone looking at the screen, and the controls work without the password.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Preview for 10 Seconds") { LockScreenOverlay.shared.preview() }
            }
            Section("Now Playing") {
                Toggle("Music playing, with controls", isOn: $music)
                Group {
                    Toggle("Full-screen artwork", isOn: $artwork)
                    Toggle("Animated background", isOn: $background).disabled(!artwork)
                    Toggle("Synced lyrics", isOn: $lyrics)
                    if lyrics {
                        Text("To fetch the lyrics, the title, artist, album and duration are sent to LRCLIB (lrclib.net).")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Picker("Lyrics size", selection: $lyricsSize) {
                        ForEach(LockLyricsSize.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .disabled(!lyrics)
                    Picker("Full-screen layout", selection: $layout) {
                        ForEach(LockLayout.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .disabled(!artwork || !lyrics)
                }
                .disabled(!music)
                LabeledContent("Card position") {
                    HStack {
                        Slider(value: $position, in: LockLayoutMath.positions)
                            .accessibilityLabel("Card position")
                        Button("Default") { position = LockLayoutMath.defaultPosition }
                            .disabled(position == LockLayoutMath.defaultPosition)
                    }
                }
            }
            Section("Widgets") {
                Toggle("Battery", isOn: $battery)
                Toggle("Running timer and Pomodoro", isOn: $timers)
                Toggle("Next Calendar appointment", isOn: $calendar)
                    .onChange(of: calendar) { _, on in askCalendar(on) }
                if calendar { calendarDenied }
                Toggle("Pending to-dos", isOn: $todos)
                Toggle("AI agents working", isOn: $agents)
                if agents {
                    Text("Only the project name and status appear, never requests or commands. With privacy mode, not even the project name.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("Status Line") {
                Toggle("Show small widgets in a row", isOn: $statusRow)
                    .onChange(of: statusRow) { _, on in askCalendar(on && rowEvent) }
                if statusRow {
                    ForEach(LockStatus.allCases) { LockStatusToggle(status: $0, onEnable: $0 == .event ? { askCalendar(true) } : nil) }
                    if rowEvent && !calendar { calendarDenied }
                    Text("Each one only appears when there is something to show. Weather, sun and air need the Weather widget on; AI Usage needs the agents; the appointment needs Calendar access.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("Edge Controls") {
                Toggle("Volume control (right edge)", isOn: $volumeControl)
                Toggle("Brightness control (left edge)", isOn: $brightnessControl)
                Toggle("Indicator when the volume changes", isOn: $volumeIndicator)
                Toggle("Indicator when the brightness changes", isOn: $brightnessIndicator)
            }
            Section("Behavior") {
                Picker("Keep the screen awake", selection: $awake) {
                    ForEach(LockAwakeMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                if awake != LockAwakeMode.never.rawValue {
                    Text("The screen doesn’t turn off on its own while the condition holds, which uses battery. Closing the lid still puts the Mac to sleep.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Toggle("Glass cards", isOn: $glass)
                Toggle("Darker backgrounds", isOn: $darker)
            }
        } else {
            Section("On the Lock Screen") {
                Label("This macOS doesn’t offer the API used to draw over the lock screen.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
        }
        Section("When Locking and Unlocking") {
            Toggle(available ? "Show the padlock in the notch" : "Show the padlock opening", isOn: $unlockAnimation)
            if unlockAnimation { ActivitiesOffNotice(what: String(localized: "the padlock opening doesn’t appear")) }
            if available && !enabled {
                Text("Only the padlock opening, on unlock. The closed one, while locked, needs the first switch on this page.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Toggle("Play Sounds", isOn: $sound)
            soundPicker(String(localized: "Sound on lock"), $lockSound).disabled(!sound)
            soundPicker(String(localized: "Sound on unlock"), $unlockSound).disabled(!sound)
        }
    }

    private func askCalendar(_ on: Bool) {
        if on && events.access == .unknown { events.requestAccess() }
    }

    @ViewBuilder private var calendarDenied: some View {
        if events.access == .denied {
            Text("No access to Calendar in System Settings > Privacy & Security > Calendars.")
                .font(.callout).foregroundStyle(.orange)
        }
    }

    private func soundPicker(_ title: String, _ value: Binding<String>) -> some View {
        Picker(title, selection: value) {
            Text("None").tag("")
            ForEach(sounds, id: \.self) { Text($0).tag($0) }
        }
        .onChange(of: value.wrappedValue) { _, name in NSSound(named: name)?.play() }
    }
}

private struct LockStatusToggle: View {
    let status: LockStatus
    let onEnable: (() -> Void)?
    @AppStorage private var on: Bool

    init(status: LockStatus, onEnable: (() -> Void)? = nil) {
        self.status = status
        self.onEnable = onEnable
        _on = AppStorage(wrappedValue: status.onByDefault, status.key)
    }

    var body: some View {
        Toggle(status.title, isOn: $on).onChange(of: on) { _, on in if on { onEnable?() } }
    }
}
