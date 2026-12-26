import AppKit

/// Os timers e cronômetros que vivem no notch. Cada um é uma atividade própria; ao terminar, abre um cartão
/// com Parar e Repetir. A lista vai para `timers.json` e volta quando o app reabre.
@MainActor
final class TimerService: ObservableObject {
    static let shared = TimerService()

    @Published private(set) var timers: [NotchTimer] = []
    private var ticker: Timer?
    private let directory: URL
    /// Fins que aconteceram com o app fechado, para avisar quando as atividades estiverem de pé.
    private var late: [UUID] = []

    init(directory: URL = JSONStore.directory) {
        self.directory = directory
        let saved: [NotchTimer] = JSONStore.load("timers", in: directory) ?? []
        (timers, late) = NotchTimer.restore(saved, now: Date())
    }

    var isFull: Bool { timers.count >= NotchTimer.limit }

    /// Na abertura do app.
    func restoreRunning() {
        if !late.isEmpty { AlarmSound.current.play() }
        late = []
        timers.forEach(publish)
        syncTicker()
        save()
    }

    @discardableResult
    func start(_ duration: TimeInterval, name: String? = nil, todo: UUID? = nil) -> UUID? {
        var timer = NotchTimer.countdown(duration, name: name, now: Date())
        timer.todo = todo
        return add(timer)
    }

    @discardableResult
    func start(minutes: Double, name: String? = nil) -> UUID? { start(minutes * 60, name: name) }

    @discardableResult
    func startStopwatch(name: String? = nil) -> UUID? { add(.stopwatch(name: name, now: Date())) }

    private func add(_ t: NotchTimer) -> UUID? {
        // Cheio: um cartão de fim antigo cede o lugar.
        if isFull, let done = timers.first(where: \.isFinished) { cancel(done.id) }
        guard !isFull else { NSSound.beep(); return nil }
        timers.append(t)
        changed(t)
        return t.id
    }

    func toggle(_ id: UUID) {
        update(id) { $0.isRunning ? $0.pause(now: Date()) : $0.resume(now: Date()) }
    }

    func restart(_ id: UUID) {
        // O cartão de fim sai mesmo com a contagem desligada, quando nada toma o lugar dele.
        if timers.contains(where: { $0.id == id && $0.isFinished }) {
            LiveActivityService.shared.remove(Self.activityID(id))
        }
        update(id) { $0.restart(now: Date()) }
    }

    func cancel(_ id: UUID) {
        timers.removeAll { $0.id == id }
        LiveActivityService.shared.remove(Self.activityID(id))
        syncTicker()
        save()
    }

    func cancelAll() { timers.map(\.id).forEach(cancel) }

    /// Só para o teste com BEIRAL_DEBUG: faz o primeiro timer terminar agora.
    func finishFirst() {
        guard let i = timers.firstIndex(where: { !$0.isStopwatch && !$0.isFinished }) else { return }
        timers[i].anchor = Date()
        tick()
    }

    private func update(_ id: UUID, _ change: (inout NotchTimer) -> Void) {
        guard let i = timers.firstIndex(where: { $0.id == id }) else { return }
        change(&timers[i])
        // Uma atividade dispensada volta quando você mexe no timer.
        LiveActivityService.shared.undismiss(Self.activityID(id))
        changed(timers[i])
    }

    private func changed(_ t: NotchTimer) {
        publish(t)
        syncTicker()
        save()
    }

    private func save() { JSONStore.save(timers, as: "timers", in: directory) }

    // MARK: Relógio

    private func syncTicker() {
        let needed = timers.contains { $0.isRunning || $0.isFinished }
        guard needed != (ticker != nil) else { return }
        guard needed else { ticker?.invalidate(); ticker = nil; return }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func tick() {
        let now = Date()
        var finished = false
        for i in timers.indices {
            // Numa cópia: escrever no array publicado sem mudança redesenharia quem o observa.
            var due = timers[i]
            if due.finishIfDue(now: now) {
                timers[i] = due
                finished = true
                publish(due)
            } else if due.isRunning {
                publish(timers[i])
            }
        }
        if finished { AlarmSound.current.play(); save() }
        // O cartão de fim já saiu do notch: o timer sai da lista.
        for t in timers where t.finishedAt.map({ now.timeIntervalSince($0) >= NotchTimer.linger }) ?? false { cancel(t.id) }
    }

    private func publish(_ t: NotchTimer) {
        let id = Self.activityID(t.id), now = Date()
        if let done = t.finishedAt {
            LiveActivityService.shared.post(LiveActivity(
                id: id, kind: .timerDone, symbol: "timer", tint: .orange, title: t.name,
                detail: String(localized: "Time’s up"), progress: nil, priority: 70), duration: max(NotchTimer.linger - now.timeIntervalSince(done), 1))
            return
        }
        // Pausado há mais de um minuto sai do notch, para não ficar no caminho do topo da tela.
        let left = t.pausedAt.map { NotchTimer.linger - now.timeIntervalSince($0) }
        if let left, left <= 0 { return }
        LiveActivityService.shared.post(LiveActivity(
            id: id, kind: .timer, symbol: left != nil ? "pause.fill" : t.isStopwatch ? "stopwatch" : "timer",
            tint: .orange, title: t.name, detail: t.clock(at: now), progress: t.progress(at: now), priority: 10),
            duration: left)
    }

    // MARK: Atividades

    nonisolated static func activityID(_ id: UUID) -> String { "timer.\(id.uuidString)" }

    nonisolated static func timerID(activity: String) -> UUID? {
        activity.hasPrefix("timer.") ? UUID(uuidString: String(activity.dropFirst("timer.".count))) : nil
    }

    nonisolated static func clock(_ s: TimeInterval) -> String { TimerDuration.clock(s) }
}

/// Pausar, retomar e cancelar o que uma atividade do notch mostra (timer, cronômetro ou Pomodoro).
@MainActor
enum ActivityControls {
    /// `nil` = a atividade não tem controles.
    static func isRunning(_ activity: LiveActivity) -> Bool? {
        guard activity.kind == .timer else { return nil }
        if activity.id == "pomodoro" {
            // O aviso de fim de fase não tem anel nem o que pausar.
            return activity.progress == nil ? nil : PomodoroService.shared.isRunning
        }
        guard let id = TimerService.timerID(activity: activity.id) else { return nil }
        return TimerService.shared.timers.first { $0.id == id }?.isRunning
    }

    static func toggle(_ activity: LiveActivity) {
        if activity.id == "pomodoro" { PomodoroService.shared.toggle() }
        else if let id = TimerService.timerID(activity: activity.id) { TimerService.shared.toggle(id) }
    }

    static func cancel(_ activity: LiveActivity) {
        if activity.id == "pomodoro" { PomodoroService.shared.reset() }
        else if let id = TimerService.timerID(activity: activity.id) { TimerService.shared.cancel(id) }
    }

    static func stop(_ activity: LiveActivity) {
        if let id = TimerService.timerID(activity: activity.id) { TimerService.shared.cancel(id) }
    }

    static func restart(_ activity: LiveActivity) {
        if let id = TimerService.timerID(activity: activity.id) { TimerService.shared.restart(id) }
    }
}

/// Submenu "Timer" da barra de menus.
@MainActor
enum TimerMenu {
    static func make(target: AppDelegate) -> NSMenu {
        let menu = NSMenu(title: "Timer")
        for (label, m) in [(String(localized: "1 minute"), 1), (String(localized: "5 minutes"), 5), (String(localized: "10 minutes"), 10), (String(localized: "15 minutes"), 15),
                           (String(localized: "25 minutes"), 25), (String(localized: "30 minutes"), 30), (String(localized: "1 hour"), 60)] {
            let item = NSMenuItem(title: label, action: #selector(AppDelegate.startTimer(_:)), keyEquivalent: "")
            item.tag = m
            item.target = target
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for (title, action) in [(String(localized: "Stopwatch"), #selector(AppDelegate.startStopwatch)),
                                (String(localized: "Stop All"), #selector(AppDelegate.stopTimers))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = target
            menu.addItem(item)
        }
        return menu
    }
}
