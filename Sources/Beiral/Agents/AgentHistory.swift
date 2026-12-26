import Foundation

/// Tokens e custo por dia, acumulados das varreduras: é o que responde "no ano" depois que os registros somem.
struct UsageHistory: Codable, Equatable {
    static let name = "agentes-uso-diario"
    struct Total: Codable, Equatable { var tokens = 0; var cost = 0.0 }
    /// "2026-12-23" → agente → total.
    var days: [String: [String: Total]] = [:]

    static func key(_ day: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Fica o maior: um registro apagado faz a varredura encolher, e o que já foi visto continua valendo.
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

    /// A soma dos últimos `n` dias, contando hoje.
    func total(_ kind: AgentKind, lastDays n: Int, calendar: Calendar = .current, now: Date = Date()) -> Total {
        let from = Self.key(calendar.date(byAdding: .day, value: -(n - 1), to: now)!, calendar: calendar)
        return days.reduce(into: Total()) { sum, day in
            guard day.key >= from, let t = day.value[kind.rawValue] else { return }
            sum.tokens += t.tokens; sum.cost += t.cost
        }
    }
}

/// Uma sessão que acabou e fica em "Concluídas" até você arquivar. Só números e o nome da pasta: nada do que
/// foi pedido ou respondido vai para o disco.
struct FinishedSession: Codable, Identifiable, Equatable {
    /// O mesmo da sessão viva ("claude:<id>"): voltando, ela sai daqui.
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

    /// A leitura do registro pode terminar depois de a sessão acabar.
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
