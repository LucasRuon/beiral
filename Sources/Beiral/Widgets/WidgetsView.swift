import SwiftUI

/// Widgets in the Widgets area of the open notch.
enum WidgetKind: String, CaseIterable, Identifiable {
    case calendar, notes, todos, pomodoro, timers, clipboard, mirror, pulse, shortcuts, terminal, prompter, volume, usage, weather
    var id: String { rawValue }
    var title: String {
        switch self {
        case .calendar: String(localized: "Calendar")
        case .notes: String(localized: "Notes")
        case .todos: "To-dos"
        case .pomodoro: String(localized: "Pomodoro")
        case .timers: String(localized: "Timers")
        case .clipboard: String(localized: "clipboard.widget", defaultValue: "Clipboard")
        case .mirror: String(localized: "mirror.widget", defaultValue: "Mirror")
        case .pulse: String(localized: "Pulse")
        case .shortcuts: String(localized: "Shortcuts")
        case .terminal: String(localized: "Terminal")
        case .prompter: String(localized: "Prompter")
        case .volume: String(localized: "Volume")
        case .usage: String(localized: "AI Usage")
        case .weather: String(localized: "Weather")
        }
    }
    var symbol: String {
        switch self {
        case .calendar: "calendar"
        case .notes: "note.text"
        case .todos: "checklist"
        case .pomodoro: "brain.head.profile"
        case .timers: "timer"
        case .clipboard: "doc.on.clipboard"
        case .mirror: "camera.fill"
        case .pulse: "waveform.path.ecg"
        case .shortcuts: "bolt.fill"
        case .terminal: "terminal.fill"
        case .prompter: "text.alignleft"
        case .volume: "speaker.wave.2.fill"
        case .usage: "gauge.with.dots.needle.50percent"
        case .weather: "cloud.sun.fill"
        }
    }
    var prefKey: String { "widget.\(rawValue)" }
    var isEnabled: Bool { UserDefaults.standard.bool(forKey: prefKey) }
    static var enabled: [WidgetKind] { allCases.filter(\.isEnabled) }
}

/// Resources held by widgets outside the window (camera, sampler, microphone). Stops them when notch windows are
/// rebuilt: SwiftUI does not always call `onDisappear` on outgoing views.
@MainActor
enum WidgetResources {
    static func releaseAll() {
        MirrorSession.shared.releaseAll()
        PulseSampler.shared.releaseAll()
        // Reading in the floating window is independent of the notch and continues.
        if !PrompterService.shared.windowOpen { PrompterService.shared.pause() }
    }
}

/// Widgets area: enabled widgets outside the Home row. Icon rail on the left; selected widget fills the rest.
struct WidgetsView: View {
    @AppStorage(Pref.widgetSelected) private var selectedRaw = WidgetKind.calendar.rawValue
    @AppStorage(Pref.widgetsRevision) private var revision = 0
    @ObservedObject private var nook = NookStore.shared
    /// When the Calendar area is enabled, its widget is not repeated here.
    @AppStorage(Pref.calendarArea) private var calendarArea = true

    private var kinds: [WidgetKind] { _ = (revision, calendarArea); return nook.outside }
    private var selected: WidgetKind? {
        kinds.first { $0.rawValue == selectedRaw } ?? kinds.first
    }

    var body: some View {
        HStack(spacing: 12) {
            LazyVGrid(columns: [GridItem(.fixed(26), spacing: 2), GridItem(.fixed(26), spacing: 2)], spacing: 2) {
                ForEach(kinds) { k in
                    Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { selectedRaw = k.rawValue } } label: {
                        Image(systemName: k.symbol)
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 26, height: 26)
                            .background(selected == k ? Color.white.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(k.title)
                }
            }
            .padding(3)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .fixedSize(horizontal: true, vertical: false)

            Group {
                switch selected {
                case .calendar: CalendarWidget()
                case .notes: NotesWidget()
                case .todos: TodosWidget()
                case .pomodoro: PomodoroWidget()
                case .timers: TimersWidget()
                case .clipboard: ClipboardWidget()
                case .mirror: MirrorWidget()
                case .pulse: PulseWidget()
                case .shortcuts: ShortcutsWidget()
                case .terminal: TerminalWidget()
                case .prompter: PrompterWidget()
                case .volume: VolumeWidget().widgetCard()
                case .usage: AIUsageWidget().widgetCard()
                case .weather: WeatherWidget().widgetCard()
                case nil: Text("The widgets that are on are already in Home. Terminal and Prompter, when on, show up here.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .id(selected)
            .transition(.opacity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Shared background for widget cards.
extension View {
    func widgetCard(padding: CGFloat = 10) -> some View {
        self.padding(padding)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Stores a Codable list in `~/Library/Application Support/Beiral/<nome>.json`.
enum JSONStore {
    /// `BEIRAL_DATA_DIR` (only with BEIRAL_DEBUG=1) changes the folder for testing without touching real data.
    static let directory: URL = {
        let env = ProcessInfo.processInfo.environment
        if env["BEIRAL_DEBUG"] != nil, let p = env["BEIRAL_DATA_DIR"] { return URL(fileURLWithPath: p, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Beiral", isDirectory: true)
    }()

    static func load<T: Decodable>(_ name: String, as: T.Type = T.self, in dir: URL = directory) -> T? {
        let file = dir.appendingPathComponent("\(name).json")
        guard let data = try? Data(contentsOf: file) else { return nil }
        if let v = try? JSONDecoder().decode(T.self, from: data) { return v }
        // If an existing file cannot decode (corrupt or a different format), saves a copy before the next save overwrites
        // it and erases user data.
        let bak = file.deletingPathExtension().appendingPathExtension("corrompido.json")
        try? FileManager.default.removeItem(at: bak)
        try? FileManager.default.copyItem(at: file, to: bak)
        NSLog("Beiral: couldn’t read %@; copy at %@", file.lastPathComponent, bak.lastPathComponent)
        return nil
    }
    static func save<T: Encodable>(_ value: T, as name: String, in dir: URL = directory) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: dir.appendingPathComponent("\(name).json"), options: .atomic)
    }
}

/// Coalesces consecutive writes to the same file: typing or dragging a slider writes once, half a second after the
/// last change (at most 2 s after the first for continuous typing). `flush` writes pending data immediately (called
/// on app exit).
@MainActor
final class DelayedSaver {
    static let shared = DelayedSaver()
    private let delay: TimeInterval, limit: TimeInterval
    private var pending: [String: (work: DispatchWorkItem, save: () -> Void, since: Date)] = [:]

    init(delay: TimeInterval = 0.5, limit: TimeInterval = 2) { self.delay = delay; self.limit = limit }

    func schedule(_ name: String, _ save: @escaping () -> Void) {
        pending[name]?.work.cancel()
        let since = pending[name]?.since ?? Date()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.pending.removeValue(forKey: name)?.save() }
        }
        pending[name] = (work, save, since)
        let left = max(limit - Date().timeIntervalSince(since), 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + min(delay, left), execute: work)
    }

    func flush() {
        let all = pending.values
        pending = [:]
        for p in all { p.work.cancel(); p.save() }
    }
}
