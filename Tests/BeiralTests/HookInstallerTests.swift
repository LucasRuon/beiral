import Foundation
import Testing
@testable import Beiral

@Suite struct HookInstallerTests {
    let dir = TempDir()
    var config: String { dir.path("cfg/settings.json") }
    var script: String { dir.path("Beiral/agent-hook.sh") }

    private func json(_ path: String) throws -> NSDictionary {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? NSDictionary)
    }

    @Test(arguments: AgentKind.allCases)
    func freshInstallationCanBeRemoved(_ kind: AgentKind) throws {
        #expect(!HookInstaller.isInstalled(kind, config: config))
        try HookInstaller.install(kind, config: config, script: script)
        #expect(HookInstaller.isInstalled(kind, config: config))
        #expect(FileManager.default.isExecutableFile(atPath: script))
        try HookInstaller.uninstall(kind, config: config)
        #expect(!HookInstaller.isInstalled(kind, config: config))
        // For files owned entirely by us, removal deletes them; Cursor keeps the format version.
        switch kind {
        case .copilot, .grok: #expect(!FileManager.default.fileExists(atPath: config))
        case .cursor: #expect(try json(config) == ["version": 1])
        default: #expect(try json(config) == [:])
        }
    }

    @Test func existingContentIsPreservedWithoutDuplicates() throws {
        let original = """
            {"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"say fim"}]}],"Futuro":{"x":1}}}
            """
        dir.write("cfg/settings.json", original)
        let before = try json(config)
        try HookInstaller.install(.claude, config: config, script: script)
        try HookInstaller.install(.claude, config: config, script: script)
        let hooks = try #require(try json(config)["hooks"] as? [String: Any])
        #expect((hooks["Stop"] as? [Any])?.count == 2)
        #expect((hooks["PreToolUse"] as? [Any])?.count == 1)
        try HookInstaller.uninstall(.claude, config: config)
        #expect(try json(config) == before)
        // The first backup predates Beiral and is readable only by its owner.
        let backup = config + ".meunotch-backup"
        #expect(try String(contentsOfFile: backup, encoding: .utf8) == original)
        #expect(try FileManager.default.attributesOfItem(atPath: backup)[.posixPermissions] as? Int == 0o600)
    }

    @Test(arguments: ["{ quebrado", "[1,2]", "{\"hooks\":[]}", "{\"hooks\":{\"Stop\":\"x\"}}"])
    func unexpectedFileRemainsIntact(_ text: String) {
        dir.write("cfg/settings.json", text)
        #expect(throws: (any Error).self) { try HookInstaller.install(.claude, config: config, script: script) }
        #expect((try? String(contentsOfFile: config, encoding: .utf8)) == text)
    }

    @Test func onlyLatestCopiesAreKept() throws {
        dir.write("cfg/settings.json", "{}")
        for i in 1...9 { dir.write("cfg/settings.json.meunotch-backup-\(i)", "{}") }
        try HookInstaller.install(.claude, config: config, script: script)
        let copies = try FileManager.default.contentsOfDirectory(atPath: dir.path("cfg")).filter { $0.contains("backup-") }
        #expect(copies.count == 5)
    }
}

@Suite struct HookEventTests {
    private func event(_ json: String, agent: String = "claude") -> HookEvent? { HookEvent(HookRequest(agent: agent, body: Data(json.utf8))) }

    @Test func permissionRequestIsParsed() throws {
        let e = try #require(event(#"{"hook_event_name":"PermissionRequest","session_id":"s","cwd":"/p","tool_name":"Bash","tool_input":{"command":"npm i\nls"}}"#))
        #expect(e.name == "PermissionRequest" && e.sessionId == "s" && e.cwd == "/p" && e.tool == "Bash")
        #expect(e.summary == "npm i ⏎ ls")
        #expect(e.step == "Running npm i ⏎ ls")
    }

    @Test func invalidValuesAreRejected() {
        #expect(event("lixo") == nil)
        #expect(event("{}") == nil)
        #expect(event(#"{"hook_event_name":"Stop"}"#, agent: "outro") == nil)
        #expect(event(#"{"hook_event_name":"Stop"}"#)?.sessionId == "unknown")
    }

    @Test func hookTextsAreGenerated() {
        #expect(AgentText.toolLabel("mcp__linear__CreateIssue") == "linear · CreateIssue")
        #expect(AgentText.summary(tool: "Write", input: ["file_path": NSHomeDirectory() + "/.zshrc"]) == "~/.zshrc")
        #expect(AgentText.summary(tool: "Bash", input: ["command": String(repeating: "x", count: 700)]).hasSuffix("…"))
        #expect(AgentText.summary(tool: "mcp__a__b", input: ["z": "último", "a": "", "b": "primeiro"]) == "a= · b=primeiro · z=último")
        #expect(AgentText.summary(tool: "mcp__a__b", input: ["n": 1]) == "mcp__a__b")
    }

    @Test func httpRequestIsParsed() {
        func p(_ s: String) -> HookRequest? { HookServer.parse(Data(s.utf8)) }
        #expect(p("POST /hook/claude HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}")?.agent == "claude")
        #expect(p("POST /hook/claude HTTP/1.1\r\nContent-Length: 5\r\n\r\n{}") == nil)
        #expect(p("POST /hook/claude HTTP/1.1\r\nContent-Length: -1\r\n\r\n{}") == nil)
        #expect(p("POST /hook/claude HTTP/1.1\r\nContent-Length: 99999999999\r\n\r\n{}") == nil)
        #expect(p("POST /hook/claude HTTP/1.1\r\n") == nil)
    }
}
