import Foundation

/// Um timer (contagem regressiva) ou um cronômetro. Só valores: as contas não dependem do relógio de fora.
struct NotchTimer: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// 0 = cronômetro.
    var duration: TimeInterval
    /// Preenchida enquanto roda: o fim da contagem ou o começo do cronômetro.
    var anchor: Date?
    /// Parado: o que falta (contagem) ou o que já passou (cronômetro).
    var held: TimeInterval = 0
    var pausedAt: Date?
    var finishedAt: Date?
    /// Timer de foco: a tarefa de onde ele saiu.
    var todo: UUID?

    /// Quantos cabem ao mesmo tempo.
    static let limit = 8
    /// Quanto o cartão de fim (e o timer pausado) fica no notch.
    static let linger: TimeInterval = 60
    /// Fim que passou com o app fechado há menos que isto ainda é avisado.
    static let lateNotice: TimeInterval = 3600

    static func countdown(_ duration: TimeInterval, name: String? = nil, now: Date) -> NotchTimer {
        NotchTimer(name: clean(name) ?? String(localized: "\(TimerDuration.title(duration)) timer"), duration: duration,
                   anchor: now.addingTimeInterval(duration))
    }

    static func stopwatch(name: String? = nil, now: Date) -> NotchTimer {
        NotchTimer(name: clean(name) ?? String(localized: "Stopwatch"), duration: 0, anchor: now)
    }

    private static func clean(_ name: String?) -> String? {
        let t = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return t.isEmpty ? nil : t
    }

    var isStopwatch: Bool { duration == 0 }
    var isRunning: Bool { anchor != nil }
    var isFinished: Bool { finishedAt != nil }

    /// O que falta (contagem) ou o que já passou (cronômetro).
    func value(at now: Date) -> TimeInterval {
        guard let anchor else { return held }
        return max(isStopwatch ? now.timeIntervalSince(anchor) : anchor.timeIntervalSince(now), 0)
    }

    /// Texto do tempo: a contagem arredonda para cima (0:00 só no fim), o cronômetro para baixo.
    func clock(at now: Date) -> String {
        let v = value(at: now)
        return TimerDuration.clock(isStopwatch ? v.rounded(.down) : v)
    }

    func progress(at now: Date) -> Double? {
        isStopwatch ? nil : min(max(1 - value(at: now).rounded(.up) / duration, 0), 1)
    }

    mutating func pause(now: Date) {
        guard isRunning, !isFinished else { return }
        held = value(at: now)
        anchor = nil
        pausedAt = now
    }

    mutating func resume(now: Date) {
        guard !isRunning, !isFinished else { return }
        anchor = now.addingTimeInterval(isStopwatch ? -held : held)
        pausedAt = nil
    }

    /// Começa de novo, do zero.
    mutating func restart(now: Date) {
        anchor = isStopwatch ? now : now.addingTimeInterval(duration)
        held = 0
        pausedAt = nil
        finishedAt = nil
    }

    /// A contagem chegou ao fim.
    mutating func finishIfDue(now: Date) -> Bool {
        guard !isStopwatch, !isFinished, let anchor, anchor <= now else { return false }
        self.anchor = nil
        held = 0
        finishedAt = now
        return true
    }

    /// O que volta ao reabrir o app: os cartões de fim já vistos saem, e o que acabou com o app fechado é
    /// avisado se foi há pouco (`late` = ids a avisar).
    static func restore(_ saved: [NotchTimer], now: Date) -> (timers: [NotchTimer], late: [UUID]) {
        var late: [UUID] = []
        let timers = saved.compactMap { saved -> NotchTimer? in
            var t = saved
            if t.isFinished { return nil }
            guard !t.isStopwatch, let end = t.anchor, end <= now else { return t }
            guard now.timeIntervalSince(end) <= lateNotice, t.finishIfDue(now: now) else { return nil }
            late.append(t.id)
            return t
        }
        return (timers, late)
    }
}

/// Durações digitadas e mostradas.
enum TimerDuration {
    static let maximum: TimeInterval = 24 * 3600

    static func clock(_ s: TimeInterval) -> String {
        let t = Int(ceil(max(s, 0)))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    /// "45 s", "5 min", "1 h 30 min".
    static func title(_ s: TimeInterval) -> String {
        let t = Int(s.rounded())
        let parts = [(t / 3600, "h"), (t % 3600 / 60, "min"), (t % 60, "s")].filter { $0.0 > 0 }
        return parts.isEmpty ? "0 s" : parts.map { "\($0.0) \($0.1)" }.joined(separator: " ")
    }

    /// Aceita "25" (minutos), "2:30", "1:00:00", "1h30", "45s" e "10 min". `nil` se não der para entender.
    static func parse(_ text: String) -> TimeInterval? {
        let t = text.lowercased().replacingOccurrences(of: " ", with: "")
        let total: TimeInterval?
        if t.contains(":") {
            let parts = t.split(separator: ":", omittingEmptySubsequences: false).map { number($0) }
            guard (2...3).contains(parts.count), !parts.contains(nil) else { return nil }
            total = parts.reduce(0) { $0 * 60 + TimeInterval($1!) }
        } else if let m = number(t[...]) {
            total = TimeInterval(m) * 60
        } else if let m = t.wholeMatch(of: #/(?:(\d{1,5})h)?(?:(\d{1,5})(?:min|m|(?!\d|s)))?(?:(\d{1,5})s)?/#),
                  m.1 != nil || t.hasSuffix("m") || t.hasSuffix("min") || t.hasSuffix("s") {
            let v = [m.1, m.2, m.3].map { $0.flatMap { TimeInterval($0) } ?? 0 }
            total = v[0] * 3600 + v[1] * 60 + v[2]
        } else {
            total = nil
        }
        guard let total, total >= 1, total <= maximum else { return nil }
        return total
    }

    private static func number(_ s: Substring) -> Int? {
        !s.isEmpty && s.count <= 5 && s.allSatisfy(\.isNumber) ? Int(s) : nil
    }
}
