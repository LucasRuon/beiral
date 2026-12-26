import Foundation

struct DailyUsage: Identifiable {
    var id: String { "\(kind.rawValue)-\(day.timeIntervalSince1970)" }
    let kind: AgentKind
    let day: Date
    var tokens: Int
    var cost: Double
}

/// Daily usage read from local session logs (Claude Code in `~/.claude/projects`, Codex in `~/.codex/sessions`).
/// Cost is an estimate at list prices; Claude limits come from the status bar (`ClaudeLimits`).
@MainActor
final class AgentUsage: ObservableObject {
    static let shared = AgentUsage()

    @Published private(set) var days: [DailyUsage] = []
    @Published private(set) var codexLimits: [UsageLimit] = []
    @Published private(set) var claudeLimits: [UsageLimit] = []
    /// When Claude Code last sent the limits.
    @Published private(set) var claudeUpdated: Date?
    /// All days seen so far (Claude Code deletes old logs; the yearly total comes from here).
    @Published private(set) var history = JSONStore.load(UsageHistory.name, as: UsageHistory.self) ?? UsageHistory()
    @Published private(set) var isLoading = false
    @Published private(set) var updated: Date?

    /// How much the scan reads; the view chooses how much to display.
    nonisolated static let rangeDays = 30
    private var cache = FileCache()

    /// A small file: safe to reread whenever the view appears.
    func refreshClaudeLimits() {
        let read = ClaudeLimits.read()
        if read.limits != claudeLimits { claudeLimits = read.limits }
        if read.updated != claudeUpdated { claudeUpdated = read.updated }
    }

    /// For the widget: scan logs only if the last read is older than `age`.
    func refreshIfOld(_ age: TimeInterval = 300) {
        refreshClaudeLimits()
        if updated.map({ Date().timeIntervalSince($0) > age }) ?? true { refresh() }
    }

    func limits(_ kind: AgentKind, now: Date = Date()) -> [UsageLimit] {
        (kind == .claude ? claudeLimits : kind == .codex ? codexLimits : []).filter { $0.resetsAt > now }
    }

    func refresh() {
        refreshClaudeLimits()
        guard !isLoading else { return }
        isLoading = true
        var local = cache
        Task.detached(priority: .utility) {
            let result = UsageScanner.scan(cache: &local)
            await MainActor.run {
                let u = AgentUsage.shared
                u.cache = local
                u.days = result.days
                u.codexLimits = result.limits
                u.updated = Date()
                var history = JSONStore.load(UsageHistory.name, as: UsageHistory.self) ?? UsageHistory()
                history.merge(result.days)
                JSONStore.save(history, as: UsageHistory.name)
                u.history = history
                u.isLoading = false
            }
        }
    }

    func total(_ kind: AgentKind? = nil, lastDays n: Int) -> (tokens: Int, cost: Double) {
        Self.sum(Self.window(days, lastDays: n).filter { kind == nil || $0.kind == kind })
    }

    /// Logs from the last `n` days, including today.
    static func window(_ days: [DailyUsage], lastDays n: Int, now: Date = Date()) -> [DailyUsage] {
        let from = Calendar.current.date(byAdding: .day, value: -(n - 1), to: Calendar.current.startOfDay(for: now))!
        return days.filter { $0.day >= from }
    }

    static func sum(_ days: [DailyUsage]) -> (tokens: Int, cost: Double) {
        days.reduce((0, 0.0)) { ($0.0 + $1.tokens, $0.1 + $1.cost) }
    }
}

/// Per-file results (path → modified/size → daily totals), to avoid rereading unchanged files.
struct FileCache: Sendable {
    struct Entry: Sendable { var mtime: Date; var size: Int; var perDay: [Date: (tokens: Int, cost: Double)] }
    var entries: [String: Entry] = [:]
}

enum UsageScanner {
    struct Result { var days: [DailyUsage]; var limits: [UsageLimit] }

    /// List prices in US$ per million tokens (checked in December 2026).
    struct Price: Equatable {
        let input, output, cacheRead, cacheWrite: Double
        /// 1 h cache writes cost twice the input price (5 min writes use `cacheWrite`).
        var cacheWrite1h: Double { input * 2 }
        init(_ input: Double, _ output: Double, _ cacheRead: Double, _ cacheWrite: Double) {
            self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite
        }
    }

    static func price(model: String) -> Price {
        let m = model.lowercased()
        func has(_ parts: String...) -> Bool { parts.contains { m.contains($0) } }
        if has("fable-5-2", "mythos-5-2") { return Price(8, 40, 0.2, 10) }
        if has("fable", "mythos") { return Price(10, 50, 1, 12.5) }
        if has("opus-5-5", "opus-5-6") { return Price(4, 20, 0.2, 5) }
        if has("opus-4-1", "opus-4-0", "opus-4-2025", "3-opus") { return Price(15, 75, 1.5, 18.75) }
        if has("opus") { return Price(5, 25, 0.5, 6.25) }
        if has("sonnet-5-5", "sonnet-5-6") { return Price(2, 10, 0.1, 2.5) }
        if has("sonnet-5") { return Price(2, 10, 0.2, 2.5) }
        if has("haiku-5") { return Price(0.1, 0.5, 0.01, 0.125) }
        if has("haiku") { return Price(1, 5, 0.1, 1.25) }
        if has("sonnet", "claude") { return Price(3, 15, 0.3, 3.75) }
        return Price(1.25, 10, 0.125, 1.25)  // Codex / GPT
    }

    struct Roots: Sendable {
        var claude = NSString(string: "~/.claude/projects").expandingTildeInPath
        var codex = NSString(string: "~/.codex/sessions").expandingTildeInPath
    }

    static func scan(cache: inout FileCache, roots: Roots = Roots(), now: Date = Date()) -> Result {
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -(AgentUsage.rangeDays - 1), to: cal.startOfDay(for: now))!
        var files: [(kind: AgentKind, url: URL, mtime: Date, size: Int)] = []
        for (kind, root) in [(AgentKind.claude, roots.claude), (.codex, roots.codex)] {
            let url = URL(fileURLWithPath: root)
            guard let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles]) else { continue }
            for case let f as URL in en where f.pathExtension == "jsonl" {
                guard let v = try? f.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
                      v.isRegularFile == true, let mtime = v.contentModificationDate, mtime >= start else { continue }
                files.append((kind, f, mtime, v.fileSize ?? 0))
            }
        }
        // Reread only changed files; use the cache for the rest. Read in parallel, one file at a time per core.
        let todo = files.filter { f in
            guard let e = cache.entries[f.url.path] else { return true }
            return e.mtime != f.mtime || e.size != f.size
        }
        var parsed = [[Date: (tokens: Int, cost: Double)]](repeating: [:], count: todo.count)
        parsed.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            nonisolated(unsafe) let out = base
            DispatchQueue.concurrentPerform(iterations: todo.count) { i in
                out[i] = todo[i].kind == .claude ? parseClaude(todo[i].url) : parseCodex(todo[i].url)
            }
        }
        for (i, f) in todo.enumerated() { cache.entries[f.url.path] = .init(mtime: f.mtime, size: f.size, perDay: parsed[i]) }
        let live = Set(files.map { $0.url.path })
        cache.entries = cache.entries.filter { live.contains($0.key) }

        var totals: [String: DailyUsage] = [:]
        for f in files {
            guard let e = cache.entries[f.url.path] else { continue }
            for (day, v) in e.perDay where day >= start {
                let key = "\(f.kind.rawValue)-\(day.timeIntervalSince1970)"
                var d = totals[key] ?? DailyUsage(kind: f.kind, day: day, tokens: 0, cost: 0)
                d.tokens += v.tokens; d.cost += v.cost
                totals[key] = d
            }
        }
        return Result(days: totals.values.sorted { $0.day < $1.day }, limits: latestUsageLimits(files.filter { $0.kind == .codex }.sorted { $0.mtime > $1.mtime }.map(\.url), now: now))
    }

    // MARK: Byte-level reading (logs span hundreds of MB; parsing full JSON per line would be too slow)

    private typealias Line = UnsafeRawBufferPointer

    /// Call `body` for each line containing `needle`.
    private static func eachLine(_ url: URL, containing needle: String, _ body: (Line) -> Void) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return }
        let pat = Array(needle.utf8)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var pos = 0
            let n = raw.count
            while pos < n {
                let rest = n - pos
                let nl = memchr(base + pos, 10, rest)
                let len = nl.map { base.distance(to: UnsafeRawPointer($0)) - pos } ?? rest
                let line = UnsafeRawBufferPointer(start: base + pos, count: len)
                if memmem(base + pos, len, pat, pat.count) != nil { body(line) }
                pos += len + 1
            }
        }
    }

    /// Position immediately after `key` (for example `"input_tokens":`), starting at `from`.
    private static func find(_ key: String, in line: Line, from: Int = 0) -> Int? {
        let k = Array(key.utf8)
        guard from < line.count, let base = line.baseAddress,
              let p = memmem(base + from, line.count - from, k, k.count) else { return nil }
        return base.distance(to: UnsafeRawPointer(p)) + k.count
    }

    private static func int(_ key: String, in line: Line, from: Int = 0) -> Int {
        guard var i = find("\"\(key)\":", in: line, from: from) else { return 0 }
        var v = 0
        while i < line.count, line[i] >= 48, line[i] <= 57 { v = v * 10 + Int(line[i] - 48); i += 1 }
        return v
    }

    private static func string(_ key: String, in line: Line, from: Int = 0) -> String? {
        guard let i = find("\"\(key)\":\"", in: line, from: from) else { return nil }
        var j = i
        while j < line.count, line[j] != 34 { j += 1 }
        return String(decoding: UnsafeRawBufferPointer(rebasing: line[i..<j]), as: UTF8.self)
    }

    /// Start of day from "2026-12-22T14:07:43.247Z" (compute the local day from the full date, caching by prefix).
    private static func day(_ line: Line) -> Date? {
        guard let ts = string("timestamp", in: line), ts.count >= 10 else { return nil }
        let key = String(ts.prefix(13))  // day + hour: precise enough to select the correct local day
        dayLock.lock(); defer { dayLock.unlock() }
        if let d = dayCache[key] { return d }
        let f = ISO8601DateFormatter()
        guard let d = f.date(from: key + ":00:00Z") else { return nil }
        let day = Calendar.current.startOfDay(for: d)
        dayCache[key] = day
        return day
    }
    nonisolated(unsafe) private static var dayCache: [String: Date] = [:]
    private static let dayLock = NSLock()

    private static func parseClaude(_ url: URL) -> [Date: (tokens: Int, cost: Double)] {
        var out: [Date: (tokens: Int, cost: Double)] = [:]
        var ids = Set<String>()
        eachLine(url, containing: "\"usage\":{") { line in
            guard let u = find("\"usage\":{", in: line), let d = day(line) else { return }
            // Streaming responses repeat the same message: count each id once.
            if let id = string("id", in: line), id.hasPrefix("msg_") {
                if !ids.insert(id + (string("requestId", in: line) ?? "")).inserted { return }
            }
            let inp = int("input_tokens", in: line, from: u), o = int("output_tokens", in: line, from: u)
            let cr = int("cache_read_input_tokens", in: line, from: u), cw = int("cache_creation_input_tokens", in: line, from: u)
            let p = price(model: string("model", in: line) ?? "claude")
            // Of the tokens written to the cache, the 1 h portion costs more.
            let cw1h = min(int("ephemeral_1h_input_tokens", in: line, from: u), cw)
            let cost = (Double(inp) * p.input + Double(o) * p.output + Double(cr) * p.cacheRead
                + Double(cw - cw1h) * p.cacheWrite + Double(cw1h) * p.cacheWrite1h) / 1_000_000
            let prev = out[d] ?? (0, 0)
            out[d] = (prev.tokens + inp + o + cr + cw, prev.cost + cost)
        }
        return out
    }

    private static func parseCodex(_ url: URL) -> [Date: (tokens: Int, cost: Double)] {
        var out: [Date: (tokens: Int, cost: Double)] = [:]
        var last: (i: Int, c: Int, o: Int) = (0, 0, 0)
        let p = price(model: "gpt")
        eachLine(url, containing: "\"token_count\"") { line in
            guard let t = find("\"total_token_usage\":{", in: line), let d = day(line) else { return }
            let cur = (i: int("input_tokens", in: line, from: t), c: int("cached_input_tokens", in: line, from: t), o: int("output_tokens", in: line, from: t))
            // Totals are cumulative: event usage is the difference from the previous event.
            let di = max(cur.i - last.i, 0), dc = max(cur.c - last.c, 0), dout = max(cur.o - last.o, 0)
            last = cur
            let cost = (Double(max(di - dc, 0)) * p.input + Double(dc) * p.cacheRead + Double(dout) * p.output) / 1_000_000
            let prev = out[d] ?? (0, 0)
            out[d] = (prev.tokens + di + dout, prev.cost + cost)
        }
        return out
    }

    /// Latest limits logged by Codex (valid only if the window has not reset). `files` comes from the scan, newest
    /// first. Only the last line with limits matters, so read each file backward; a newly opened session has no limits
    /// yet and yields to the previous one.
    static func latestUsageLimits(_ files: [URL], now: Date) -> [UsageLimit] {
        for f in files.prefix(8) {
            guard let line = lastLine(f, where: { !codexLimits(in: $0).isEmpty }) else { continue }
            return codexLimits(in: line).filter { $0.resetsAt > now }
        }
        return []
    }

    static func codexLimits(in line: Data) -> [UsageLimit] {
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let pl = o["payload"] as? [String: Any], let rl = pl["rate_limits"] as? [String: Any] else { return [] }
        return ["primary", "secondary"].compactMap { k in
            guard let w = rl[k] as? [String: Any], let used = w["used_percent"] as? Double,
                  let mins = w["window_minutes"] as? Int, let reset = w["resets_at"] as? Double else { return nil }
            return UsageLimit(usedPercent: used, windowMinutes: mins, resetsAt: Date(timeIntervalSince1970: reset))
        }
    }

    /// Last line containing `"rate_limits"` accepted by `accept`, searching backward.
    private static func lastLine(_ url: URL, where accept: (Data) -> Bool) -> Data? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let needle = Data("\"rate_limits\"".utf8)
        var end = data.endIndex
        while let hit = data.range(of: needle, options: .backwards, in: data.startIndex..<end) {
            let from = data[data.startIndex..<hit.lowerBound].lastIndex(of: 10).map { $0 + 1 } ?? data.startIndex
            let to = data[hit.upperBound...].firstIndex(of: 10) ?? data.endIndex
            let line = Data(data[from..<to])
            if accept(line) { return line }
            end = from
        }
        return nil
    }
}
