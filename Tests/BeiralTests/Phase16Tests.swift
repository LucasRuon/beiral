import Foundation
import Testing
@testable import Beiral

private func event(_ agent: String, _ json: String, _ name: String? = nil) -> HookEvent? {
    HookEvent(HookRequest(agent: agent, event: name, body: Data(json.utf8)))
}
private func object(_ data: Data) -> NSDictionary { (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary ?? [:] }

@Suite struct AgentEventTests {
    @Test func cursor() throws {
        let shell = try #require(event("cursor", #"{"hook_event_name":"postToolUse","conversation_id":"c1","workspace_roots":["/p/app"],"tool_name":"Shell","tool_input":{"command":"npm test"},"cursor_version":"1"}"#))
        #expect(shell.name == "PostToolUse" && shell.sessionId == "c1" && shell.cwd == "/p/app")
        #expect(shell.step == "Running npm test")
        #expect(event("cursor", #"{"hook_event_name":"stop","status":"completed","conversation_id":"c"}"#)?.name == "Stop")
        #expect(event("cursor", #"{"hook_event_name":"stop","status":"aborted","conversation_id":"c"}"#)?.name == "Cancelled")
        #expect(event("cursor", #"{"hook_event_name":"afterAgentResponse","text":"pronto","conversation_id":"c"}"#)?.reply == "pronto")
        #expect(event("cursor", #"{"hook_event_name":"beforeShellExecution","command":"ls"}"#) == nil)
    }

    @Test func antigravity() throws {
        let start = try #require(event("antigravity", #"{"conversationId":"a","workspacePaths":["/w"],"invocationNum":0,"lastUserInput":"arrume"}"#, "PreInvocation"))
        #expect(start.name == "UserPromptSubmit" && start.prompt == "arrume" && start.cwd == "/w" && start.sessionId == "a")
        #expect(event("antigravity", #"{"invocationNum":3}"#, "PreInvocation")?.name == "PreToolUse")
        let tool = try #require(event("antigravity", #"{"toolCall":{"name":"run_command","args":{"CommandLine":"ls"}}}"#, "PostToolUse"))
        #expect(tool.step == "Running ls")
        #expect(event("antigravity", #"{"fullyIdle":false}"#, "Stop") == nil)
        #expect(event("antigravity", #"{"fullyIdle":true,"terminationReason":"USER_CANCELED"}"#, "Stop")?.name == "Cancelled")
        #expect(event("antigravity", #"{"fullyIdle":true,"terminationReason":"NO_TOOL_CALL"}"#, "Stop")?.name == "Stop")
    }

    @Test func grok() throws {
        let e = try #require(event("grok", #"{"hookEventName":"pre_tool_use","hook_event_name":"PreToolUse","sessionId":"g","cwd":"/p","workspaceRoot":"/p","toolName":"run_terminal_command","toolInput":{"command":"make"}}"#))
        #expect(e.name == "PreToolUse" && e.sessionId == "g" && e.step == "Running make")
        #expect(event("grok", #"{"hook_event_name":"Stop","reason":"shutdown"}"#) == nil)
        #expect(event("grok", #"{"hook_event_name":"Stop","reason":"end_turn","lastAssistantMessage":"ok"}"#)?.reply == "ok")
        #expect(event("grok", #"{"hook_event_name":"StopCancelled"}"#)?.name == "Cancelled")
        #expect(event("grok", #"{"hook_event_name":"PreToolUse","subagentType":"explore"}"#) == nil)
    }

    @Test func copilot() throws {
        let p = try #require(event("copilot", #"{"hook_event_name":"PermissionRequest","session_id":"s","tool_name":"Bash","tool_input":{"command":"rm x"}}"#))
        #expect(p.summary == "rm x" && p.always == nil)
        #expect(event("copilot", #"{"hook_event_name":"Notification","notification_type":"shell_completed"}"#) == nil)
        #expect(event("copilot", #"{"hook_event_name":"Notification","notification_type":"permission_prompt"}"#) != nil)
    }

    /// Cursor and Grok read other agents' hooks: these events must not become Claude sessions.
    @Test func eventsFromOtherAgentsAreExcluded() {
        #expect(event("claude", #"{"hook_event_name":"Stop","cursor_version":"1.7","session_id":"c"}"#) == nil)
        #expect(event("claude", #"{"hook_event_name":"Stop","hookEventName":"stop","workspaceRoot":"/p"}"#) == nil)
        #expect(event("cursor", #"{"hook_event_name":"stop","hookEventName":"stop","workspaceRoot":"/p"}"#) == nil)
        #expect(event("claude", #"{"hook_event_name":"Stop","session_id":"c"}"#) != nil)
    }

    @Test func alwaysAllowIsSupported() throws {
        let json = #"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"npm test"},"permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"npm test"}],"behavior":"allow","destination":"localSettings"},{"type":"setMode","mode":"bypassPermissions","destination":"session"}]}"#
        let rule = try #require(event("claude", json)?.always)
        #expect(rule.label == "Bash(npm test) in this project")
        // Codex rejects the field: it is never offered or sent to it.
        #expect(event("codex", json)?.always == nil)
        let out = try #require(object(HookReply.decision(.claude, allow: true, always: rule))["hookSpecificOutput"] as? NSDictionary)
        let updates = try #require((out["decision"] as? NSDictionary)?["updatedPermissions"] as? [NSDictionary])
        #expect(updates.count == 1 && updates[0]["type"] as? String == "addRules")
        let codex = try #require(object(HookReply.decision(.codex, allow: true, always: rule))["hookSpecificOutput"] as? NSDictionary)
        #expect((codex["decision"] as? NSDictionary) == ["behavior": "allow"])
    }

    @Test func eachRuleStatesItsScope() {
        func add(_ cmd: String, _ to: String) -> [String: Any] {
            ["type": "addRules", "behavior": "allow", "destination": to, "rules": [["toolName": "Bash", "ruleContent": cmd]]]
        }
        #expect(PermissionRule(suggestions: [add("a", "session"), add("b", "userSettings")])?.label == "Bash(a) in this session; Bash(b) in all projects")
    }

    @Test func copilotRequestIsReadable() throws {
        func ask(_ extra: String) -> HookEvent? { event("copilot", #"{"hook_event_name":"PermissionRequest","session_id":"s",\#(extra)}"#) }
        #expect(ask(#""tool_name":"edit","tool_input":{"path":"/p/a.swift"}"#)?.summary == "/p/a.swift")
        #expect(ask(#""tool_name":"bash","tool_input":"{\"command\":\"ls\"}""#)?.summary == "ls")
        #expect(ask(#""tool_name":"bash","tool_input":{"command":"ls"}"#)?.opaque == false)
        #expect(ask(#""tool_name":"edit","tool_input":"texto solto""#)?.opaque == true)
        #expect(ask(#""tool_name":"x","tool_input":{"n":1}"#)?.opaque == true)
        #expect(ask(#""tool_name":"x","tool_input":{}"#)?.opaque == false)
    }

    @Test func permissionNoticeIsShown() {
        #expect(event("claude", #"{"hook_event_name":"Notification","notification_type":"permission_prompt"}"#)?.asks == true)
        #expect(event("grok", #"{"hook_event_name":"Notification","notificationType":"permission_prompt"}"#)?.asks == true)
        #expect(event("claude", #"{"hook_event_name":"Notification","notification_type":"idle_prompt"}"#)?.asks == false)
    }

    @Test func unreadableRuleIsNotOffered() {
        let long = String(repeating: "x", count: 200)
        #expect(PermissionRule(suggestions: [["type": "addRules", "behavior": "allow", "destination": "session", "rules": [["toolName": "Bash", "ruleContent": long]]]]) == nil)
        #expect(PermissionRule(suggestions: [["type": "addRules", "behavior": "deny", "destination": "session", "rules": [["toolName": "Bash"]]]]) == nil)
        #expect(PermissionRule(suggestions: nil) == nil)
    }

    @Test func responsesAreGroupedByAgent() {
        #expect(object(HookReply.decision(.copilot, allow: false)) == ["behavior": "deny", "message": "Denied by the user in Beiral."])
        #expect(object(HookReply.followUp(.claude, text: "x")) == ["decision": "block", "reason": "x"])
        #expect(object(HookReply.followUp(.cursor, text: "x")) == ["followup_message": "x"])
        #expect(object(HookReply.followUp(.antigravity, text: "x")) == ["decision": "continue", "reason": "x"])
    }

    @Test func requestPathIsResolved() {
        let r = HookServer.parse(Data("POST /hook/antigravity/Stop HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}".utf8))
        #expect(r?.agent == "antigravity" && r?.event == "Stop")
        #expect(HookServer.parse(Data("POST /outro HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}".utf8))?.agent == "")
    }
}

@Suite struct AgentInstallTests {
    let dir = TempDir()
    var config: String { dir.path("cfg/hooks.json") }
    var script: String { dir.path("Beiral/agent-hook.sh") }
    private func json() throws -> NSDictionary {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: config))) as? NSDictionary)
    }

    @Test(arguments: AgentKind.allCases)
    func installingTwiceDoesNotDuplicate(_ kind: AgentKind) throws {
        try HookInstaller.install(kind, config: config, script: script)
        let once = try json()
        try HookInstaller.install(kind, config: config, script: script)
        #expect(try json() == once)
        #expect(HookInstaller.isInstalled(kind, config: config))
        #expect(!HookInstaller.isOutdated(kind, config: config, script: script))
        try HookInstaller.uninstall(kind, config: config)
        #expect(!HookInstaller.isInstalled(kind, config: config))
    }

    @Test func ownedFileIsRemovedCompletely() throws {
        for kind in [AgentKind.copilot, .grok] {
            try HookInstaller.install(kind, config: config, script: script)
            try HookInstaller.uninstall(kind, config: config)
            #expect(!FileManager.default.fileExists(atPath: config))
        }
    }

    @Test func antigravityPreservesOtherBlocks() throws {
        dir.write("cfg/hooks.json", #"{"outro":{"Stop":[{"type":"command","command":"say fim"}]}}"#)
        let before = try json()
        try HookInstaller.install(.antigravity, config: config, script: script)
        let ours = try #require(try json()["meunotch"] as? [String: Any])
        #expect(ours["PreToolUse"] == nil && ours["Stop"] != nil)
        try HookInstaller.uninstall(.antigravity, config: config)
        #expect(try json() == before)
    }

    @Test func cursorIsPreservedAndVersioned() throws {
        dir.write("cfg/hooks.json", #"{"version":1,"hooks":{"stop":[{"command":"./meu.sh"}]}}"#)
        let before = try json()
        try HookInstaller.install(.cursor, config: config, script: script)
        let hooks = try #require(try json()["hooks"] as? [String: Any])
        #expect((hooks["stop"] as? [Any])?.count == 2)
        #expect(hooks["beforeShellExecution"] == nil && hooks["preToolUse"] == nil)
        try HookInstaller.uninstall(.cursor, config: config)
        #expect(try json() == before)
    }

    @Test func legacyInstallationRequestsAnUpdate() throws {
        dir.write("cfg/hooks.json", "{}")
        try HookInstaller.install(.claude, config: config, script: script)
        let old = try String(contentsOfFile: config, encoding: .utf8).replacingOccurrences(of: " claude 320 Stop", with: " claude 3")
        dir.write("cfg/hooks.json", old)
        #expect(HookInstaller.isInstalled(.claude, config: config))
        #expect(HookInstaller.isOutdated(.claude, config: config, script: script))
    }

    /// The installed command actually runs with the app closed: exits successfully and writes only where the agent
    /// requires JSON.
    @Test(arguments: AgentKind.allCases)
    func commandWorksWithTheAppClosed(_ kind: AgentKind) throws {
        try HookInstaller.install(kind, config: config, script: script)
        let ev = kind == .cursor ? "stop" : "Stop"
        func run() throws -> (Int32, String) {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "echo '{}' | { " + HookInstaller.command(kind, event: ev, script: script) + "; }"]
            p.environment = ["HOME": dir.url.path]
            p.standardOutput = out
            try p.run(); p.waitUntilExit()
            return (p.terminationStatus, String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let needsJSON = [AgentKind.cursor, .antigravity, .codex].contains(kind)
        #expect(try run() == (0, needsJSON ? "{}" : ""))
        // Script deleted (only new agents have the safeguard).
        try FileManager.default.removeItem(atPath: script)
        if kind != .claude && kind != .codex { #expect(try run().0 == 0) }
    }
}
