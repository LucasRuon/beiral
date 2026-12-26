import Foundation

/// Instala e remove os hooks do Beiral na configuração de cada agente.
/// Os hooks chamam um script curto que repassa o evento ao app pelo socket Unix (e não faz nada se o app estiver fechado).
enum HookInstaller {
    /// O segundo é o caminho de antes da troca de nome: conta como instalado (desatualizado) e é trocado.
    private static let markers = ["Beiral/agent-hook.sh", "\(Rename.oldName)/agent-hook.sh"]

    /// Como cada agente escreve a lista de hooks.
    private enum Format {
        /// `{"hooks": {Evento: [{"hooks": [comando]}]}}` (Claude Code, Codex, Grok).
        case grouped
        /// `{"version": 1, "hooks": {evento: [comando]}}` (Cursor, Copilot CLI).
        case flat
        /// `{"meunotch": {Evento: …}}` (Antigravity: um bloco com nome, ao lado dos outros).
        case named
    }

    private static func format(_ kind: AgentKind) -> Format {
        switch kind {
        case .claude, .codex, .grok: .grouped
        case .cursor, .copilot: .flat
        case .antigravity: .named
        }
    }

    /// Agentes que leem um arquivo só nosso dentro de uma pasta de hooks: instalar cria, remover apaga.
    private static func ownsFile(_ kind: AgentKind) -> Bool { kind == .copilot || kind == .grok }

    static func configPath(_ kind: AgentKind) -> String {
        let (variable, path) = switch kind {
        case .claude: ("BEIRAL_CLAUDE_SETTINGS", "~/.claude/settings.json")
        case .codex: ("BEIRAL_CODEX_HOOKS", "~/.codex/hooks.json")
        case .cursor: ("BEIRAL_CURSOR_HOOKS", "~/.cursor/hooks.json")
        case .copilot: ("BEIRAL_COPILOT_HOOKS", "~/.copilot/hooks/meunotch.json")
        case .antigravity: ("BEIRAL_ANTIGRAVITY_HOOKS", "~/.gemini/config/hooks.json")
        case .grok: ("BEIRAL_GROK_HOOKS", "~/.grok/hooks/meunotch.json")
        }
        return ProcessInfo.processInfo.environment[variable] ?? NSString(string: path).expandingTildeInPath
    }

    /// O `permissionRequest` do Copilot e o `Stop` de todos ficam esperando você; o resto responde na hora.
    static func events(_ kind: AgentKind) -> [String] { coreEvents(kind) + extraEvents(kind) }

    /// Acrescentados depois (interrupção, subagentes, tarefas): sem eles a instalação continua valendo,
    /// só aparece como desatualizada.
    static func extraEvents(_ kind: AgentKind) -> [String] {
        switch kind {
        case .claude: ["Interrupt", "SubagentStart", "SubagentStop", "TaskCreated"]
        case .codex: ["Interrupt", "SubagentStart", "SubagentStop"]
        case .cursor, .copilot, .antigravity, .grok: []
        }
    }

    private static func coreEvents(_ kind: AgentKind) -> [String] {
        switch kind {
        case .claude: ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Stop", "Notification", "SessionEnd"]
        case .codex: ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Stop"]
        // Nenhum hook de permissão no Cursor: uma resposta que ele não entenda bloquearia o comando.
        case .cursor: ["sessionStart", "postToolUse", "postToolUseFailure", "afterAgentThought", "afterAgentResponse", "stop", "sessionEnd"]
        case .copilot: ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Notification", "Stop", "SessionEnd"]
        // Sem PreToolUse no Antigravity: ali uma resposta vazia já significa "permitir".
        case .antigravity: ["SessionStart", "PreInvocation", "PostToolUse", "Stop"]
        case .grok: ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Notification", "Stop", "StopFailure", "StopCancelled", "SessionEnd"]
        }
    }

    /// Tempo que o script espera a resposta, em segundos. Os que dependem de você esperam mais.
    private static func wait(_ event: String) -> Int {
        switch event {
        case "PermissionRequest": 590
        // Cobre a maior janela de resposta (o app solta antes; com o app fechado o script sai na hora).
        case "Stop", "stop": 320
        // O Codex dá no máximo 3 s ao hook de interrupção.
        case "Interrupt": 2
        default: 3
        }
    }

    private static func timeout(_ event: String) -> Int {
        switch wait(event) {
        case 2: 3
        case 3: 10
        case let w: w + 10
        }
    }

    static func command(_ kind: AgentKind, event: String, script: String) -> String {
        let run = "\"\(script)\" \(kind.rawValue) \(wait(event)) \(event)"
        switch kind {
        case .claude, .codex: return run
        // Se o script sumir (pasta apagada), o hook sai com sucesso: no Copilot um erro aqui barraria a ferramenta.
        case .copilot, .grok: return "[ ! -x \"\(script)\" ] || \(run)"
        // Estes dois esperam sempre um JSON na saída.
        case .cursor, .antigravity: return "if [ -x \"\(script)\" ]; then \(run); else echo '{}'; fi"
        }
    }

    private static func handler(_ kind: AgentKind, event: String, script: String) -> [String: Any] {
        let command = command(kind, event: event, script: script)
        switch kind {
        case .cursor:
            var h: [String: Any] = ["command": command, "timeout": timeout(event)]
            // O Cursor para de aceitar respostas depois de 5; aqui cada uma é você digitando.
            if event == "stop" { h["loop_limit"] = NSNull() }
            return h
        case .copilot: return ["type": "command", "bash": command, "timeoutSec": timeout(event)]
        default:
            var h: [String: Any] = ["type": "command", "command": command, "timeout": timeout(event)]
            if kind == .codex { h["statusMessage"] = "Beiral" }
            return h
        }
    }

    /// Onde a entrada vai na lista do evento: dentro de um grupo ou solta.
    private static func entry(_ kind: AgentKind, event: String, script: String) -> [String: Any] {
        let h = handler(kind, event: event, script: script)
        switch format(kind) {
        case .grouped: return ["hooks": [h]]
        case .flat: return h
        case .named: return event == "PostToolUse" ? ["matcher": "*", "hooks": [h]] : h
        }
    }

    /// O dicionário evento → lista, onde quer que o formato o guarde.
    private static func eventMap(_ kind: AgentKind, _ root: [String: Any]) throws -> [String: Any] {
        guard let raw = root[format(kind) == .named ? "meunotch" : "hooks"] else { return [:] }
        guard let h = raw as? [String: Any] else { throw InstallError(errorDescription: String(localized: "The hooks field has an unexpected format. Nothing was changed.")) }
        return h
    }

    static func isInstalled(_ kind: AgentKind, config: String? = nil) -> Bool {
        guard let root = try? read(config ?? configPath(kind)), let hooks = try? eventMap(kind, root) else { return false }
        // O essencial para acompanhar; instalações antigas, sem os eventos novos, continuam valendo.
        return coreEvents(kind).allSatisfy { ev in (hooks[ev] as? [[String: Any]] ?? []).contains(where: containsOurs) }
    }

    /// Instalado, mas por uma versão anterior (o `Stop` desistia em 3 s e não dá para responder por ele).
    static func isOutdated(_ kind: AgentKind, config: String? = nil, script: String = AgentPaths.hookScript) -> Bool {
        guard isInstalled(kind, config: config), let root = try? read(config ?? configPath(kind)),
              let hooks = try? eventMap(kind, root) else { return false }
        let ev = kind == .cursor ? "stop" : "Stop"
        let want = command(kind, event: ev, script: script)
        if !(hooks[ev] as? [[String: Any]] ?? []).contains(where: { commands(in: $0).contains(want) }) { return true }
        return !extraEvents(kind).allSatisfy { ev in (hooks[ev] as? [[String: Any]] ?? []).contains(where: containsOurs) }
    }

    /// `config` e `script` só mudam nos testes, que nunca tocam nos arquivos reais.
    static func install(_ kind: AgentKind, config: String? = nil, script: String = AgentPaths.hookScript) throws {
        try writeScript(to: script)
        let path = config ?? configPath(kind)
        // Arquivo ausente vale como vazio; arquivo existente que não lê ou não é um objeto JSON aborta (nada é sobrescrito).
        var root = try read(path) ?? [:]
        var hooks = try eventMap(kind, root)
        for ev in events(kind) {
            var list = try groupList(hooks[ev], event: ev).compactMap(strip)
            list.append(entry(kind, event: ev, script: script))
            hooks[ev] = list
        }
        if format(kind) == .named { root["meunotch"] = hooks } else { root["hooks"] = hooks }
        if format(kind) == .flat, root["version"] == nil { root["version"] = 1 }
        try write(root, to: path, backup: !ownsFile(kind))
    }

    static func uninstall(_ kind: AgentKind, config: String? = nil) throws {
        let path = config ?? configPath(kind)
        guard var root = try read(path) else { return }
        var hooks = try eventMap(kind, root)
        for (ev, value) in hooks {
            // Eventos num formato que não conhecemos ficam intactos.
            guard let list = value as? [[String: Any]] else { continue }
            let groups = list.compactMap(strip)
            if groups.isEmpty { hooks[ev] = nil } else { hooks[ev] = groups }
        }
        let key = format(kind) == .named ? "meunotch" : "hooks"
        if hooks.isEmpty { root[key] = nil } else { root[key] = hooks }
        // O nosso arquivo, sem mais nada dentro, sai inteiro.
        if ownsFile(kind), root.keys.allSatisfy({ $0 == "version" }) {
            try FileManager.default.removeItem(atPath: path)
            return
        }
        try write(root, to: path, backup: !ownsFile(kind))
    }

    // MARK: JSON

    /// Os comandos de uma entrada, seja ela um grupo (`hooks`) ou o próprio comando (`command`/`bash`).
    private static func commands(in entry: [String: Any]) -> [String] {
        let list = entry["hooks"] as? [[String: Any]] ?? [entry]
        return list.compactMap { ($0["command"] ?? $0["bash"]) as? String }
    }

    private static func containsOurs(_ entry: [String: Any]) -> Bool { commands(in: entry).contains { c in markers.contains(where: c.contains) } }

    /// Tira os nossos comandos de uma entrada; devolve nil se ela ficou vazia.
    private static func strip(_ entry: [String: Any]) -> [String: Any]? {
        guard containsOurs(entry) else { return entry }
        guard let list = entry["hooks"] as? [[String: Any]] else { return nil }
        var g = entry
        let rest = list.filter { !containsOurs($0) }
        if rest.isEmpty { return nil }
        g["hooks"] = rest
        return g
    }

    struct InstallError: LocalizedError {
        let errorDescription: String?
    }

    /// nil = o arquivo não existe. Lança se existe mas não é um objeto JSON válido (para nunca sobrescrevê-lo).
    private static func read(_ path: String) throws -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        guard let data = FileManager.default.contents(atPath: path) else {
            throw InstallError(errorDescription: String(localized: "Couldn’t read \(path). Nothing was changed."))
        }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw InstallError(errorDescription: String(localized: "\(path) is not valid JSON (fix the file and try again). Nothing was changed."))
        }
        return obj
    }

    private static func groupList(_ raw: Any?, event: String) throws -> [[String: Any]] {
        guard let raw else { return [] }
        guard let list = raw as? [[String: Any]] else { throw InstallError(errorDescription: String(localized: "The \(event) hooks have an unexpected format. Nothing was changed.")) }
        return list
    }

    private static func write(_ root: [String: Any], to path: String, backup keep: Bool) throws {
        let fm = FileManager.default
        // Grava no destino do symlink; as cópias continuam ao lado do caminho do agente.
        let real = resolved(path)
        try fm.createDirectory(atPath: (real as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if keep, fm.fileExists(atPath: real) {
            // A primeira cópia (original de antes do Beiral) nunca é trocada; além dela, uma cópia por gravação.
            let backup = path + ".meunotch-backup"
            if !fm.fileExists(atPath: backup), (try? fm.copyItem(atPath: real, toPath: backup)) != nil {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup)
            }
            let stamp = Int(Date().timeIntervalSince1970)
            let stamped = path + ".meunotch-backup-\(stamp)"
            if (try? fm.copyItem(atPath: real, toPath: stamped)) != nil { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stamped) }
            let dir = (path as NSString).deletingLastPathComponent
            let prefix = ((path as NSString).lastPathComponent) + ".meunotch-backup-"
            let old = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasPrefix(prefix) }.sorted()
            for f in old.dropLast(5) { try? fm.removeItem(atPath: dir + "/" + f) }
        }
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: URL(fileURLWithPath: real), options: .atomic)
    }

    /// Segue o symlink (dotfiles), mesmo sem destino ainda: a gravação atômica trocaria o link por um arquivo comum.
    private static func resolved(_ path: String) -> String {
        var p = path
        for _ in 0..<8 {
            guard let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: p) else { break }
            p = dest.hasPrefix("/") ? dest : ((p as NSString).deletingLastPathComponent as NSString).appendingPathComponent(dest)
        }
        return p
    }

    /// O script é nosso (fica na pasta do app): uma versão nova do app o reescreve sem mexer nos hooks.
    static func refreshScript(at path: String = AgentPaths.hookScript) {
        if FileManager.default.fileExists(atPath: path) { try? writeScript(to: path) }
    }

    private static func writeScript(to path: String) throws {
        let script = """
        #!/bin/sh
        # Generated by Beiral. Passes the hook event on to the app (if it is open) and does nothing else.
        # Usage: agent-hook.sh <agent> [seconds to wait] [event]
        SOCK="$HOME/Library/Application Support/Beiral/agent.sock"
        out=""
        if [ -S "$SOCK" ]; then
            # Where the session runs: the first process above that is not a shell and has a terminal (the agent).
            tty=""; pid=""; p=$PPID; i=0
            while [ "${p:-0}" -gt 1 ] && [ $i -lt 6 ]; do
                read -r t pp name <<EOF
        $(/bin/ps -o tty=,ppid=,comm= -p "$p" 2>/dev/null)
        EOF
                case "$name" in
                    sh|bash|zsh|dash|-sh|-bash|-zsh|*/sh|*/bash|*/zsh|*/dash) ;;
                    *) case "$t" in ttys*) tty=$t; pid=$p; break ;; esac ;;
                esac
                p=$pp; i=$((i+1))
            done
            out=$(/usr/bin/curl -s --connect-timeout 1 --max-time "${2:-3}" --unix-socket "$SOCK" -X POST --data-binary @- \
                -H "X-Meunotch-Tty: $tty" -H "X-Meunotch-Pid: $pid" -H "X-Meunotch-Term: ${TERM_PROGRAM:-}" \
                -H "X-Meunotch-App: ${__CFBundleIdentifier:-}" -H "X-Meunotch-Tmux: ${TMUX:-}" -H "X-Meunotch-Pane: ${TMUX_PANE:-}" \
                "http://meunotch/hook/$1${3:+/$3}" 2>/dev/null)
        else
            cat >/dev/null
        fi
        # Where the agent demands JSON even with nothing to say.
        if [ -z "$out" ]; then
            case "$1:$3" in
                cursor:*|antigravity:*|codex:Stop|codex:SubagentStop) out='{}' ;;
            esac
        fi
        [ -z "$out" ] || printf '%s' "$out"
        exit 0

        """
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        chmod(path, 0o755)
    }
}

// MARK: Barra de status (limites do Claude)

/// Os limites de 5 h e de 7 dias do Claude só chegam à barra de status do Claude Code. O nosso script guarda essa
/// leitura num arquivo e chama a barra que você já tinha, repassando a mesma entrada.
extension HookInstaller {
    static var statuslineScript: String { AgentPaths.support + "/statusline.sh" }

    static func statuslineInstalled(config: String? = nil, script: String = statuslineScript) -> Bool {
        let root = (try? read(config ?? configPath(.claude))) ?? nil
        return ((root?["statusLine"] as? [String: Any])?["command"] as? String).map { isOurStatusline($0, script: script) } == true
    }

    /// Inclui o caminho de antes da troca de nome.
    private static func isOurStatusline(_ command: String, script: String) -> Bool {
        command.contains(script) || command.contains("/\(Rename.oldName)/statusline.sh")
    }

    static func installStatusline(config: String? = nil, script: String = statuslineScript) throws {
        let path = config ?? configPath(.claude)
        var root = try read(path) ?? [:]
        var line: [String: Any] = [:]
        if let raw = root["statusLine"] {
            guard let old = raw as? [String: Any], old["type"] as? String ?? "command" == "command" else {
                throw InstallError(errorDescription: String(localized: "Your status line has an unexpected format. Nothing was changed."))
            }
            line = old
        }
        try writeStatusline(to: script)
        let next = statuslineNext(script), original = statuslineOriginal(script)
        // Já é a nossa: não encadeia em si mesma nem perde a anterior.
        if (line["command"] as? String).map({ isOurStatusline($0, script: script) }) != true {
            let fm = FileManager.default
            if let command = line["command"] as? String, !command.isEmpty {
                try command.write(toFile: next, atomically: true, encoding: .utf8)
                try JSONSerialization.data(withJSONObject: line).write(to: URL(fileURLWithPath: original), options: .atomic)
            } else {
                try? fm.removeItem(atPath: next)
                try? fm.removeItem(atPath: original)
            }
        }
        line["type"] = "command"
        line["command"] = "\"\(script)\""
        root["statusLine"] = line
        try write(root, to: path, backup: true)
    }

    static func uninstallStatusline(config: String? = nil, script: String = statuslineScript) throws {
        let path = config ?? configPath(.claude)
        // Trocada por você depois de instalar: fica como está.
        guard statuslineInstalled(config: path, script: script), var root = try read(path) else { return }
        let original = FileManager.default.contents(atPath: statuslineOriginal(script))
        root["statusLine"] = original.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        try write(root, to: path, backup: true)
        // A leitura guardada sai junto: ela traz a entrada inteira da barra, com pastas e caminhos.
        let limits = (script as NSString).deletingLastPathComponent + "/claude-limits.json"
        for f in [statuslineNext(script), statuslineOriginal(script), limits] { try? FileManager.default.removeItem(atPath: f) }
    }

    static func refreshStatusline(at script: String = statuslineScript) {
        if FileManager.default.fileExists(atPath: script) { try? writeStatusline(to: script) }
    }

    private static func statuslineNext(_ script: String) -> String {
        (script as NSString).deletingLastPathComponent + "/statusline-next"
    }
    private static func statuslineOriginal(_ script: String) -> String {
        (script as NSString).deletingLastPathComponent + "/statusline-original.json"
    }

    private static func writeStatusline(to path: String) throws {
        let script = """
        #!/bin/sh
        # Generated by Beiral. Saves the usage limits Claude Code reports and calls your status line.
        input=$(cat)
        dir=$(dirname "$0")
        case $input in
            *'"rate_limits"'*)
                (umask 077; printf '%s' "$input" > "$dir/claude-limits.tmp.$$" && mv -f "$dir/claude-limits.tmp.$$" "$dir/claude-limits.json") 2>/dev/null ;;
        esac
        [ -f "$dir/statusline-next" ] && printf '%s' "$input" | /bin/sh -c "$(cat "$dir/statusline-next")"
        exit 0

        """
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        chmod(path, 0o755)
    }
}
