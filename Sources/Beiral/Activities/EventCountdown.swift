import AppKit
@preconcurrency import EventKit
import SwiftUI

/// What the next event countdown shows now, and when it changes. Pure logic for testing.
enum Countdown {
    struct Config: Equatable {
        /// How long before the start to show the countdown.
        var lead: TimeInterval = 15 * 60
        var onlyMeetings = false
        /// Keep elapsed time in the notch while the event is in progress.
        var elapsed = false
        var hidden: Set<String> = []
    }

    enum Phase: Equatable {
        case soon(DayEvent)
        /// Just started with a link: show the Join card.
        case join(DayEvent)
        /// Just started without a link.
        case started(DayEvent)
        case running(DayEvent)

        var event: DayEvent {
            switch self {
            case .soon(let e), .join(let e), .started(let e), .running(let e): e
            }
        }
    }

    /// How long the Join card waits.
    static let joinWindow: TimeInterval = 5 * 60
    /// How long "Now" remains visible without a link.
    static let startedWindow: TimeInterval = 60

    /// Identify the occurrence: the same event tomorrow is a different occurrence.
    static func key(_ e: DayEvent) -> String {
        "\(e.itemID ?? e.title)-\(Int(e.start?.timeIntervalSince1970 ?? 0))"
    }

    private static func candidates(_ events: [DayEvent], now: Date, _ c: Config) -> [DayEvent] {
        events.filter { e in
            guard !e.isAllDay, !e.declined, e.start != nil, let end = e.end, end > now else { return false }
            if let id = e.calendarID, c.hidden.contains(id) { return false }
            return !c.onlyMeetings || e.meeting != nil
        }
    }

    /// `handled` contains calls already clicked (Join or Dismiss).
    static func phase(_ events: [DayEvent], now: Date, _ c: Config, handled: Set<String> = []) -> Phase? {
        let open = candidates(events, now: now, c)
        let begun = open.filter { $0.start! <= now }.sorted { $0.start! > $1.start! }
        if let e = begun.first(where: { $0.meeting != nil && now < $0.start!.addingTimeInterval(joinWindow) && !handled.contains(key($0)) }) {
            return .join(e)
        }
        if let e = open.filter({ $0.start! > now && $0.start! <= now.addingTimeInterval(c.lead) }).min(by: { $0.start! < $1.start! }) {
            return .soon(e)
        }
        if let e = begun.first(where: { $0.meeting == nil && now < $0.start!.addingTimeInterval(startedWindow) }) {
            return .started(e)
        }
        if c.elapsed, let e = begun.first { return .running(e) }
        return nil
    }

    /// Seconds until the display needs to change. With nothing nearby, wake only to reread the calendar.
    static func delay(_ events: [DayEvent], now: Date, _ c: Config, handled: Set<String> = [], idle: TimeInterval = 300) -> TimeInterval {
        var next = idle
        for e in candidates(events, now: now, c) {
            let start = e.start!
            for edge in [start.addingTimeInterval(-c.lead), start, start.addingTimeInterval(startedWindow),
                         start.addingTimeInterval(joinWindow), e.end!] where edge > now {
                next = min(next, edge.timeIntervalSince(now))
            }
        }
        switch phase(events, now: now, c, handled: handled) {
        case .soon(let e):
            let left = e.start!.timeIntervalSince(now)
            // Minutes until the last minute, then seconds.
            next = min(next, left > 60 ? left - (ceil(left / 60) - 1) * 60 : left - (ceil(left) - 1))
        case .running(let e):
            let gone = now.timeIntervalSince(e.start!)
            next = min(next, 60 - gone.truncatingRemainder(dividingBy: 60))
        default: break
        }
        return max(next, 0.05)
    }

    /// "14 min" until one minute remains, then "0:45".
    static func left(_ seconds: TimeInterval) -> String {
        seconds > 60 ? String(localized: "\(Int(ceil(seconds / 60))) min") : TimerService.clock(seconds)
    }

    static func gone(_ seconds: TimeInterval, language: AppLanguage = .current) -> String {
        let m = Int(seconds) / 60
        if m < 60 { return String(localized: "\(m) min ago") }
        // Portuguese elapsed-time formatting pads minutes; English does not.
        let rest = String(format: language == .portuguese ? "%02d" : "%d", m % 60)
        return String(localized: "\(m / 60)h \(rest)m ago")
    }

    static func activity(_ phase: Phase, now: Date) -> LiveActivity {
        let e = phase.event
        let tint = e.color.map(Color.init(cgColor:)) ?? .blue
        let symbol = e.meeting != nil ? "video.fill" : "calendar"
        let id = "calendar-" + key(e)
        let start = e.start ?? now
        let time = start.formatted(date: .omitted, time: .shortened)
        switch phase {
        case .soon:
            let text = left(start.timeIntervalSince(now))
            return LiveActivity(id: id, kind: .event, symbol: symbol, tint: tint, title: e.title, detail: text,
                                priority: 33, inlineDetail: String(localized: "in \(text) · \(time)"))
        case .join:
            return LiveActivity(id: id, kind: .eventNow, symbol: symbol, tint: tint, title: e.title, detail: String(localized: "Now"), priority: 65)
        case .started:
            return LiveActivity(id: id, kind: .event, symbol: symbol, tint: tint, title: e.title, detail: String(localized: "Now"), priority: 33)
        case .running:
            return LiveActivity(id: id, kind: .event, symbol: symbol, tint: tint, title: e.title,
                                detail: gone(now.timeIntervalSince(start)), priority: 8)
        }
    }
}

/// Publish the next event countdown in the notch, followed by the Join card at the start.
@MainActor
final class EventCountdownService {
    static let shared = EventCountdownService()

    private let store = EKEventStore()
    private let queue = DispatchQueue(label: "beiral.countdown", qos: .utility)
    private var events: [DayEvent] = []
    /// Test events (BEIRAL_DEBUG), replacing the calendar.
    private var fake: [DayEvent]?
    private var handled = Set<String>()
    private var shown: (id: String, event: DayEvent)?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var config = Countdown.Config()
    private var running = false
    private var loaded = Date.distantPast
    private var request = 0

    private static func readConfig() -> Countdown.Config {
        let d = UserDefaults.standard
        return Countdown.Config(lead: TimeInterval(max(d.integer(forKey: Pref.calendarLead), 1) * 60),
                                onlyMeetings: d.bool(forKey: Pref.calendarOnlyMeetings),
                                elapsed: d.bool(forKey: Pref.calendarElapsed),
                                hidden: Set(d.stringArray(forKey: Pref.calendarHidden) ?? []))
    }

    private var wanted: Bool {
        Preferences.liveActivitiesEnabled && UserDefaults.standard.bool(forKey: Pref.calendarCountdown)
    }

    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sync() }
            },
            center.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.load() }
            },
            center.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.load() }
            },
            // Returning from System Settings with access just granted, without macOS reopening the app.
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sync() }
            },
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.load() }
            },
        ]
        sync()
    }

    /// Enable, disable or recalculate when settings or permission change.
    func sync() {
        let on = wanted && (fake != nil || EKEventStore.authorizationStatus(for: .event) == .fullAccess)
        let new = Self.readConfig()
        guard on != running || (on && new != config) else { return }
        let starting = on && !running
        running = on
        config = new
        if on {
            // A store created before permission was granted would still be unable to see calendars.
            if starting { store.reset() }
            load()
        } else {
            timer?.invalidate(); timer = nil
            events = []
            clear()
        }
    }

    private func load() {
        guard running else { return }
        loaded = Date()
        if let fake { events = fake; return tick() }
        request += 1
        let id = request
        nonisolated(unsafe) let store = self.store
        queue.async {
            let now = Date()
            // Look backward for the current event, forward for the next lead time and buffer.
            let found = store.events(matching: store.predicateForEvents(withStart: now.addingTimeInterval(-12 * 3600),
                                                                        end: now.addingTimeInterval(12 * 3600), calendars: nil))
                .enumerated().map { DayEvent($1, id: $0) }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard self.request == id, self.running else { return }
                self.events = found
                self.tick()
            } }
        }
    }

    private func tick() {
        timer?.invalidate(); timer = nil
        guard running else { return }
        let now = Date()
        if let phase = Countdown.phase(events, now: now, config, handled: handled) {
            let a = Countdown.activity(phase, now: now)
            if let old = shown, old.id != a.id { LiveActivityService.shared.remove(old.id) }
            shown = (a.id, phase.event)
            LiveActivityService.shared.post(a)
        } else {
            clear()
        }
        // Reread every 5 minutes: calendars can change silently, and the 12 h window advances.
        let delay = Countdown.delay(events, now: now, config, handled: handled)
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if Date().timeIntervalSince(self.loaded) >= 300 { self.load() } else { self.tick() }
            }
        }
        t.tolerance = min(delay / 20, 1)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func clear() {
        if let old = shown { LiveActivityService.shared.remove(old.id) }
        shown = nil
    }

    /// "Join": open the call and close the card.
    func join() {
        guard let e = shown?.event, let url = e.meeting else { return }
        NSWorkspace.shared.open(url)
        dismiss()
    }

    func dismiss() {
        guard let e = shown?.event else { return }
        handled.insert(Countdown.key(e))
        clear()
        tick()
    }

    /// BEIRAL_DEBUG test: an event with a link in `seconds`, without touching the calendar.
    func debugEvent(in seconds: TimeInterval) {
        let start = Date().addingTimeInterval(seconds)
        fake = [DayEvent(id: 0, title: String(localized: "Test meeting"), start: start, end: start.addingTimeInterval(1800), isAllDay: false,
                         color: NSColor.systemPurple.cgColor, itemID: "teste",
                         meeting: URL(string: "https://meet.google.com/aaa-bbbb-ccc"))]
        handled = []
        running = false
        sync()
    }

    func debugClear() {
        guard fake != nil else { return }
        fake = nil
        running = false
        clear()
        sync()
    }
}
