import Foundation
import Testing
@testable import Beiral

@Suite struct Phase48Tests {
    private func read(_ kind: AgentKind, _ lines: [String]) throws -> SessionStats {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("beiral-\(UUID().uuidString).jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        var reader = TranscriptReader(kind: kind, path: url.path)
        return reader.read()
    }

    private func user(_ second: String, side: Bool = false) -> String {
        #"{"isSidechain":\#(side),"type":"user","message":{"role":"user"},"timestamp":"2026-12-23T10:00:\#(second)Z"}"#
    }
    private func assistant(_ id: String, _ second: String, output: Int) -> String {
        #"{"isSidechain":false,"type":"assistant","message":{"id":"\#(id)","model":"claude-opus-5-6","usage":{"input_tokens":10,"output_tokens":\#(output)}},"timestamp":"2026-12-23T10:00:\#(second)Z"}"#
    }

    @Test func claudeSpeedSpansRequestThroughLastResponseLine() throws {
        // A tool result within the same response does not change its start.
        let stats = try read(.claude, [user("00.000"), assistant("m1", "01.000", output: 400),
                                       user("02.000"), assistant("m1", "04.000", output: 400)])
        let speed = try #require(stats.speed)
        #expect(abs(speed - 100) < 0.01)
    }

    @Test func shortOrUnrequestedResponseOmitsSpeed() throws {
        let without1 = try read(.claude, [user("00.000"), assistant("m1", "01.000", output: 10)])
        #expect(without1.speed == nil)
        let without2 = try read(.claude, [assistant("m1", "01.000", output: 400)])
        #expect(without2.speed == nil)
        // A subagent line is not the start of the response.
        let without3 = try read(.claude, [user("00.000", side: true), assistant("m1", "01.000", output: 400)])
        #expect(without3.speed == nil)
    }

    @Test func codexSpeedExcludesToolTime() throws {
        func item(_ second: String, _ type: String, _ role: String = "") -> String {
            #"{"timestamp":"2026-12-23T10:00:\#(second)Z","type":"response_item","payload":{"type":"\#(type)","role":"\#(role)"}}"#
        }
        let count = #"{"timestamp":"2026-12-23T10:00:30.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":900,"output_tokens":200},"last_token_usage":{"input_tokens":900,"output_tokens":200}}}}"#
        // 2 s generating (01 → 03); the tool runs until 30 s and does not count.
        let stats = try read(.codex, [item("01.000", "message", "user"), item("02.000", "reasoning"),
                                      item("03.000", "custom_tool_call"), item("30.000", "custom_tool_call_output"), count])
        let speed = try #require(stats.speed)
        #expect(abs(speed - 100) < 0.01)
        #expect(stats.tokens == 1100)
    }

    @Test func completedSessionSavedBeforeSpeedRemainsReadable() throws {
        let old = #"{"tokens":3,"cost":0,"context":0,"window":0}"#
        let stats = try JSONDecoder().decode(SessionStats.self, from: Data(old.utf8))
        #expect(stats.speed == nil)
    }

    @Test func primaryAgentComesFirst() {
        #expect(AgentKind.ordered(AgentKind.withUsage, primary: "codex") == [.codex, .claude])
        #expect(AgentKind.ordered(AgentKind.withUsage, primary: "claude") == [.claude, .codex])
        #expect(AgentKind.ordered(AgentKind.withUsage, primary: "nada") == AgentKind.withUsage)
    }

    @Test func remainingUsageUsesTheTightestLimit() throws {
        let later = Date().addingTimeInterval(3600)
        let limits = [UsageLimit(usedPercent: 20, windowMinutes: 300, resetsAt: later),
                      UsageLimit(usedPercent: 85, windowMinutes: 10080, resetsAt: later)]
        let left = try #require(UsageLimit.remaining(limits))
        #expect(abs(left - 0.15) < 0.001)
        #expect(UsageLimit.remaining([UsageLimit(usedPercent: 130, windowMinutes: 300, resetsAt: later)]) == 0)
        #expect(UsageLimit.remaining([]) == nil)
    }
}
