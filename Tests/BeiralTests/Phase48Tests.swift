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

    @Test func testVelocidadeDoClaudeVaiDoPedidoAteAUltimaLinhaDaResposta() throws {
        // Um resultado de ferramenta no meio da mesma resposta não muda o começo dela.
        let stats = try read(.claude, [user("00.000"), assistant("m1", "01.000", output: 400),
                                       user("02.000"), assistant("m1", "04.000", output: 400)])
        let speed = try #require(stats.speed)
        #expect(abs(speed - 100) < 0.01)
    }

    @Test func testRespostaCurtaOuSemPedidoNaoDizVelocidade() throws {
        let sem1 = try read(.claude, [user("00.000"), assistant("m1", "01.000", output: 10)])
        #expect(sem1.speed == nil)
        let sem2 = try read(.claude, [assistant("m1", "01.000", output: 400)])
        #expect(sem2.speed == nil)
        // A linha de um subagente não é o começo da resposta.
        let sem3 = try read(.claude, [user("00.000", side: true), assistant("m1", "01.000", output: 400)])
        #expect(sem3.speed == nil)
    }

    @Test func testVelocidadeDoCodexIgnoraOTempoDaFerramenta() throws {
        func item(_ second: String, _ type: String, _ role: String = "") -> String {
            #"{"timestamp":"2026-12-23T10:00:\#(second)Z","type":"response_item","payload":{"type":"\#(type)","role":"\#(role)"}}"#
        }
        let count = #"{"timestamp":"2026-12-23T10:00:30.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":900,"output_tokens":200},"last_token_usage":{"input_tokens":900,"output_tokens":200}}}}"#
        // 2 s gerando (01 → 03); a ferramenta roda até 30 s e não conta.
        let stats = try read(.codex, [item("01.000", "message", "user"), item("02.000", "reasoning"),
                                      item("03.000", "custom_tool_call"), item("30.000", "custom_tool_call_output"), count])
        let speed = try #require(stats.speed)
        #expect(abs(speed - 100) < 0.01)
        #expect(stats.tokens == 1100)
    }

    @Test func testConcluidaGravadaAntesDaVelocidadeContinuaLegivel() throws {
        let old = #"{"tokens":3,"cost":0,"context":0,"window":0}"#
        let stats = try JSONDecoder().decode(SessionStats.self, from: Data(old.utf8))
        #expect(stats.speed == nil)
    }

    @Test func testAgentePrincipalVemPrimeiro() {
        #expect(AgentKind.ordered(AgentKind.withUsage, primary: "codex") == [.codex, .claude])
        #expect(AgentKind.ordered(AgentKind.withUsage, primary: "claude") == [.claude, .codex])
        #expect(AgentKind.ordered(AgentKind.withUsage, primary: "nada") == AgentKind.withUsage)
    }

    @Test func testRestanteEhOdoLimiteMaisApertado() throws {
        let later = Date().addingTimeInterval(3600)
        let limits = [UsageLimit(usedPercent: 20, windowMinutes: 300, resetsAt: later),
                      UsageLimit(usedPercent: 85, windowMinutes: 10080, resetsAt: later)]
        let left = try #require(UsageLimit.remaining(limits))
        #expect(abs(left - 0.15) < 0.001)
        #expect(UsageLimit.remaining([UsageLimit(usedPercent: 130, windowMinutes: 300, resetsAt: later)]) == 0)
        #expect(UsageLimit.remaining([]) == nil)
    }
}
