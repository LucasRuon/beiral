import AppKit
import ScriptingBridge

/// Onde uma sessão roda, como o script de hook informou.
struct TerminalRef: Equatable, Sendable {
    /// "ttys013".
    let tty: String
    /// O processo do agente naquele terminal.
    let pid: Int32
    var program = ""
    var bundleID = ""
    /// Caminho do socket e painel, quando a sessão roda dentro do tmux.
    var tmuxSocket = ""
    var pane = ""

    enum Host: Equatable { case tmux, terminal, iterm, ghostty, other }

    var host: Host {
        if !tmuxSocket.isEmpty, !pane.isEmpty { return .tmux }
        switch program {
        case "Apple_Terminal": return .terminal
        case "iTerm.app": return .iterm
        // Uma sessão aberta sem o ambiente do terminal (`env -i`) chega sem nome: o Ghostty a acha pelo `tty`.
        case "ghostty", "": return .ghostty
        default: return .other
        }
    }

    /// Nil se faltar o terminal ou o processo, ou se vier algo fora do formato (vai para um script).
    init?(headers: [String: String]) {
        let tty = headers["x-meunotch-tty"] ?? ""
        guard tty.range(of: #"^ttys[0-9]{1,4}$"#, options: .regularExpression) != nil,
              let pid = headers["x-meunotch-pid"].flatMap({ Int32($0) }), pid > 1 else { return nil }
        self.tty = tty
        self.pid = pid
        program = headers["x-meunotch-term"] ?? ""
        bundleID = headers["x-meunotch-app"] ?? ""
        let socket = (headers["x-meunotch-tmux"] ?? "").split(separator: ",").first.map(String.init) ?? ""
        let pane = headers["x-meunotch-pane"] ?? ""
        if socket.hasPrefix("/"), pane.range(of: #"^%[0-9]+$"#, options: .regularExpression) != nil {
            tmuxSocket = socket
            self.pane = pane
        }
    }
}

/// Digita a resposta na aba da própria sessão. Só onde dá para identificar a aba sem adivinhar:
/// painel do tmux, ou aba do Terminal, do iTerm e do Ghostty pelo `tty`.
enum TerminalSender {
    enum Outcome: Equatable {
        case typed
        /// A aba não foi achada, o agente não está mais em primeiro plano ou o app não é um dos conhecidos.
        case unavailable
        /// Falta a permissão de Automação para controlar o app de terminal.
        case denied
    }

    /// Envios e "Abrir a sessão" em série e fora da thread principal: dois ao mesmo tempo se misturariam.
    static let queue = DispatchQueue(label: "Beiral.terminal", qos: .userInitiated)

    /// O tmux trata um argumento terminado em ";" como fim de comando, mesmo com `-l --`.
    static func tmuxLiteral(_ line: String) -> String {
        line.hasSuffix(";") ? line.dropLast() + "\\;" : line
    }

    /// O texto numa linha só, sem controles: uma quebra enviaria pela metade, um ESC seria um comando.
    static func clean(_ text: String) -> String {
        let flat = text.components(separatedBy: .newlines).joined(separator: " ")
        let scalars = flat.unicodeScalars.map { u -> Unicode.Scalar in
            switch u.value {
            case 0x00...0x1F, 0x7F...0x9F: " "
            default: u
            }
        }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
    }

    /// O agente ainda é o processo em primeiro plano daquele terminal. Sem isto, depois de ele
    /// fechar, o texto cairia no shell e seria executado.
    static func isForeground(_ ref: TerminalRef, psOutput: String? = nil) -> Bool {
        let out = psOutput ?? run("/bin/ps", ["-o", "stat=,tty=,comm=", "-p", String(ref.pid)]).output
        let parts = out.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map(String.init)
        guard parts.count == 3, parts[0].contains("+"), parts[1] == ref.tty else { return false }
        let name = (parts[2].trimmingCharacters(in: .whitespacesAndNewlines) as NSString).lastPathComponent
        return !["sh", "bash", "zsh", "fish", "dash", "-sh", "-bash", "-zsh", "-fish", "login"].contains(name)
    }

    static func send(_ text: String, to ref: TerminalRef) -> Outcome {
        let line = clean(text)
        guard !line.isEmpty, isForeground(ref) else { return .unavailable }
        switch ref.host {
        case .tmux: return sendTmux(line, ref)
        case .terminal, .iterm:
            guard isRunning(ref.host) else { return .unavailable }
            return apple(script(ref, typing: line))
        case .ghostty: return sendGhostty(line, ref)
        case .other: return .unavailable
        }
    }

    /// Traz a aba da sessão para a frente; sem como achá-la, o app (ou o editor, na pasta do projeto).
    /// O AppleScript pode esperar o pedido de Automação do macOS: nada disso roda na thread principal.
    static func reveal(_ ref: TerminalRef, cwd: String) {
        queue.async {
            switch ref.host {
            case .terminal, .iterm:
                if isRunning(ref.host), apple(script(ref, typing: nil)) == .typed { return }
            case .tmux:
                if let tmux = tmuxPath {
                    _ = run(tmux, ["-S", ref.tmuxSocket, "select-window", "-t", ref.pane])
                    _ = run(tmux, ["-S", ref.tmuxSocket, "select-pane", "-t", ref.pane])
                }
            case .ghostty:
                if let app = focusGhostty(tty: ref.tty) {
                    DispatchQueue.main.async {
                        // Com o Beiral ativo (o clique no notch), o macOS só deixa passar a vez se ela for cedida.
                        if NSApp.isActive { NSApp.yieldActivation(to: app) }
                        if !app.activate(from: .current, options: [.activateAllWindows]) { app.activate(options: [.activateAllWindows]) }
                    }
                    return
                }
            case .other: break
            }
            DispatchQueue.main.async { open(ref, cwd: cwd) }
        }
    }

    private static func open(_ ref: TerminalRef, cwd: String) {
        let ws = NSWorkspace.shared
        guard !ref.bundleID.isEmpty, let app = ws.urlForApplication(withBundleIdentifier: ref.bundleID) else { return }
        let config = NSWorkspace.OpenConfiguration()
        // Um editor abre na janela do projeto; um terminal, só vem para a frente (abrir a pasta criaria outra janela).
        if isEditor(ref.bundleID), !cwd.isEmpty {
            ws.open([URL(fileURLWithPath: cwd)], withApplicationAt: app, configuration: config)
        } else {
            ws.openApplication(at: app, configuration: config)
        }
    }

    static func isEditor(_ bundleID: String) -> Bool {
        ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed",
         "com.exafunction.windsurf", "com.google.antigravity"].contains(bundleID)
    }

    // MARK: tmux

    private static var tmuxPath: String? {
        ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func sendTmux(_ line: String, _ ref: TerminalRef) -> Outcome {
        guard let tmux = tmuxPath else { return .unavailable }
        let base = ["-S", ref.tmuxSocket]
        // O painel continua sendo o daquele terminal e não está em modo de cópia (onde teclas são comandos).
        let info = run(tmux, base + ["display-message", "-p", "-t", ref.pane, "#{pane_tty} #{pane_in_mode}"])
        guard info.status == 0, info.output.trimmingCharacters(in: .whitespacesAndNewlines) == "/dev/\(ref.tty) 0" else { return .unavailable }
        guard run(tmux, base + ["send-keys", "-t", ref.pane, "-l", "--", tmuxLiteral(line)]).status == 0 else { return .unavailable }
        // O Enter vai à parte: junto do texto, a interface do agente o trata como parte do que foi colado.
        Thread.sleep(forTimeInterval: 0.3)
        return run(tmux, base + ["send-keys", "-t", ref.pane, "Enter"]).status == 0 ? .typed : .unavailable
    }

    // MARK: Ghostty

    private struct GhosttyTerminal {
        let app: NSRunningApplication
        let scripting: SBApplication
        let terminal: SBObject
    }

    /// O terminal daquele `tty`. Pelo processo, e não pelo nome: o Ghostty pode estar aberto várias vezes
    /// (`open -na`), e o AppleScript só enxergaria uma delas. `denied` se faltar a permissão de Automação.
    private static func ghosttyTerminal(tty: String) -> (found: GhosttyTerminal?, denied: Bool) {
        var denied = false
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.mitchellh.ghostty") {
            guard let scripting = SBApplication(processIdentifier: app.processIdentifier) else { continue }
            scripting.timeout = 600   // 10 s, em sessentavos
            // Um Ghostty sem scripting não tem `terminals`, e pedir a chave lançaria uma exceção que encerra o app.
            guard scripting.responds(to: NSSelectorFromString("terminals")) else { continue }
            guard let terminals = scripting.value(forKey: "terminals") as? SBElementArray,
                  // Sem `tty` nos terminais, pedir a lista deles lançaria uma exceção e encerraria o app.
                  (terminals.firstObject as? NSObject)?.responds(to: NSSelectorFromString("tty")) == true,
                  let i = terminals.array(byApplying: NSSelectorFromString("tty"))
                    .firstIndex(where: { $0 as? String == "/dev/" + tty }),
                  let terminal = terminals.object(at: i) as? SBObject else {
                if (scripting.lastError() as NSError?)?.code == -1743 { denied = true }
                continue
            }
            return (GhosttyTerminal(app: app, scripting: scripting, terminal: terminal), false)
        }
        return (nil, denied)
    }

    private static func focusGhostty(tty: String) -> NSRunningApplication? {
        let focus = NSSelectorFromString("focus")
        // Um Ghostty antigo não tem `tty` nem `focus`.
        guard let g = ghosttyTerminal(tty: tty).found, g.terminal.responds(to: focus) else { return nil }
        g.terminal.perform(focus)
        return g.terminal.lastError() == nil ? g.app : nil
    }

    private static func sendGhostty(_ line: String, _ ref: TerminalRef) -> Outcome {
        let (found, denied) = ghosttyTerminal(tty: ref.tty)
        let input = NSSelectorFromString("inputText:to:"), action = NSSelectorFromString("performAction:on:")
        guard let g = found else { return denied ? .denied : .unavailable }
        guard g.scripting.responds(to: input), g.scripting.responds(to: action) else { return .unavailable }
        g.scripting.perform(input, with: line, with: g.terminal)
        guard g.scripting.lastError() == nil else { return .unavailable }
        // O Enter vai à parte, como no tmux. É o byte de retorno: `send key` não dá para chamar por aqui.
        Thread.sleep(forTimeInterval: 0.3)
        g.scripting.perform(action, with: "text:\\r", with: g.terminal)
        return g.scripting.lastError() == nil ? .typed : .unavailable
    }

    // MARK: Terminal e iTerm

    private static func isRunning(_ host: TerminalRef.Host) -> Bool {
        let id = host == .terminal ? "com.apple.Terminal" : "com.googlecode.iterm2"
        return !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
    }

    /// Com `typing` escreve e envia; sem, só seleciona a aba. Devolve "ok" ou "missing".
    static func script(_ ref: TerminalRef, typing: String?) -> String {
        let device = "/dev/\(ref.tty)"
        let text = typing.map { $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        if ref.host == .iterm {
            let action = text.map { """
                            tell s to write text "\($0)" newline NO
                            delay 0.3
                            tell s to write text ""
            """ } ?? """
                            select s
                            select t
                            select w
                            activate
            """
            return """
            tell application id "com.googlecode.iterm2"
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if tty of s is "\(device)" then
            \(action)
                                return "ok"
                            end if
                        end repeat
                    end repeat
                end repeat
                return "missing"
            end tell
            """
        }
        let action = text.map { """
                        do script "\($0)" in t
                        delay 0.3
                        do script "" in t
        """ } ?? """
                        set selected of t to true
                        set index of w to 1
                        activate
        """
        return """
        tell application id "com.apple.Terminal"
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is "\(device)" then
        \(action)
                        return "ok"
                    end if
                end repeat
            end repeat
            return "missing"
        end tell
        """
    }

    /// Pelo `osascript`: o NSAppleScript não é seguro entre threads, e a mídia já usa o dela. A permissão
    /// de Automação continua sendo a do Beiral, que é o responsável pelo processo.
    private static func apple(_ source: String) -> Outcome {
        let r = run("/usr/bin/osascript", ["-e", source], captureErrors: true)
        // -1743: o usuário não liberou a Automação.
        if r.status != 0 { return r.output.contains("-1743") ? .denied : .unavailable }
        return r.output.trimmingCharacters(in: .whitespacesAndNewlines) == "ok" ? .typed : .unavailable
    }

    private static func run(_ path: String, _ args: [String], captureErrors: Bool = false) -> (status: Int32, output: String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = pipe
        p.standardError = captureErrors ? pipe : FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
