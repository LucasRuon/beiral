import AppKit
@preconcurrency import EventKit
import SwiftUI

/// O que a contagem do próximo evento mostra agora, e quando isso muda. Só lógica, para testar.
enum Countdown {
    struct Config: Equatable {
        /// Quanto antes do começo a contagem aparece.
        var lead: TimeInterval = 15 * 60
        var onlyMeetings = false
        /// Continua no notch com o tempo decorrido enquanto o evento acontece.
        var elapsed = false
        var hidden: Set<String> = []
    }

    enum Phase: Equatable {
        case soon(DayEvent)
        /// Acabou de começar e tem link: cartão com Participar.
        case join(DayEvent)
        /// Acabou de começar, sem link.
        case started(DayEvent)
        case running(DayEvent)

        var event: DayEvent {
            switch self {
            case .soon(let e), .join(let e), .started(let e), .running(let e): e
            }
        }
    }

    /// Por quanto tempo o cartão com Participar espera.
    static let joinWindow: TimeInterval = 5 * 60
    /// Por quanto tempo o "Agora" fica, sem link.
    static let startedWindow: TimeInterval = 60

    /// Identifica a ocorrência: o mesmo evento amanhã é outro.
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

    /// `handled` são as chamadas em que você já clicou (Participar ou Dispensar).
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

    /// Segundos até a tela precisar mudar. Sem nada por perto, só volta para reler o calendário.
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
            // Minutos até o último minuto; aí, segundos.
            next = min(next, left > 60 ? left - (ceil(left / 60) - 1) * 60 : left - (ceil(left) - 1))
        case .running(let e):
            let gone = now.timeIntervalSince(e.start!)
            next = min(next, 60 - gone.truncatingRemainder(dividingBy: 60))
        default: break
        }
        return max(next, 0.05)
    }

    /// "14 min" até faltar um minuto, depois "0:45".
    static func left(_ seconds: TimeInterval) -> String {
        seconds > 60 ? String(localized: "\(Int(ceil(seconds / 60))) min") : TimerService.clock(seconds)
    }

    static func gone(_ seconds: TimeInterval, language: AppLanguage = .current) -> String {
        let m = Int(seconds) / 60
        if m < 60 { return String(localized: "\(m) min ago") }
        // "há 1 h 05" pads the minutes; "1h 5m ago" does not.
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

/// Publica no notch a contagem até o próximo evento e, na hora, o cartão com Participar.
@MainActor
final class EventCountdownService {
    static let shared = EventCountdownService()

    private let store = EKEventStore()
    private let queue = DispatchQueue(label: "beiral.countdown", qos: .utility)
    private var events: [DayEvent] = []
    /// Eventos de mentira do teste (BEIRAL_DEBUG), no lugar do calendário.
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
            // Voltando dos Ajustes do Sistema com o acesso recém-permitido, sem o macOS reabrir o app.
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sync() }
            },
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.load() }
            },
        ]
        sync()
    }

    /// Liga, desliga ou refaz a conta quando os Ajustes (ou a permissão) mudam.
    func sync() {
        let on = wanted && (fake != nil || EKEventStore.authorizationStatus(for: .event) == .fullAccess)
        let new = Self.readConfig()
        guard on != running || (on && new != config) else { return }
        let starting = on && !running
        running = on
        config = new
        if on {
            // Criado antes de a permissão existir, o store continuaria sem enxergar os calendários.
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
            // Para trás: o evento em andamento. Para a frente: a próxima antecedência e folga.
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
        // A cada 5 minutos relê: o calendário pode ter mudado sem avisar, e a janela de 12 h anda.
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

    /// "Participar": abre a chamada e fecha o cartão.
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

    /// Para o teste com BEIRAL_DEBUG: um evento com link daqui a `seconds`, sem tocar no calendário.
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
