import Darwin
import Foundation
import Testing
@testable import Beiral

@Suite struct Phase20AgentTests {
    @Test func pedidoMostraTodosOsCampos() {
        #expect(AgentText.summary(tool: "mcp__pg__run", input: ["sql": "DROP TABLE u", "database": "prod", "n": 1])
                == "database=prod · n=1 · sql=DROP TABLE u")
        #expect(AgentText.summary(tool: "mcp__pg__run", input: ["a": "x", "sql": String(repeating: "y", count: 700)]).hasSuffix("…"))
    }

    @Test func patchMostraArquivosEConteudo() {
        let patch = "*** Begin Patch\n*** Update File: /Users/x/.zshrc\n+rm -rf y\n*** End Patch"
        let s = AgentText.summary(tool: "apply_patch", input: ["command": patch])
        #expect(s.hasPrefix("/Users/x/.zshrc — ") && s.contains("+rm -rf y"))
        // Sem o texto do patch devolve o nome da ferramenta, que o cartão trata como ilegível.
        #expect(AgentText.summary(tool: "apply_patch", input: [:]) == "apply_patch")
    }

    @Test func alcanceDoPedidoAparece() {
        #expect(AgentText.summary(tool: "Bash", input: ["command": "ls", "dangerouslyDisableSandbox": true]) == "SEM SANDBOX: ls")
        #expect(AgentText.summary(tool: "Grep", input: ["pattern": "key", "path": NSHomeDirectory() + "/.ssh"]) == "key em ~/.ssh")
    }

    @Test func quebrasEControlesFicamVisiveis() {
        #expect(AgentText.summary(tool: "Bash", input: ["command": "a\r\nb\rc\u{2028}d\n"]) == "a ⏎ b ⏎ c ⏎ d")
        #expect(AgentText.flat("a\u{202E}b\u{1B}") == "a\u{FFFD}b\u{FFFD}")
        // Espaços bem no ponto do corte não escondem o que vem depois.
        let long = String(repeating: "x", count: 590) + String(repeating: " ", count: 30) + "; rm y"
        #expect(AgentText.summary(tool: "Bash", input: ["command": long]).hasSuffix("…"))
    }

    @Test func cartaoFechadoSoLiberaOQueCabe() {
        #expect(AgentApproval.fitsCard("npm install"))
        #expect(!AgentApproval.fitsCard("ls ⏎ rm x"))
        #expect(!AgentApproval.fitsCard("cat x; " + String(repeating: "a", count: 73)))
        #expect(!AgentApproval.fitsCard(String(repeating: "漢", count: 80)))
    }

    @Test func avisoEExpiracaoDaSessao() {
        #expect(AgentState.done.afterNotice == .done)
        #expect(AgentState.working.afterNotice == .working)
        #expect(AgentState.idle.afterNotice == .waiting)
        var s = AgentSession(kind: .claude, sessionId: "s", cwd: "/p")
        s.state = .waiting
        let later = s.lastEvent.addingTimeInterval(3 * 3600)
        #expect(s.expired(now: later, hasApproval: false))
        #expect(!s.expired(now: later, hasApproval: true))
        #expect(!s.expired(now: s.lastEvent, hasApproval: false))
    }

    @Test func instalarSegueOSymlink() throws {
        let dir = TempDir()
        let real = dir.write("dotfiles/settings.json", "{}")
        let link = dir.path("settings.json")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "dotfiles/settings.json")
        try HookInstaller.install(.claude, config: link, script: dir.path("hook.sh"))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link) == "dotfiles/settings.json")
        #expect(try String(contentsOf: real, encoding: .utf8).contains("hook.sh"))
        #expect(FileManager.default.fileExists(atPath: link + ".meunotch-backup"))
    }

    @Test func nomeDoVideoLevaOId() {
        let args = VideoDownloader.arguments(url: URL(string: "https://youtu.be/a")!, output: URL(fileURLWithPath: "/tmp/o"),
                                             partials: URL(fileURLWithPath: "/tmp/p"))
        #expect(args.contains { $0.contains("[%(id)") })
    }

    @Test func achaOsFilhosDoProcesso() async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "/bin/sleep 30 & wait"]
        try p.run()
        var tree: [pid_t] = []
        for _ in 0..<50 where tree.count < 2 {
            try await Task.sleep(for: .milliseconds(20))
            tree = VideoDownloader.processTree(p.processIdentifier)
        }
        for pid in tree { kill(pid, SIGKILL) }
        #expect(tree.count == 2)
    }

    @Test func ordemPelaEntradaNoTray() throws {
        let dir = TempDir()
        let first = dir.write("novo.txt", "a")
        try FileManager.default.setAttributes([.creationDate: Date()], ofItemAtPath: first.path)
        Thread.sleep(forTimeInterval: 0.05)
        let last = dir.write("antigo.txt", "b")
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: last.path)
        #expect(TrayStore.newestFirst([first, last]).map(\.lastPathComponent) == ["antigo.txt", "novo.txt"])
    }

    @Test func copiaQueFalhaNaoApagaOQueJaExistia() throws {
        let dir = TempDir()
        let src = dir.write("a.txt", "novo"), dst = dir.write("b.txt", "antigo")
        #expect(!TrayStore.copy(src, to: dst))
        #expect(try String(contentsOf: dst, encoding: .utf8) == "antigo")
    }
}
