import AVFoundation
import AppKit
import SwiftUI

/// Prompter settings on the "Home and widgets" page.
struct PrompterSettings: View {
    @AppStorage(Pref.prompterLanguage) private var language = PrompterLanguages.standard()
    @AppStorage(Pref.prompterCountdown) private var countdown = true
    @AppStorage(Pref.prompterShowWords) private var showWords = false
    @State private var languages: [PrompterLanguages.Language] = []

    var body: some View {
        Section("Prompter") {
            LabeledContent("Scripts") { Button("Open the Window…") { AppWindowController.showScripts() } }
            Toggle("3-second countdown before scrolling", isOn: $countdown)
            Picker("Voice mode language", selection: $language) {
                // The selection appears before the list arrives, even if its model has been removed from the Mac.
                if !languages.contains(where: { $0.id == language }) { Text(PrompterLanguages.name(language)).tag(language) }
                ForEach(languages) { Text($0.name).tag($0.id) }
            }
            Toggle("Show recognized words", isOn: $showWords)
            ForEach(PrompterKey.help, id: \.keys) { item in
                LabeledContent(item.what) { Text(item.keys).monospaced() }
            }
            Text("The list has only the languages this Mac recognizes without sending audio out; others appear after being downloaded in System Settings > Keyboard > Dictation. The shortcuts work with the keyboard on Prompter: click it first.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .task { languages = await PrompterLanguages.onDevice() }
    }
}

struct TerminalOptionSettings: View {
    @AppStorage(Pref.terminalDirectory) private var directory = ""
    @AppStorage(Pref.terminalCursor) private var cursor = TerminalCursor.block.rawValue
    @AppStorage(Pref.terminalBlink) private var blink = true
    @AppStorage(Pref.terminalOptionMeta) private var meta = true
    @AppStorage(Pref.terminalKeepOpen) private var keepOpen = true
    @AppStorage(WidgetKind.terminal.prefKey) private var terminalOn = false
    @AppStorage(Pref.terminalInMenu) private var inMenu = false
    @AppStorage(Pref.widgetsRevision) private var revision = 0

    var body: some View {
        LabeledContent("Start folder") {
            HStack {
                Text(directory.isEmpty ? String(localized: "Home folder") : (directory as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle)
                Button("Choose…") { choose() }
                if !directory.isEmpty { Button("Default") { directory = "" } }
            }
        }
        Picker("Cursor", selection: $cursor) {
            ForEach(TerminalCursor.allCases) { Text($0.title).tag($0.rawValue) }
        }
        Toggle("Blinking cursor", isOn: $blink)
        Toggle("Use Option as Meta", isOn: $meta)
        Toggle("Keep the shell open when the notch closes", isOn: $keepOpen)
        Toggle("Show Terminal in the areas menu", isOn: $inMenu)
            .onChange(of: inMenu) { _, _ in revision += 1 }
            .disabled(!terminalOn)
        if !terminalOn {
            Text("The Terminal widget is off in Widgets On, on this page.").font(.callout).foregroundStyle(.orange)
        }
        Text("The folder applies to the next session. With Option as Meta, Option+letter sends Esc+letter (turn it off to type the Option characters). Without keeping it open, closing the notch ends whatever is running. In the menu, Terminal gets its own area and shortcut.")
            .font(.callout).foregroundStyle(.secondary)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: TerminalFolder.resolve(directory))
        if panel.runModal() == .OK, let url = panel.url { directory = url.path }
    }
}

struct MirrorSettings: View {
    @AppStorage(Pref.mirrorCamera) private var camera = ""
    @AppStorage(Pref.mirrorShape) private var shape = MirrorShape.wide.rawValue
    @AppStorage(Pref.mirrorAutoStart) private var autoStart = false
    /// (identifier, name). Listing cameras neither turns them on nor requests permission.
    @State private var cameras: [(id: String, name: String)] = []

    var body: some View {
        Section("Mirror") {
            Picker("Camera", selection: $camera) {
                Text("System camera").tag("")
                if !camera.isEmpty && !cameras.contains(where: { $0.id == camera }) { Text("Disconnected").tag(camera) }
                ForEach(cameras, id: \.id) { Text($0.name).tag($0.id) }
            }
            Picker("Shape", selection: $shape) {
                ForEach(MirrorShape.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Toggle("Turn the mirror on when the notch opens", isOn: $autoStart)
            Text("Turning on by itself, the camera (and the green light) comes on whenever Mirror appears, as long as permission has been granted.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in refresh() }
    }

    private func refresh() { cameras = MirrorSession.cameras().map { ($0.uniqueID, $0.localizedName) } }
}

struct PulseSettings: View {
    @AppStorage(Pref.pulseStyle) private var style = PulseStyle.cards.rawValue
    @AppStorage(Pref.pulseInterval) private var interval = 1
    @AppStorage(Pref.widgetsRevision) private var revision = 0

    var body: some View {
        Section("Pulse") {
            Picker("Appearance", selection: $style) {
                ForEach(PulseStyle.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Picker("Update every", selection: $interval) {
                ForEach([1, 2, 5], id: \.self) { Text("\($0) s").tag($0) }
            }
            ForEach(PulseMetric.allCases.filter { $0 != .battery || SystemCounters.battery() != nil }) { metric in
                Toggle(isOn: Binding(
                    get: { _ = revision; return chosen.contains(metric) },
                    set: { on in
                        let new = PulseMetric.allCases.filter { $0 == metric ? on : chosen.contains($0) }
                        UserDefaults.standard.set(new.map(\.rawValue), forKey: Pref.pulseMetrics)
                        revision += 1
                    })) {
                    Label(metric.title, systemImage: metric.symbol)
                }
                // Without any metrics, the widget would be empty.
                .disabled(chosen == [metric])
            }
            Text("In the Home row, the cards show the first four; rings and list show all. Shorter intervals react faster and use a bit more energy.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var chosen: [PulseMetric] { PulseMetric.chosen(UserDefaults.standard.stringArray(forKey: Pref.pulseMetrics)) }
}

struct ActionSettings: View {
    @AppStorage(Pref.actionColumns) private var columns = 0

    var body: some View {
        Section("Shortcuts") {
            LabeledContent("Shortcuts and Scripts") { Button("Open the Window…") { AppWindowController.showActions() } }
            Picker("Columns", selection: $columns) {
                Text("Automatic").tag(0)
                ForEach(1...4, id: \.self) { Text("\($0)").tag($0) }
            }
            Text("At most two columns fit in the Home row.").font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct WeatherSettings: View {
    @ObservedObject private var service = WeatherService.shared
    @AppStorage(Pref.weatherSource) private var sourceRaw = ""
    @AppStorage(Pref.weatherCity) private var cityData = Data()
    @AppStorage(Pref.weatherUnit) private var unit = TemperatureUnit.celsius.rawValue
    @State private var query = ""
    @State private var results: [WeatherPlace] = []
    @State private var note = ""

    var body: some View {
        Section("Weather") {
            Picker("Forecast for", selection: Binding(
                get: { sourceRaw },
                set: {
                    let source = WeatherSource(rawValue: $0) ?? .none
                    // With the widget disabled, nothing would use the location: defer the request until it opens.
                    if source == .current && WidgetKind.weather.isEnabled { LocationProvider.shared.requestAuthorization() }
                    service.use(source)
                })) {
                Text("No place (off)").tag(WeatherSource.none.rawValue)
                Text("Where the Mac is (approximate)").tag(WeatherSource.current.rawValue)
                Text(service.city.map { "City: \($0.name)" } ?? "A city (search below)").tag(WeatherSource.city.rawValue)
            }
            HStack {
                TextField("Search city", text: $query, prompt: Text("City name"))
                    .onSubmit(search)
                Button("Search", action: search)
                    .disabled(query.trimmingCharacters(in: .whitespaces).count < 2)
            }
            ForEach(results) { place in
                Button {
                    service.choose(place)
                    results = []; query = ""
                } label: {
                    HStack {
                        Text(place.name)
                        Text(place.detail).font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "checkmark.circle")
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if !note.isEmpty { Text(note).font(.callout).foregroundStyle(.secondary) }
            Picker("Unit", selection: $unit) {
                ForEach(TemperatureUnit.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Text("Turn on the Weather widget in “Widgets On”. Only with it on, a place chosen and the widget visible do the coordinates (rounded, about 1 km) go to Open-Meteo; the city search sends what you type. Data: Open-Meteo.com (CC BY 4.0) and CAMS for air quality.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func search() {
        let name = query
        note = String(localized: "Searching…")
        Task {
            do {
                let found = try await service.search(name)
                guard name == query else { return }
                results = found
                note = found.isEmpty ? String(localized: "No city found.") : ""
            } catch {
                note = String(localized: "Couldn’t search. Check your connection.")
            }
        }
    }
}
