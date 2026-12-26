import Foundation
import Testing
@testable import Beiral

@Suite struct SessionStatsTests {
    let dir = TempDir()

    private func claude(_ id: String, input: Int, read: Int = 0, side: Bool = false, model: String = "claude-opus-5-6") -> String {
        #"{"requestId":"r\#(id)","isSidechain":\#(side),"message":{"model":"\#(model)","id":"msg_\#(id)","usage":{"input_tokens":\#(input),"cache_creation_input_tokens":0,"cache_read_input_tokens":\#(read),"output_tokens":10}}}"#
    }

    @Test func tokensAreSummedAndContextUsesTheLastCall() {
        let f = dir.write("a.jsonl", [claude("1", input: 100), claude("1", input: 100), claude("2", input: 50, read: 1000),
                                      claude("3", input: 7, side: true, model: "claude-haiku-4-5"), "lixo", ""].joined(separator: "\n"))
        var r = TranscriptReader(kind: .claude, path: f.path)
        let s = r.read()
        #expect(s.tokens == 110 + 1060 + 17)
        // The subagent contributes to the total, but not to the model or context.
        #expect(s.model == "claude-opus-5-6")
        #expect(s.context == 1060)
        #expect(s.window == 1_000_000)
        #expect(s.cost > 0)
    }

    @Test func onlyNewContentIsReadAndPartialLineIsKept() throws {
        let f = dir.write("a.jsonl", claude("1", input: 100) + "\n" + claude("2", input: 5).prefix(30))
        var r = TranscriptReader(kind: .claude, path: f.path)
        #expect(r.read().tokens == 110)
        dir.write("a.jsonl", claude("1", input: 100) + "\n" + claude("2", input: 5) + "\n")
        #expect(r.read().tokens == 125)
        #expect(r.read().tokens == 125)
        // A file that shrank is read again from the beginning.
        dir.write("a.jsonl", claude("9", input: 1) + "\n")
        #expect(r.read().tokens == 11)
    }

    @Test func codexUsesRecordedTotalsAndWindow() {
        let f = dir.write("c.jsonl", [
            #"{"type":"turn_context","payload":{"model":"gpt-6.3-astra"}}"#,
            #"{"type":"event_msg","payload":{"type":"token_count","info":null}}"#,
            #"{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":900,"cached_input_tokens":500,"output_tokens":100},"last_token_usage":{"input_tokens":300,"output_tokens":40},"model_context_window":258400}}}"#,
            "",
        ].joined(separator: "\n"))
        var r = TranscriptReader(kind: .codex, path: f.path)
        let s = r.read()
        #expect(s.model == "gpt-6.3-astra")
        #expect(s.tokens == 1000)
        #expect(s.context == 340)
        #expect(s.window == 258_400)
    }

    @Test func windowAndModelNameAreParsed() {
        #expect(SessionStats.claudeWindow("claude-opus-5-6", context: 0) == 1_000_000)
        #expect(SessionStats.claudeWindow("claude-opus-4-8", context: 0) == 1_000_000)
        #expect(SessionStats.claudeWindow("claude-sonnet-4-6", context: 10) == 200_000)
        #expect(SessionStats.claudeWindow("claude-sonnet-4-20250514", context: 10) == 200_000)
        #expect(SessionStats.claudeWindow("claude-haiku-4-5-20251001", context: 10) == 200_000)
        #expect(SessionStats.claudeWindow("claude-opus-4-6", context: 250_000) == 1_000_000)
        #expect(SessionStats.shortModel("claude-opus-5-6") == "Opus 5.6")
        #expect(SessionStats.shortModel("claude-haiku-4-5-20251001") == "Haiku 4.5")
        #expect(SessionStats.shortModel("gpt-6.3-astra") == "gpt-6.3-astra")
    }
}

@Suite struct UsageLimitTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func limit(_ used: Double, left: TimeInterval, minutes: Int = 300) -> UsageLimit {
        UsageLimit(usedPercent: used, windowMinutes: minutes, resetsAt: now.addingTimeInterval(left))
    }

    @Test func rateIsCalculated() {
        // Halfway through the 5 h window: 40% becomes 80% by the end.
        #expect(limit(40, left: 9000).pace(now: now) == .lasts(atReset: 80))
        // 80% halfway through: the remaining 20% runs out in 2250 s.
        #expect(limit(80, left: 9000).pace(now: now) == .runsOut(seconds: 2250))
        #expect(limit(100, left: 9000).pace(now: now) == .exhausted)
        // Too early in the window.
        #expect(limit(3, left: 17_900).pace(now: now) == nil)
        #expect(limit(40, left: -1).pace(now: now) == nil)
    }

    @Test func hookTextsAreGenerated() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        // 1_800_000_000 = 15/01/2027 08:00 UTC.
        // English: a 12-hour clock and the month by name, which cannot be read the other way round.
        #expect(limit(1, left: 7800).resetText(now: now, calendar: cal) == "at 10:10\u{202F}AM (in 2 h 10 min)")
        #expect(limit(1, left: 86_400).resetText(now: now, calendar: cal) == "tomorrow at 8:00\u{202F}AM")
        #expect(limit(1, left: 3 * 86_400).resetText(now: now, calendar: cal) == "Jan 18 at 8:00\u{202F}AM")
        // Portuguese: as 0.66 wrote them (the words come from the tables, which a test does not load).
        #expect(limit(1, left: 7800).resetText(now: now, calendar: cal, language: .portuguese) == "at 10:10 (in 2 h 10 min)")
        #expect(limit(1, left: 86_400).resetText(now: now, calendar: cal, language: .portuguese) == "tomorrow at 08:00")
        #expect(limit(1, left: 3 * 86_400).resetText(now: now, calendar: cal, language: .portuguese) == "18/01 at 08:00")
        #expect(UsageLimit.duration(3600) == "1 h")
        #expect(UsageLimit.duration(3 * 86_400) == "3 days")
        #expect(limit(1, left: 1).name == "Session")
        #expect(limit(1, left: 1, minutes: 10080).name == "Week")
    }

    @Test func claudeLimitsAreParsed() {
        let json = #"{"session_id":"x","rate_limits":{"five_hour":{"used_percentage":41.5,"resets_at":1800003600},"seven_day":{"used_percentage":9,"resets_at":1799999000}}}"#
        let l = ClaudeLimits.parse(Data(json.utf8), now: now)
        // A window that has already reset disappears.
        #expect(l.map(\.usedPercent) == [41.5])
        #expect(l.first?.windowMinutes == 300)
        #expect(ClaudeLimits.parse(Data("{}".utf8), now: now).isEmpty)
    }
}

@Suite struct UsageHistoryTests {
    @Test func highestValueIsKeptAndPeriodIsSummed() {
        let cal = Calendar.current, now = Date(), today = cal.startOfDay(for: now)
        let old = cal.date(byAdding: .day, value: -40, to: today)!
        var h = UsageHistory()
        h.merge([DailyUsage(kind: .claude, day: today, tokens: 100, cost: 1), DailyUsage(kind: .claude, day: old, tokens: 50, cost: 0.5)], now: now)
        // Log deleted: the scan shrinks, history does not.
        h.merge([DailyUsage(kind: .claude, day: today, tokens: 80, cost: 0.8)], now: now)
        #expect(h.total(.claude, lastDays: 1, now: now).tokens == 100)
        #expect(h.total(.claude, lastDays: 30, now: now).tokens == 100)
        #expect(h.total(.claude, lastDays: 365, now: now).tokens == 150)
        #expect(h.total(.codex, lastDays: 365, now: now).tokens == 0)
    }
}

@MainActor @Suite struct SessionArchiveTests {
    let dir = TempDir()

    private func finished(_ id: String) -> FinishedSession {
        FinishedSession(id: id, kind: "claude", project: "app", stats: nil, started: Date(), ended: Date())
    }

    @Test func storageArchivesAndLimitsItems() {
        let a = SessionArchive(directory: dir.url)
        for i in 0..<(SessionArchive.limit + 3) { a.add(finished("claude:\(i)")) }
        a.add(finished("claude:5"))
        #expect(a.items.count == SessionArchive.limit)
        #expect(a.items.first?.id == "claude:5")
        a.update("claude:5", stats: SessionStats(model: "m", tokens: 3))
        a.remove("claude:10")
        let again = SessionArchive(directory: dir.url)
        #expect(again.items == a.items)
        #expect(again.items.first?.stats?.tokens == 3)
        #expect(!again.items.contains { $0.id == "claude:10" })
        again.clear()
        #expect(SessionArchive(directory: dir.url).items.isEmpty)
    }

    @Test func emptySessionDoesNotEnterCompletedSessions() {
        var s = AgentSession(kind: .claude, sessionId: "1", cwd: "/tmp/app")
        #expect(s.finished == nil)
        s.prompt = "segredo"
        let f = s.finished
        #expect(f?.project == "app")
        // The request is not written to disk.
        #expect(!String(decoding: (try? JSONEncoder().encode(f)) ?? Data(), as: UTF8.self).contains("segredo"))
    }
}

@Suite struct StatuslineInstallerTests {
    let dir = TempDir()
    private var config: String { dir.path("settings.json") }
    private var script: String { dir.path("App Support/statusline.sh") }

    private func line() -> [String: Any]? {
        let data = FileManager.default.contents(atPath: config) ?? Data()
        return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["statusLine"] as? [String: Any]
    }

    private func run(_ input: String) throws -> String {
        let p = Process(), inPipe = Pipe(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", line()?["command"] as? String ?? ""]
        p.standardInput = inPipe; p.standardOutput = out
        try p.run()
        inPipe.fileHandleForWriting.write(Data(input.utf8))
        try inPipe.fileHandleForWriting.close()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    @Test func existingStatuslineIsChainedAndRestored() throws {
        dir.write("settings.json", #"{"model":"x","statusLine":{"type":"command","command":"printf 'minha:'; cat | wc -c | tr -d ' '","padding":2}}"#)
        try HookInstaller.installStatusline(config: config, script: script)
        #expect(HookInstaller.statuslineInstalled(config: config, script: script))
        // Reinstalling does not chain the command to itself.
        try HookInstaller.installStatusline(config: config, script: script)
        #expect(line()?["padding"] as? Int == 2)
        let input = #"{"rate_limits":{"five_hour":{"used_percentage":12,"resets_at":4000000000}}}"#
        #expect(try run(input) == "minha:\(input.utf8.count)\n")
        let saved = ClaudeLimits.read(path: dir.path("App Support/claude-limits.json"))
        #expect(saved.limits.map(\.usedPercent) == [12])
        // Without limits, previously stored data remains.
        _ = try run(#"{"model":{}}"#)
        #expect(ClaudeLimits.read(path: dir.path("App Support/claude-limits.json")).limits.count == 1)
        try HookInstaller.uninstallStatusline(config: config, script: script)
        #expect(line()?["command"] as? String == "printf 'minha:'; cat | wc -c | tr -d ' '")
        #expect(line()?["padding"] as? Int == 2)
    }

    @Test func removalWithoutAPreviousStatuslineRemovesEverything() throws {
        try HookInstaller.installStatusline(config: config, script: script)
        #expect(try run("{}") == "")
        _ = try run(#"{"rate_limits":{}}"#)
        #expect(FileManager.default.fileExists(atPath: dir.path("App Support/claude-limits.json")))
        try HookInstaller.uninstallStatusline(config: config, script: script)
        #expect(line() == nil)
        #expect(!FileManager.default.fileExists(atPath: dir.path("App Support/claude-limits.json")))
    }

    @Test func subsequentlyReplacedStatuslineIsUntouched() throws {
        try HookInstaller.installStatusline(config: config, script: script)
        dir.write("settings.json", #"{"statusLine":{"type":"command","command":"outra"}}"#)
        try HookInstaller.uninstallStatusline(config: config, script: script)
        #expect(line()?["command"] as? String == "outra")
    }
}

@Suite struct TranscriptEventTests {
    @Test func eventIncludesTheLogPath() {
        let e = HookEvent(HookRequest(agent: "claude", body: Data(#"{"hook_event_name":"Stop","session_id":"1","transcript_path":"/x/a.jsonl"}"#.utf8)))
        #expect(e?.transcript == "/x/a.jsonl")
        #expect(TranscriptReader.supports(.claude, path: "/x/a.jsonl"))
        #expect(!TranscriptReader.supports(.cursor, path: "/x/a.jsonl"))
        #expect(!TranscriptReader.supports(.claude, path: "/etc/passwd"))
    }
}
