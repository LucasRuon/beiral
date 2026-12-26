import Foundation
import Testing
@testable import Beiral

private func event(_ agent: String, _ json: String, terminal: TerminalRef? = nil) -> HookEvent? {
    HookEvent(HookRequest(agent: agent, body: Data(json.utf8), terminal: terminal))
}
private func permission(_ tool: String, _ input: String, agent: String = "claude") -> HookEvent? {
    event(agent, #"{"hook_event_name":"PermissionRequest","session_id":"s","tool_name":"\#(tool)","tool_input":\#(input)}"#)
}
private func texts(_ d: ApprovalDetail, _ kind: DetailLine.Kind) -> [String] { d.lines.filter { $0.kind == kind }.map(\.text) }

@Suite struct ApprovalDetailTests {
    @Test func commandIsCompleteAndUnsandboxed() {
        let long = String(repeating: "x", count: 2000) + "; rm -rf y"
        let d = ApprovalDetail.make(tool: "Bash", input: ["command": long, "dangerouslyDisableSandbox": true])
        #expect(d.complete && d.command == long && !d.fitsSummary)
        #expect(texts(d, .plain).joined() == long)
        #expect(texts(d, .header).first?.hasPrefix("NO SANDBOX") == true)
        #expect(ApprovalDetail.make(tool: "Bash", input: ["command": "ls", "description": "lista", "timeout": 5]).fitsSummary)
    }

    @Test func editShowsTheDiffWithContext() {
        let d = ApprovalDetail.make(tool: "Edit", input: ["file_path": "/p/a.swift", "old_string": "a\nb\nc", "new_string": "a\nB\nc"])
        #expect(d.lines.map(\.copied) == ["/p/a.swift", "  a", "- b", "+ B", "  c"])
        #expect(!d.fitsSummary)
    }

    @Test func writeAndMultiEditShowEverything() {
        let w = ApprovalDetail.make(tool: "Write", input: ["file_path": "/p/b", "content": "um\ndois", "outro": "x"])
        #expect(texts(w, .add) == ["um", "dois"])
        #expect(texts(w, .plain) == ["outro=x"])
        let m = ApprovalDetail.make(tool: "MultiEdit", input: ["file_path": "/p/c", "edits": [["old_string": "1", "new_string": "2"], ["old_string": "3", "new_string": "4", "replace_all": true]]])
        #expect(texts(m, .remove) == ["1", "3"] && texts(m, .add) == ["2", "4"])
        #expect(texts(m, .header).last?.hasSuffix("(all occurrences)") == true)
    }

    @Test func patchSubagentAndUnknownToolAreHandled() {
        let p = ApprovalDetail.make(tool: "apply_patch", input: ["command": "*** Begin Patch\n*** Update File: a\n@@\n-x\n+y\n z"])
        #expect(texts(p, .add) == ["y"] && texts(p, .remove) == ["x"] && texts(p, .context) == ["z"])
        let t = ApprovalDetail.make(tool: "Task", input: ["description": "d", "prompt": "apague tudo"])
        #expect(!t.fitsSummary && texts(t, .plain) == ["apague tudo"])
        let m = ApprovalDetail.make(tool: "mcp__a__b", input: ["n": 1, "sql": "DROP\nTABLE"])
        #expect(m.text.contains("n=1") && m.text.contains("DROP\nTABLE"))
    }

    @Test func controlsKeepTextVisibleAndTheLimitBlocksInput() {
        let d = ApprovalDetail.make(tool: "Bash", input: ["command": "ls \u{202E}mr\u{1B}[2K"])
        #expect(!d.lines[0].text.unicodeScalars.contains { $0.value == 0x202E || $0.value == 0x1B })
        let big = ApprovalDetail.make(tool: "Write", input: ["file_path": "/x", "content": String(repeating: "a\n", count: 5000)])
        #expect(!big.complete && big.lines.count == ApprovalDetail.maxLines + 1)
        #expect(!ApprovalDetail.make(tool: "Bash", input: ["command": String(repeating: "z", count: ApprovalDetail.maxCharacters + 1)]).complete)
    }

    @Test func copilotUsesItsOwnNames() throws {
        let e = try #require(permission("edit", #"{"path":"/p/a","old_str":"q","new_str":"r"}"#, agent: "copilot"))
        #expect(e.detail?.lines.map(\.copied) == ["/p/a", "- q", "+ r"])
    }
}

@Suite struct QuestionTests {
    private let input = #"{"questions":[{"question":"Cor?","header":"Cor","options":[{"label":"Azul","description":"a"},{"label":"Verde","description":"v"}],"multiSelect":false}]}"#

    @Test func onlyClaudeAndTheDocumentedFormatAreSupported() throws {
        let e = try #require(permission("AskUserQuestion", input))
        #expect(e.questions?.first?.options.map(\.label) == ["Azul", "Verde"] && e.input != nil)
        #expect(permission("AskUserQuestion", input, agent: "codex")?.questions == nil)
        #expect(permission("AskUserQuestion", #"{"questions":[{"question":"?"}]}"#)?.questions == nil)
        #expect(permission("Bash", #"{"command":"ls"}"#)?.input == nil)
    }

    @Test func responseReturnsWithArguments() throws {
        let e = try #require(permission("AskUserQuestion", input))
        let data = HookReply.decision(.claude, allow: true, input: e.input, answers: ["Cor?": "Verde"])
        let out = try #require((try JSONSerialization.jsonObject(with: data)) as? [String: Any])
        let decision = try #require((out["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any])
        let updated = try #require(decision["updatedInput"] as? [String: Any])
        #expect(updated["answers"] as? [String: String] == ["Cor?": "Verde"])
        #expect((updated["questions"] as? [Any])?.count == 1)
        // Denial never includes arguments.
        #expect(!String(decoding: HookReply.decision(.claude, allow: false, input: e.input), as: UTF8.self).contains("updatedInput"))
    }

    @Test func choicesAndFreeTextAreSupported() {
        let one = AgentQuestion(question: "q", header: "", options: [.init(label: "A", detail: ""), .init(label: "B", detail: "")], multiSelect: false)
        #expect(one.answer(chosen: [], other: "  ") == nil)
        #expect(one.answer(chosen: ["B"], other: "") == "B")
        #expect(one.answer(chosen: ["B"], other: "outra") == "outra")
        let many = AgentQuestion(question: "q", header: "", options: one.options, multiSelect: true)
        #expect(many.answer(chosen: ["B", "A"], other: "C") == "A,B,C")
    }
}

@Suite struct ProgressTests {
    @Test func eachSourceProvidesItsSteps() throws {
        let todo = try #require(event("claude", #"{"hook_event_name":"PreToolUse","tool_name":"TodoWrite","tool_input":{"todos":[{"content":"um","status":"completed"},{"content":"dois","status":"in_progress"}]}}"#)?.steps)
        #expect(todo.apply(to: []).map(\.status) == [.done, .inProgress])
        let plan = try #require(event("codex", #"{"hook_event_name":"PreToolUse","tool_name":"update_plan","tool_input":{"plan":[{"step":"a","status":"pending"}]}}"#)?.steps)
        #expect(plan.apply(to: []).map(\.title) == ["a"])
        var steps: [AgentStep] = []
        for json in [#"{"hook_event_name":"TaskCreated","task_id":"1","task_subject":"criar"}"#,
                     #"{"hook_event_name":"PreToolUse","tool_name":"TaskUpdate","tool_input":{"taskId":"1","status":"completed"}}"#] {
            steps = try #require(event("claude", json)?.steps).apply(to: steps)
        }
        #expect(steps == [AgentStep(id: "1", title: "criar", status: .done)])
        let gone = try #require(event("claude", #"{"hook_event_name":"PreToolUse","tool_name":"TaskUpdate","tool_input":{"taskId":"1","status":"deleted"}}"#)?.steps)
        #expect(gone.apply(to: steps).isEmpty)
        #expect(event("claude", #"{"hook_event_name":"PostToolUse","tool_name":"TodoWrite","tool_input":{"todos":[]}}"#)?.steps == nil)
    }

    @Test func interruptionAndSubagentsAreHandled() throws {
        #expect(event("claude", #"{"hook_event_name":"Interrupt","session_id":"s","source":"user"}"#)?.name == "Cancelled")
        #expect(event("codex", #"{"hook_event_name":"Interrupt","session_id":"s"}"#)?.name == "Cancelled")
        let sub = try #require(event("claude", #"{"hook_event_name":"SubagentStart","agent_id":"a1","agent_type":"Explore"}"#))
        #expect(sub.agentId == "a1" && sub.agentType == "Explore")
        let stop = try #require(event("claude", #"{"hook_event_name":"Stop","background_tasks":[{"type":"subagent"},{"type":"shell"}]}"#))
        #expect(stop.backgroundSubagents == 1)
        #expect(event("codex", #"{"hook_event_name":"Stop"}"#)?.backgroundSubagents == nil)
    }

    @Test func fullResponseIncludesCodeBlocks() throws {
        let long = String(repeating: "y", count: 3000)
        #expect(event("claude", #"{"hook_event_name":"Stop","last_assistant_message":"\#(long)"}"#)?.reply == long)
        #expect(CodeBlocks.extract("a\n```swift\nlet x = 1\n```\nb\n```\ny\n") == "let x = 1\n\ny\n")
        #expect(CodeBlocks.extract("sem código") == nil)
    }
}

@Suite struct TerminalTests {
    private let headers = ["x-meunotch-tty": "ttys013", "x-meunotch-pid": "4242", "x-meunotch-term": "Apple_Terminal"]

    @Test func onlyExpectedFormatIsAccepted() throws {
        #expect(try #require(TerminalRef(headers: headers)).host == .terminal)
        #expect(TerminalRef(headers: ["x-meunotch-tty": "ttys013\" & (do shell script", "x-meunotch-pid": "4242"]) == nil)
        #expect(TerminalRef(headers: ["x-meunotch-tty": "ttys013", "x-meunotch-pid": "1"]) == nil)
        var h = headers
        h["x-meunotch-tmux"] = "/private/tmp/tmux-501/default,123,0"; h["x-meunotch-pane"] = "%3"
        let t = try #require(TerminalRef(headers: h))
        #expect(t.host == .tmux && t.tmuxSocket == "/private/tmp/tmux-501/default" && t.pane == "%3")
        h["x-meunotch-pane"] = "0; kill"
        #expect(TerminalRef(headers: h)?.host == .terminal)
    }

    @Test func httpRequestIncludesTheTerminal() throws {
        let body = "{}"
        let raw = "POST /hook/claude HTTP/1.1\r\nContent-Length: 2\r\nX-Meunotch-Tty: ttys001\r\nX-Meunotch-Pid: 99\r\nX-Meunotch-Tmux: \r\n\r\n\(body)"
        let req = try #require(HookServer.parse(Data(raw.utf8)))
        #expect(req.terminal?.tty == "ttys001" && req.terminal?.pid == 99 && req.body.count == 2)
    }

    @Test func typingRequiresTheAgentInTheForeground() throws {
        let ref = try #require(TerminalRef(headers: headers))
        #expect(TerminalSender.isForeground(ref, psOutput: "S+   ttys013  claude\n"))
        #expect(!TerminalSender.isForeground(ref, psOutput: "S    ttys013  claude\n"))
        #expect(!TerminalSender.isForeground(ref, psOutput: "S+   ttys014  claude\n"))
        #expect(!TerminalSender.isForeground(ref, psOutput: "S+   ttys013  -zsh\n"))
        #expect(!TerminalSender.isForeground(ref, psOutput: ""))
    }

    @Test func singleLineTextIsEscaped() throws {
        #expect(TerminalSender.clean(" a\nb\u{1B}[A\r\n") == "a b [A")
        let ref = try #require(TerminalRef(headers: headers))
        let s = TerminalSender.script(ref, typing: #"diga "oi" \ fim"#)
        #expect(s.contains(#"do script "diga \"oi\" \\ fim" in t"#))
        #expect(s.contains(#"if tty of t is "/dev/ttys013""#))
        var error: NSDictionary?
        #expect(NSAppleScript(source: s)?.compileAndReturnError(&error) == true)
        #expect(NSAppleScript(source: TerminalSender.script(ref, typing: nil))?.compileAndReturnError(&error) == true)
    }
}

@Suite struct HookUpgradeTests {
    @Test func legacyInstallationStillWorksAndRequestsAnUpdate() throws {
        let dir = TempDir()
        for kind in [AgentKind.claude, .codex] {
            let config = dir.path("\(kind.rawValue).json"), script = dir.path("Beiral/agent-hook.sh")
            try HookInstaller.install(kind, config: config, script: script)
            #expect(!HookInstaller.isOutdated(kind, config: config, script: script))
            var root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: config))) as? [String: Any])
            var hooks = try #require(root["hooks"] as? [String: Any])
            for ev in HookInstaller.extraEvents(kind) { hooks[ev] = nil }
            root["hooks"] = hooks
            try JSONSerialization.data(withJSONObject: root).write(to: URL(fileURLWithPath: config))
            #expect(HookInstaller.isInstalled(kind, config: config))
            #expect(HookInstaller.isOutdated(kind, config: config, script: script))
        }
        #expect(HookInstaller.extraEvents(.claude).contains("Interrupt"))
    }
}

@Suite struct ReviewTests {
    /// A response larger than the socket buffer (approved plan) arrives in full.
    @Test func largeResponseArrivesIntact() throws {
        let path = "/tmp/mn-\(UUID().uuidString.prefix(8)).sock"
        let big = Data(String(repeating: "x", count: 100_000).utf8)
        let server = HookServer(path: path) { _, responder in responder.send(big) }
        #expect(server.start())
        defer { server.stop() }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        p.arguments = ["-s", "--max-time", "5", "--unix-socket", path, "-X", "POST", "--data-binary", "{}", "http://meunotch/hook/claude"]
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        #expect(data.count == big.count)
    }

    @Test func trailingSemicolonSurvivesTmux() {
        #expect(TerminalSender.tmuxLiteral("return x;") == #"return x\;"#)
        #expect(TerminalSender.tmuxLiteral("a; b") == "a; b")
    }

    @Test func compactionOccursMidTurn() {
        #expect(event("claude", #"{"hook_event_name":"SessionStart","source":"compact"}"#)?.midTurn == true)
        #expect(event("claude", #"{"hook_event_name":"SessionStart","source":"resume"}"#)?.midTurn == false)
    }
}
