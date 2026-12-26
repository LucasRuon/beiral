import Foundation

/// Um limite de uso de um provedor: quanto já foi e quando renova.
struct UsageLimit: Equatable, Sendable {
    let usedPercent: Double
    let windowMinutes: Int
    let resetsAt: Date

    /// Quanto resta (0 a 1) no limite mais apertado; nil sem nenhum conhecido.
    static func remaining(_ limits: [UsageLimit]) -> Double? {
        limits.map(\.usedPercent).max().map { min(max(100 - $0, 0), 100) / 100 }
    }

    var windowTitle: String {
        windowMinutes >= 1440 ? String(localized: "\(windowMinutes / 1440) days") : "\(max(windowMinutes / 60, 1)) h"
    }
    /// "Sessão" e "Semana", como os provedores chamam as duas janelas.
    var name: String {
        switch windowMinutes {
        case ...360: String(localized: "Session")
        case 10080: String(localized: "Week")
        default: windowTitle
        }
    }

    /// Para onde o uso vai se continuar no ritmo médio desta janela.
    enum Pace: Equatable {
        case exhausted
        /// Dura até renovar; `atReset` é a porcentagem esperada lá.
        case lasts(atReset: Int)
        /// Acaba em `seconds`, antes de renovar.
        case runsOut(seconds: TimeInterval)
    }

    /// nil = cedo demais na janela (ou dado sem sentido) para dizer alguma coisa.
    func pace(now: Date = Date()) -> Pace? {
        if usedPercent >= 100 { return .exhausted }
        let window = TimeInterval(windowMinutes) * 60
        let left = resetsAt.timeIntervalSince(now)
        let elapsed = window - left
        guard window > 0, left > 0, elapsed >= window * 0.05, usedPercent >= 0 else { return nil }
        let projected = usedPercent * window / elapsed
        if projected <= 100 { return .lasts(atReset: Int(projected.rounded())) }
        return .runsOut(seconds: (100 - usedPercent) / (usedPercent / elapsed))
    }

    func paceText(now: Date = Date()) -> String? {
        switch pace(now: now) {
        case .exhausted: String(localized: "Limit reached")
        case .lasts(let p): String(localized: "At the current pace, it lasts until reset (about \(p)% by then)")
        case .runsOut(let s): String(localized: "At the current pace, it runs out in \(Self.duration(s)), before resetting")
        case nil: nil
        }
    }

    /// "at 10:10 AM (in 2 h 10 min)", "tomorrow at 9:00 AM", "Jan 5 at 12:13 AM"; in Portuguese "05/01" and 24 hours.
    func resetText(now: Date = Date(), calendar: Calendar = .current, language: AppLanguage = .current) -> String {
        let time = DateFormatter()
        time.locale = language.locale; time.calendar = calendar; time.timeZone = calendar.timeZone
        time.setLocalizedDateFormatFromTemplate("jmm")
        let left = resetsAt.timeIntervalSince(now)
        if left <= 0 { return String(localized: "already reset") }
        if calendar.isDate(resetsAt, inSameDayAs: now) { return String(localized: "at \(time.string(from: resetsAt)) (in \(Self.duration(left)))") }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(resetsAt, inSameDayAs: tomorrow) {
            return String(localized: "tomorrow at \(time.string(from: resetsAt))")
        }
        let date = time.copy() as! DateFormatter
        date.setLocalizedDateFormatFromTemplate(language == .portuguese ? "ddMM" : "MMMd")
        return String(localized: "\(date.string(from: resetsAt)) at \(time.string(from: resetsAt))")
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(Int(seconds / 60), 1)
        if minutes >= 2880 { return String(localized: "\(minutes / 1440) days") }
        if minutes >= 60 { return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min" }
        return "\(minutes) min"
    }
}

/// Os limites do Claude, que só a barra de status do Claude Code recebe: o nosso script guarda a última leitura.
enum ClaudeLimits {
    static var path: String {
        let env = ProcessInfo.processInfo.environment
        if env["BEIRAL_DEBUG"] != nil, let p = env["BEIRAL_CLAUDE_LIMITS"] { return p }
        return AgentPaths.support + "/claude-limits.json"
    }

    static func parse(_ data: Data, now: Date = Date()) -> [UsageLimit] {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rl = o["rate_limits"] as? [String: Any] else { return [] }
        return [("five_hour", 300), ("seven_day", 10080)].compactMap { key, minutes in
            guard let w = rl[key] as? [String: Any], let used = w["used_percentage"] as? Double,
                  let reset = w["resets_at"] as? Double else { return nil }
            let limit = UsageLimit(usedPercent: used, windowMinutes: minutes, resetsAt: Date(timeIntervalSince1970: reset))
            return limit.resetsAt > now ? limit : nil
        }
    }

    /// A leitura guardada e quando ela chegou.
    static func read(path: String = path, now: Date = Date()) -> (limits: [UsageLimit], updated: Date?) {
        guard let data = FileManager.default.contents(atPath: path) else { return ([], nil) }
        let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        return (parse(data, now: now), date)
    }
}
