import Foundation
import Testing
@testable import Beiral

@Suite struct AgentUsageTests {
    let dir = TempDir()
    let now = Date()
    private var roots: UsageScanner.Roots { .init(claude: dir.path("claude"), codex: dir.path("codex")) }
    private var stamp: String { now.ISO8601Format(.init(includingFractionalSeconds: true)) }

    private func claude(_ id: String, model: String = "claude-sonnet-5-6", input: Int) -> String {
        #"{"timestamp":"\#(stamp)","requestId":"r\#(id)","message":{"model":"\#(model)","id":"msg_\#(id)","usage":{"input_tokens":\#(input),"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":10}}}"#
    }
    private func limits(_ used: Double, reset: Date) -> String {
        #"{"timestamp":"\#(stamp)","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":\#(used),"window_minutes":300,"resets_at":\#(Int(reset.timeIntervalSince1970))},"secondary":null}}}"#
    }
    private func total(_ input: Int, cached: Int, output: Int) -> String {
        #"{"timestamp":"\#(stamp)","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"output_tokens":\#(output)}}}}"#
    }
    private func touch(_ url: URL, _ date: Date) { try! FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }

    @Test func claudeCountsEachMessageOnce() throws {
        dir.write("claude/p/a.jsonl", [claude("1", input: 1_000_000), claude("1", input: 1_000_000), claude("2", input: 0), "lixo"].joined(separator: "\n"))
        var cache = FileCache()
        let r = UsageScanner.scan(cache: &cache, roots: roots, now: now)
        #expect(r.days.count == 1)
        #expect(r.days.first?.tokens == 1_000_020)
        #expect(abs((r.days.first?.cost ?? 0) - 2.0002) < 0.0001)
    }

    @Test func codexSumsDifferencesBetweenTotals() {
        dir.write("codex/2026/a.jsonl", [total(100, cached: 40, output: 10), total(300, cached: 140, output: 30)].joined(separator: "\n"))
        var cache = FileCache()
        #expect(UsageScanner.scan(cache: &cache, roots: roots, now: now).days.first?.tokens == 330)
    }

    @Test func onlyChangedContentIsReread() {
        let f = dir.write("claude/a.jsonl", claude("1", input: 90))
        var cache = FileCache()
        #expect(UsageScanner.scan(cache: &cache, roots: roots, now: now).days.first?.tokens == 100)
        dir.write("claude/a.jsonl", [claude("1", input: 90), claude("2", input: 90)].joined(separator: "\n"))
        #expect(UsageScanner.scan(cache: &cache, roots: roots, now: now).days.first?.tokens == 200)
        try! FileManager.default.removeItem(at: f)
        #expect(UsageScanner.scan(cache: &cache, roots: roots, now: now).days.isEmpty)
        #expect(cache.entries.isEmpty)
    }

    @Test func limitsComeFromTheLastMatchingLineOfTheNewestFile() {
        let reset = now.addingTimeInterval(3600)
        touch(dir.write("codex/velho.jsonl", limits(5, reset: reset)), now.addingTimeInterval(-300))
        touch(dir.write("codex/meio.jsonl", [limits(20, reset: reset), limits(42, reset: reset), #"{"payload":{"rate_limits":null}}"#, "fim"].joined(separator: "\n")),
              now.addingTimeInterval(-200))
        touch(dir.write("codex/novo.jsonl", "{}"), now.addingTimeInterval(-100))
        var cache = FileCache()
        let l = UsageScanner.scan(cache: &cache, roots: roots, now: now).limits
        #expect(l.map(\.usedPercent) == [42])
        #expect(l.first?.windowTitle == "5 h")
    }

    @Test func renewedLimitDisappears() {
        dir.write("codex/a.jsonl", limits(90, reset: now.addingTimeInterval(-10)))
        var cache = FileCache()
        #expect(UsageScanner.scan(cache: &cache, roots: roots, now: now).limits.isEmpty)
    }

    /// Measures real logs (totals only; nothing is written): BEIRAL_BENCH=1 swift test --filter measurementIsCalculated
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BEIRAL_BENCH"] != nil)) func measurementIsCalculated() {
        var cache = FileCache()
        for pass in 1...2 {
            let t = Date()
            _ = UsageScanner.scan(cache: &cache)
            print("varredura \(pass): \(cache.entries.count) arquivos em \(Date().timeIntervalSince(t)) s")
        }
    }
}

@Suite struct AgentPriceTests {
    @Test func priceDependsOnTheModel() {
        #expect(UsageScanner.price(model: "claude-opus-5-6").input == 4)
        #expect(UsageScanner.price(model: "claude-opus-4-8").output == 25)
        #expect(UsageScanner.price(model: "claude-opus-4-1-20250805").input == 15)
        #expect(UsageScanner.price(model: "claude-fable-5-2").output == 40)
        #expect(UsageScanner.price(model: "claude-fable-5-1").output == 50)
        #expect(UsageScanner.price(model: "claude-sonnet-5-6").cacheRead == 0.1)
        #expect(UsageScanner.price(model: "claude-haiku-5-5").input == 0.1)
        #expect(UsageScanner.price(model: "gpt").input == 1.25)
    }

    @Test func oneHourCacheCostsTwiceTheInputRate() {
        let dir = TempDir(), now = Date()
        let line = #"{"timestamp":"\#(now.ISO8601Format())","requestId":"r","message":{"model":"claude-opus-5-6","id":"msg_1","usage":{"input_tokens":0,"cache_creation_input_tokens":1000000,"cache_read_input_tokens":0,"output_tokens":0,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":1000000}}}}"#
        dir.write("claude/a.jsonl", line)
        var cache = FileCache()
        let r = UsageScanner.scan(cache: &cache, roots: .init(claude: dir.path("claude"), codex: dir.path("codex")), now: now)
        #expect(abs((r.days.first?.cost ?? 0) - 8) < 0.0001)
    }

    @MainActor @Test func periodWindowIsParsed() {
        let now = Date(), cal = Calendar.current
        let days = (0..<30).map { DailyUsage(kind: .claude, day: cal.date(byAdding: .day, value: -$0, to: cal.startOfDay(for: now))!, tokens: 1, cost: 1) }
        #expect(AgentUsage.sum(AgentUsage.window(days, lastDays: 7, now: now)).tokens == 7)
        #expect(AgentUsage.sum(AgentUsage.window(days, lastDays: 30, now: now)).cost == 30)
    }
}
