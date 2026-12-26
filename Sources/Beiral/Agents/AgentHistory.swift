import Foundation

/// Daily tokens and cost accumulated from scans: answers "this year" after the logs are gone.
struct UsageHistory: Codable, Equatable {
    static let name = "agentes-uso-diario"
    struct Total: Codable, Equatable { var tokens = 0; var cost = 0.0 }
    /// "2026-12-23" → agent → total.
    var days: [String: [String: Total]] = [:]

    static func key(_ day: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Keep the larger value: deleting a log shrinks the scan, but previously observed usage still counts.
    mutating func merge(_ scan: [DailyUsage], calendar: Calendar = .current, now: Date = Date()) {
        for d in scan {
            let key = Self.key(d.day, calendar: calendar)
            var t = days[key]?[d.kind.rawValue] ?? Total()
            t.tokens = max(t.tokens, d.tokens); t.cost = max(t.cost, d.cost)
            days[key, default: [:]][d.kind.rawValue] = t
        }
        let oldest = Self.key(calendar.date(byAdding: .day, value: -400, to: now)!, calendar: calendar)
        days = days.filter { $0.key >= oldest }
    }

    /// The sum of the last `n` days, including today.
    func total(_ kind: AgentKind, lastDays n: Int, calendar: Calendar = .current, now: Date = Date()) -> Total {
        let from = Self.key(calendar.date(byAdding: .day, value: -(n - 1), to: now)!, calendar: calendar)
        return days.reduce(into: Total()) { sum, day in
            guard day.key >= from, let t = day.value[kind.rawValue] else { return }
            sum.tokens += t.tokens; sum.cost += t.cost
        }
    }
}

/// A finished session stays in "Completed" until archived. Only numbers and the folder name go to disk; no prompts
/// or replies.
struct FinishedSession: Codable, Identifiable, Equatable {
    /// Same ID as the live session ("claude:<id>"): if it resumes, it leaves this list.
    let id: String
    let kind: String
    let project: String
    var stats: SessionStats?
    let started: Date
    let ended: Date

    var agent: AgentKind { AgentKind(rawValue: kind) ?? .claude }
    var duration: TimeInterval { max(ended.timeIntervalSince(started), 0) }
}

@MainActor
final class SessionArchive: ObservableObject {
    static let shared = SessionArchive()
    static let name = "agentes-concluidas"
    static let limit = 50

    @Published private(set) var items: [FinishedSession]
    private let directory: URL

    init(directory: URL = JSONStore.directory) {
        self.directory = directory
        items = JSONStore.load(Self.name, as: [FinishedSession].self, in: directory) ?? []
    }

    func add(_ session: FinishedSession) {
        items.removeAll { $0.id == session.id }
        items.insert(session, at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
        save()
    }

    /// Reading the log may finish after the session ends.
    func update(_ id: String, stats: SessionStats) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].stats != stats else { return }
        items[i].stats = stats
        save()
    }

    func remove(_ id: String) {
        guard items.contains(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id }
        save()
    }

    func clear() { items = []; save() }

    private func save() { JSONStore.save(items, as: Self.name, in: directory) }
}
