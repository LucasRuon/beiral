import EventKit
import SwiftUI

/// Bottom-aligned lock screen cards: optional large artwork, player, lyrics, agents, widgets and status row. With
/// nothing to show, the entire window is transparent.
struct LockScreenView: View {
    let isPreview: Bool
    /// Artwork and lyrics side by side.
    var wide = false
    var coverSide: CGFloat = 280
    @EnvironmentObject private var media: NowPlayingService
    @ObservedObject private var timer = TimerService.shared
    @ObservedObject private var pomodoro = PomodoroService.shared
    @ObservedObject private var todos = TodoStore.shared
    @ObservedObject private var agents = AgentStore.shared
    @StateObject private var events = NextEventModel()
    @StateObject private var lyrics = LyricsService()
    @StateObject private var status = LockStatusModel()
    @AppStorage(Pref.lockMusic) private var showMusic = true
    @AppStorage(Pref.lockBattery) private var showBattery = true
    @AppStorage(Pref.lockTimers) private var showTimers = true
    @AppStorage(Pref.lockCalendar) private var showCalendar = false
    @AppStorage(Pref.lockTodos) private var showTodos = false
    @AppStorage(Pref.lockArtwork) private var fullArtwork = false
    @AppStorage(Pref.lockLyrics) private var showLyrics = false
    @AppStorage(Pref.lockAgents) private var showAgents = false
    @AppStorage(Pref.lockStatusRow) private var statusRow = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let track = showMusic ? media.track : nil
            let rows = rows(now: ctx.date)
            let sessions = showAgents ? LockAgents.shown(agents.sessions) : []
            // When the timer or event card is enabled, the status row does not duplicate it.
            let items = statusRow ? status.items(now: ctx.date, event: showCalendar ? nil : events.next(now: ctx.date),
                                                 timers: showTimers ? [] : timer.timers) : []
            VStack(spacing: 8) {
                // Lower priority: whatever space remains after the artwork and cards.
                Spacer(minLength: 0).layoutPriority(-1)
                if let track {
                    music(track)
                }
                if !sessions.isEmpty { card { LockAgentList(sessions: sessions, now: ctx.date) } }
                if !rows.isEmpty { card { LockWidgetList(rows: rows) } }
                if !items.isEmpty { LockStatusRow(items: items) }
                if isPreview && track == nil && rows.isEmpty && sessions.isEmpty && items.isEmpty {
                    card { Text("Nothing to show right now").font(.system(size: 13)).foregroundStyle(.secondary) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(.white)
        .onAppear {
            if showCalendar || (statusRow && LockStatusModel.isOn(.event)) { events.start() }
            if statusRow { status.start() }
            loadLyrics(media.track)
        }
        .onChange(of: media.track) { _, t in loadLyrics(t) }
        .onDisappear { events.stop(); status.stop(); lyrics.load(nil, from: nil) }
    }

    /// Without music on screen, nothing is sent to LRCLIB, even with lyrics enabled.
    nonisolated static func sendsLyricsQuery(music: Bool, lyrics: Bool) -> Bool { music && lyrics }

    private func loadLyrics(_ track: NowPlayingService.Track?) {
        lyrics.load(Self.sendsLyricsQuery(music: showMusic, lyrics: showLyrics) ? track : nil, from: media.source)
    }

    /// Player, with large artwork and lyrics when enabled.
    @ViewBuilder private func music(_ track: NowPlayingService.Track) -> some View {
        let lines = showLyrics ? lyrics.state.lines : nil
        if wide {
            HStack(alignment: .bottom, spacing: 24) {
                player(track).frame(width: LockLayoutMath.narrow)
                if let lines {
                    LockLyrics(lines: lines).frame(maxWidth: .infinity).frame(maxHeight: coverSide + 100)
                }
            }
            // Without lyrics, center the player instead of aligning it left.
            .frame(maxWidth: .infinity)
        } else {
            player(track).frame(maxWidth: LockLayoutMath.narrow)
            if let lines { card { LockLyrics(lines: lines) } }
        }
    }

    private func player(_ track: NowPlayingService.Track) -> some View {
        VStack(spacing: 8) {
            if fullArtwork {
                ArtworkView(image: media.artwork, cornerRadius: 24)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: coverSide, maxHeight: coverSide)
                    .shadow(color: .black.opacity(0.45), radius: 20, y: 8)
            }
            card { LockPlayer(track: track, showsCover: !fullArtwork) }
        }
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .padding(14)
            .frame(maxWidth: .infinity)
            .modifier(LockCardBackground(radius: 22))
            // In the side-by-side layout, the window is wide; the cards are not.
            .frame(maxWidth: LockLayoutMath.narrow)
    }

    private func rows(now: Date) -> [LockRow] {
        var rows: [LockRow] = []
        // Items already shown in the status row are not repeated in the list.
        func inRow(_ s: LockStatus) -> Bool { statusRow && LockStatusModel.isOn(s) }
        if showCalendar, let e = events.next(now: now), let start = e.start {
            rows.append(LockRow(id: "event", symbol: "calendar", title: e.title,
                                value: NextEvent.when(start: start, now: now)))
        }
        if showTodos {
            let open = todos.items.filter { !$0.done && !$0.isArchived }
            if let first = open.first {
                rows.append(LockRow(id: "todos", symbol: "checklist", title: first.text,
                                    value: open.count == 1 ? String(localized: "1 to-do") : String(localized: "\(open.count) to-dos")))
            }
        }
        if showTimers {
            rows += LockRow.timers(timer.timers, now: now)
        }
        if showTimers, pomodoro.isRunning {
            rows.append(LockRow(id: "pomodoro", symbol: pomodoro.phase.symbol, title: pomodoro.phase.title,
                                value: TimerService.clock(pomodoro.remaining)))
        }
        if showBattery, !inRow(.macBattery), let b = BatteryMonitor.read() {
            rows.append(LockRow(id: "battery", symbol: b.charging ? "battery.100percent.bolt" : BatteryMonitor.batterySymbol(b.percent),
                                title: b.charging ? String(localized: "Charging") : String(localized: "Battery"), value: "\(b.percent)%"))
        }
        return rows
    }
}

/// Card background: dark or glass.
struct LockCardBackground: ViewModifier {
    let radius: CGFloat
    @AppStorage(Pref.lockGlass) private var glass = false
    @AppStorage(Pref.lockDarker) private var darker = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if glass {
            content.background(.black.opacity(darker ? 0.45 : 0), in: shape).glassEffect(.regular, in: shape)
        } else {
            content.background(.black.opacity(darker ? 0.95 : 0.82), in: shape)
        }
    }
}

struct LockRow: Identifiable, Equatable {
    let id: String
    let symbol: String
    let title: String
    let value: String
    /// Timer row: adds pause and cancel buttons.
    var timer: UUID?
    var isPaused = false

    /// Show a few timers and a count for the rest.
    static let timerLimit = 3

    /// Running or paused timers; finished timers are removed.
    static func timers(_ timers: [NotchTimer], now: Date) -> [LockRow] {
        let alive = timers.filter { !$0.isFinished && ($0.isStopwatch || $0.value(at: now) > 0) }
        var rows = alive.prefix(timerLimit).map {
            LockRow(id: $0.id.uuidString, symbol: $0.isStopwatch ? "stopwatch" : "timer", title: $0.name,
                    value: $0.clock(at: now), timer: $0.id, isPaused: !$0.isRunning)
        }
        if alive.count > timerLimit {
            rows.append(LockRow(id: "more-timers", symbol: "ellipsis", title: String(localized: "More timers"), value: "+\(alive.count - timerLimit)"))
        }
        return rows
    }
}

private struct LockWidgetList: View {
    let rows: [LockRow]
    var body: some View {
        VStack(spacing: 7) {
            ForEach(rows) { r in
                HStack(spacing: 8) {
                    Image(systemName: r.symbol).frame(width: 20).foregroundStyle(.secondary)
                    Text(r.title).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(r.value).monospacedDigit().foregroundStyle(r.isPaused ? .tertiary : .secondary).fixedSize()
                    if let id = r.timer {
                        button(r.isPaused ? "play.fill" : "pause.fill", r.isPaused ? String(localized: "Continue") : String(localized: "Pause")) {
                            TimerService.shared.toggle(id)
                        }
                        button("xmark", String(localized: "Cancel")) { TimerService.shared.cancel(id) }
                    }
                }
                .font(.system(size: 12, weight: .medium))
            }
        }
    }

    private func button(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold))
                .frame(width: 20, height: 20)
                .background(.white.opacity(0.14), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct LockPlayer: View {
    let track: NowPlayingService.Track
    let showsCover: Bool
    @EnvironmentObject private var media: NowPlayingService

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                if showsCover { ArtworkView(image: media.artwork, cornerRadius: 10).frame(width: 48, height: 48) }
                VStack(alignment: .leading, spacing: 1) {
                    MarqueeText(text: track.title, font: .system(size: 14, weight: .semibold))
                    MarqueeText(text: track.artist, font: .system(size: 12), color: .secondary)
                }
                MusicBars(isPlaying: media.isPlaying).frame(width: 18, height: 16)
            }
            ProgressRow(duration: track.duration)
            PlaybackControls()
        }
    }
}

/// Next timed event. Only read Calendar if access was already granted: never prompt over the lock screen.
@MainActor
final class NextEventModel: ObservableObject {
    @Published private(set) var events: [DayEvent] = []
    private var timer: Timer?
    private let store = EKEventStore()
    private let queue = DispatchQueue(label: "beiral.lock.calendar", qos: .utility)

    func start() {
        guard timer == nil, EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return }
        load()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] timer in
            // The window may disappear without `onDisappear`.
            guard self != nil else { timer.invalidate(); return }
            MainActor.assumeIsolated { self?.load() }
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    func next(now: Date) -> DayEvent? { NextEvent.pick(events, now: now) }

    private func load() {
        nonisolated(unsafe) let store = self.store
        let hidden = EventFilter.current.hidden
        queue.async {
            let now = Date()
            let predicate = store.predicateForEvents(withStart: now, end: now.addingTimeInterval(24 * 3600), calendars: nil)
            let found = store.events(matching: predicate)
                .filter { !hidden.contains($0.calendar?.calendarIdentifier ?? "") }.enumerated().map { i, e in
                DayEvent(id: i, title: e.title ?? String(localized: "Untitled"), start: e.startDate, end: e.endDate, isAllDay: e.isAllDay, color: nil)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.events = found } }
        }
    }
}

enum NextEvent {
    /// How long a recently started event still takes precedence over the next one.
    static let justStarted: TimeInterval = 10 * 60

    /// The next event to start (or one that just started). Only if none exists, use an ongoing event: otherwise a
    /// day-long block ("Office", 9 to 18) would hide meetings. Events marked all-day are excluded.
    static func pick(_ events: [DayEvent], now: Date) -> DayEvent? {
        let open = events.filter { !$0.isAllDay && ($0.end ?? .distantPast) > now && $0.start != nil }
        let upcoming = open.filter { $0.start! > now.addingTimeInterval(-justStarted) }
        return upcoming.min { $0.start! < $1.start! } ?? open.max { $0.start! < $1.start! }
    }

    static func when(start: Date, now: Date, calendar: Calendar = .current) -> String {
        if start <= now { return String(localized: "Now") }
        let time = start.formatted(date: .omitted, time: .shortened)
        return calendar.isDate(start, inSameDayAs: now) ? time : String(localized: "Tomorrow \(time)")
    }
}
