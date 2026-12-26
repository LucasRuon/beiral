import Foundation

/// O que o notch usa de um evento de hook, já traduzido para um vocabulário único (o do Claude Code).
/// Montado na fila do servidor: só textos curtos chegam à thread principal.
struct HookEvent: Sendable {
    let kind: AgentKind
    /// SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, PermissionRequest, Notification,
    /// Response (texto do agente), Stop, Cancelled, SessionEnd, SubagentStart, SubagentStop, TaskCreated.
    let name: String
    let sessionId: String
    let cwd: String
    let prompt: String
    let message: String
    /// Nome da ferramenta já no formato mostrado ("servidor · ferramenta" para MCP).
    let tool: String?
    let summary: String?
    let step: String?
    /// Última resposta do agente, quando o evento a traz (inteira, para copiar).
    let reply: String?
    /// O pedido de permissão inteiro (só em PermissionRequest).
    let detail: ApprovalDetail?
    /// Perguntas do `AskUserQuestion`, respondíveis pelo notch.
    let questions: [AgentQuestion]?
    /// Os argumentos como vieram: voltam ao agente junto com a resposta ou a aprovação do plano.
    let input: Data?
    /// Mudança na lista de passos (lista de tarefas ou plano).
    let steps: StepsChange?
    /// Evento vindo de dentro de um subagente.
    let agentId: String?
    let agentType: String?
    /// No Stop: quantos subagentes ainda rodam em segundo plano (nil = o agente não informa).
    let backgroundSubagents: Int?
    /// SessionStart depois de compactar o contexto: chega no meio do turno.
    let midTurn: Bool
    /// O registro que o agente grava da sessão (é dele que saem modelo, tokens e contexto).
    let transcript: String?
    /// Onde a sessão roda (terminal, painel do tmux ou app).
    let terminal: TerminalRef?
    /// Regra que o próprio agente sugeriu para "Permitir sempre" (só o Claude Code aceita).
    let always: PermissionRule?
    /// O pedido traz argumentos que não sabemos mostrar: o resumo seria só o nome da ferramenta.
    let opaque: Bool
    /// Aviso de que o agente está parado esperando você (permissão ou pergunta).
    let asks: Bool

    init?(_ req: HookRequest) {
        guard let kind = AgentKind(rawValue: req.agent),
              let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
              !Self.isForeign(obj, kind: kind) else { return nil }
        func str(_ keys: String...) -> String? {
            for k in keys { if let s = obj[k] as? String, !s.isEmpty { return s } }
            return nil
        }
        let roots = (obj["workspace_roots"] ?? obj["workspacePaths"]) as? [String]
        var tool = str("tool_name", "toolName")
        let rawInput = obj["tool_input"] ?? obj["toolInput"] ?? obj["toolArgs"]
        var input = rawInput as? [String: Any] ?? [:]
        var prompt = str("prompt") ?? ""
        var message = str("message") ?? ""
        var reply = str("last_assistant_message", "lastAssistantMessage")
        let name: String

        switch kind {
        case .claude, .codex:
            guard let n = str("hook_event_name") else { return nil }
            // O Esc dispara `Interrupt`, não `Stop`.
            name = n == "Interrupt" ? "Cancelled" : n
        case .copilot:
            guard let n = str("hook_event_name") else { return nil }
            // Os outros avisos (tarefa em segundo plano, shell) não pedem nada de você.
            if n == "Notification", !["permission_prompt", "elicitation_dialog"].contains(str("notification_type") ?? "") { return nil }
            name = n
            tool = tool.map(Self.claudeToolName)
            // O Copilot chama o arquivo de `path`, e os argumentos podem chegar como texto JSON.
            if let text = rawInput as? String {
                input = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
            }
            if let p = input["path"], input["file_path"] == nil { input["file_path"] = p; input["path"] = nil }
        case .grok:
            guard let n = str("hook_event_name"), obj["subagentType"] == nil else { return nil }
            switch n {
            case "Stop":
                // O Grok dispara um Stop a mais ao fechar a sessão.
                if let r = str("reason"), r != "end_turn" { return nil }
                name = n
            case "StopFailure", "StopCancelled": name = "Cancelled"
            case "Notification":
                if str("notificationType", "notification_type") != "permission_prompt" { return nil }
                name = n
            default: name = n
            }
            tool = tool.map(Self.claudeToolName)
        case .cursor:
            guard let n = str("hook_event_name") else { return nil }
            switch n {
            case "sessionStart": name = "SessionStart"
            case "sessionEnd": name = "SessionEnd"
            case "postToolUse", "postToolUseFailure": name = "PostToolUse"
            case "afterAgentThought": name = "PreToolUse"
            case "afterAgentResponse": name = "Response"; reply = str("text")
            case "stop": name = (str("status") ?? "completed") == "completed" ? "Stop" : "Cancelled"
            default: return nil
            }
            tool = tool.map(Self.claudeToolName)
        case .antigravity:
            // O nome do evento vem no endereço (o campo no corpo só existe nas versões novas).
            guard let n = req.event ?? str("hookEventName") else { return nil }
            let call = obj["toolCall"] as? [String: Any]
            switch n {
            case "SessionStart": name = "SessionStart"
            case "PreInvocation":
                // Roda antes de cada chamada ao modelo; só a primeira do turno é um pedido novo.
                if (obj["invocationNum"] as? Int ?? 0) == 0 { name = "UserPromptSubmit"; prompt = str("lastUserInput") ?? "" }
                else { name = "PreToolUse" }
            case "PostToolUse":
                name = "PostToolUse"
                tool = (call?["name"] as? String).map(Self.claudeToolName)
                input = Self.claudeInput(call?["args"] as? [String: Any] ?? [:])
            case "Stop":
                // Ainda há tarefas em segundo plano: continua trabalhando.
                if obj["fullyIdle"] as? Bool == false { return nil }
                let why = str("terminationReason") ?? ""
                name = why == "USER_CANCELED" || why == "ERROR" ? "Cancelled" : "Stop"
                message = str("error") ?? ""
            default: return nil
            }
        }

        self.kind = kind
        self.name = name
        sessionId = str("session_id", "sessionId", "conversation_id", "conversationId") ?? "unknown"
        cwd = str("cwd") ?? roots?.first ?? ""
        self.prompt = AgentText.clip(prompt, 4000)
        self.message = AgentText.clip(message, 120)
        self.tool = tool.map(AgentText.toolLabel)
        summary = tool.map { AgentText.summary(tool: $0, input: input) }
        step = tool.map { AgentText.step(tool: $0, input: input) }
        self.reply = reply.map { String($0.prefix(40_000)) }
        let hasInput = (rawInput as? [String: Any]).map { !$0.isEmpty } ?? (rawInput != nil)
        opaque = hasInput && tool.map { AgentText.summary(tool: $0, input: input) == $0 } == true
        asks = name == "Notification" && ["permission_prompt", "elicitation_dialog"].contains(str("notification_type", "notificationType") ?? "")
        always = kind == .claude && name == "PermissionRequest" ? PermissionRule(suggestions: obj["permission_suggestions"]) : nil
        if name == "PermissionRequest", let t = str("tool_name", "toolName").map({ kind == .copilot ? Self.claudeToolName($0) : $0 }) {
            questions = kind == .claude && t == "AskUserQuestion" ? AgentQuestion.parse(input) : nil
            detail = ApprovalDetail.make(tool: t, input: input, raw: rawInput as? String)
            let keepsInput = kind == .claude && (t == "AskUserQuestion" || t == "ExitPlanMode")
            self.input = keepsInput ? try? JSONSerialization.data(withJSONObject: input) : nil
        } else {
            questions = nil; detail = nil; self.input = nil
        }
        steps = StepsChange(kind: kind, event: name, tool: str("tool_name", "toolName"), input: input, body: obj)
        agentId = str("agent_id")
        agentType = str("agent_type")
        backgroundSubagents = (obj["background_tasks"] as? [[String: Any]]).map { $0.filter { $0["type"] as? String == "subagent" }.count }
        terminal = req.terminal
        // O registro do subagente é dele; o que vale é o da sessão.
        transcript = str("transcript_path", "transcriptPath")
        midTurn = name == "SessionStart" && str("source") == "compact"
    }

    /// Evento de um agente que leu os hooks de outro (o Cursor e o Grok leem os do Claude Code; o Grok, os do Cursor).
    /// Mostrar isso trocaria o nome da sessão, e responder por ali não funciona: fica de fora.
    static func isForeign(_ obj: [String: Any], kind: AgentKind) -> Bool {
        if kind != .cursor, obj["cursor_version"] != nil { return true }
        if kind != .grok, obj["workspaceRoot"] != nil, obj["hookEventName"] != nil { return true }
        return false
    }

    private static func claudeToolName(_ t: String) -> String {
        switch t {
        case "Shell", "run_terminal_command", "run_command": "Bash"
        case "bash": "Bash"
        case "read_file", "view_file", "view": "Read"
        case "write_to_file", "create": "Write"
        case "edit", "search_replace", "replace_file_content", "multi_replace_file_content": "Edit"
        case "grep", "grep_search": "Grep"
        case "list_dir", "find_by_name": "Glob"
        case "web_search", "search_web": "WebSearch"
        case "read_url_content", "web_fetch": "WebFetch"
        case "spawn_subagent", "task": "Task"
        case "glob": "Glob"
        default: t
        }
    }

    /// O Antigravity escreve os argumentos em PascalCase ("CommandLine", "TargetFile").
    private static func claudeInput(_ args: [String: Any]) -> [String: Any] {
        var out = args
        if let c = args["CommandLine"] { out["command"] = c }
        if let f = args["TargetFile"] ?? args["AbsolutePath"] { out["file_path"] = f }
        if let q = args["Query"] { out["pattern"] = q; out["query"] = q }
        if let u = args["Url"] { out["url"] = u }
        return out
    }
}

/// "Permitir sempre": as regras de liberação que o Claude Code sugeriu junto com o pedido, devolvidas como vieram.
struct PermissionRule: Sendable, Equatable {
    /// JSON da lista `updatedPermissions`.
    let updates: Data
    /// O que passa a ser liberado e onde ("Bash(npm test) neste projeto"). É o que você lê antes de clicar.
    let label: String

    init?(suggestions: Any?) {
        var keep: [[String: Any]] = [], parts: [String] = []
        for u in suggestions as? [[String: Any]] ?? [] {
            // Só liberações de regra: nunca troca o modo de permissão nem mexe nas pastas.
            guard u["type"] as? String == "addRules", u["behavior"] as? String == "allow",
                  let rules = u["rules"] as? [[String: Any]], !rules.isEmpty else { continue }
            let place: String
            switch u["destination"] as? String {
            case "session": place = String(localized: "in this session")
            case "localSettings", "projectSettings": place = String(localized: "in this project")
            case "userSettings": place = String(localized: "in all projects")
            default: continue
            }
            let texts = rules.compactMap { r -> String? in
                guard let t = r["toolName"] as? String else { return nil }
                return (r["ruleContent"] as? String).map { "\(t)(\($0))" } ?? t
            }
            guard texts.count == rules.count else { continue }
            keep.append(u)
            // O alcance vai junto de cada regra: uma pode valer só na sessão e outra em todos os projetos.
            parts.append("\(texts.joined(separator: ", ")) \(place)")
        }
        let label = parts.joined(separator: "; ")
        // Regra que não cabe na tela não é oferecida: não dá para liberar o que não se lê.
        guard !keep.isEmpty, label.count <= 160, let data = try? JSONSerialization.data(withJSONObject: keep) else { return nil }
        updates = data
        self.label = label
    }
}

/// O que cada agente espera ler na saída do hook.
enum HookReply {
    /// Decisão de um pedido de permissão. `always` só vale para o Claude Code.
    static func decision(_ kind: AgentKind, allow: Bool, message: String? = nil, always: PermissionRule? = nil,
                         input: Data? = nil, answers: [String: String]? = nil) -> Data {
        var d: [String: Any] = ["behavior": allow ? "allow" : "deny"]
        if !allow { d["message"] = message?.isEmpty == false ? message! : String(localized: "Denied by the user in Beiral.") }
        if allow, kind == .claude, let always, let updates = try? JSONSerialization.jsonObject(with: always.updates) {
            d["updatedPermissions"] = updates
        }
        // Perguntas e plano só valem com os argumentos de volta (é o que o Claude Code documenta).
        if allow, kind == .claude, let input, var args = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] {
            if let answers { args["answers"] = answers }
            d["updatedInput"] = args
        }
        let out: [String: Any] = kind == .copilot ? d : ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": d]]
        return json(out)
    }

    /// Resposta de um Stop que manda o agente continuar com o seu texto.
    static func followUp(_ kind: AgentKind, text: String) -> Data {
        switch kind {
        case .cursor: json(["followup_message": text])
        case .antigravity: json(["decision": "continue", "reason": text])
        default: json(["decision": "block", "reason": text])
        }
    }

    private static func json(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data() }
}

/// Textos dos passos e dos pedidos dos agentes.
enum AgentText {
    static func toolLabel(_ tool: String) -> String {
        if tool.hasPrefix("mcp__") {
            let parts = tool.dropFirst(5).components(separatedBy: "__")
            return parts.count > 1 ? "\(parts[0]) · \(parts[1])" : tool
        }
        return tool == "apply_patch" ? "apply_patch" : tool
    }

    static func summary(tool: String, input: [String: Any]) -> String {
        func str(_ k: String) -> String? { (input[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        // Caminho completo (com ~): "Write .zshrc" não pode parecer igual para proj/.zshrc e ~/.zshrc.
        func file(_ p: String?) -> String? { p.map { line(($0 as NSString).abbreviatingWithTildeInPath, 300) } }
        switch tool {
        case "Bash", "shell", "local_shell", "exec_command":
            // Vai na frente para nunca ser cortado: o mesmo comando fora do sandbox é outro pedido.
            let sandbox = input["dangerouslyDisableSandbox"] as? Bool == true ? String(localized: "NO SANDBOX: ") : ""
            if let c = str("command") { return sandbox + line(c, 600) }
            if let arr = input["command"] as? [String] { return sandbox + line(arr.joined(separator: " "), 600) }
            return tool
        case "Read", "Write", "Edit", "MultiEdit", "NotebookEdit": return file(str("file_path") ?? str("notebook_path")) ?? tool
        case "Grep", "Glob":
            let place = str("path").map { ($0 as NSString).abbreviatingWithTildeInPath }
            let text = [str("pattern"), place.map { String(localized: "in \($0)") }].compactMap { $0 }.joined(separator: " ")
            return text.isEmpty ? tool : line(text, 300)
        case "WebFetch": return line(str("url") ?? tool, 160)
        case "WebSearch": return line(str("query") ?? tool, 120)
        case "Task", "Agent": return line(str("description") ?? tool, 120)
        case "apply_patch":
            // Os arquivos vão na frente (aparecem mesmo num patch cortado); sem o texto do patch não há o que ler.
            guard let patch = str("command") ?? str("input") ?? str("patch")
                    ?? (input["command"] as? [String])?.joined(separator: "\n") else { return tool }
            let marks = ["*** Add File: ", "*** Update File: ", "*** Delete File: ", "*** Move to: "]
            let files = patch.components(separatedBy: .newlines).compactMap { l -> String? in
                marks.first { l.hasPrefix($0) }.map { String(l.dropFirst($0.count)) }
            }
            return line((files.isEmpty ? "" : files.joined(separator: ", ") + " — ") + patch, 600)
        default:
            // Todos os campos: mostrar só um esconderia o resto do pedido. Sem nenhum texto, não há o que ler.
            guard input.values.contains(where: { ($0 as? String)?.isEmpty == false }) else { return tool }
            let fields = input.keys.sorted().map { key -> String in
                if let text = input[key] as? String { return "\(key)=\(text)" }
                let json = try? JSONSerialization.data(withJSONObject: input[key]!, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
                return "\(key)=\(json.map { String(decoding: $0, as: UTF8.self) } ?? "?")"
            }
            return line(fields.joined(separator: " · "), 600)
        }
    }

    /// O texto numa linha só e cortado com "…" em `n`. O corte é decidido pelo original: espaços no ponto do
    /// corte não podem esconder o que vem depois.
    static func line(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let f = flat(String(t.prefix(n)))
        return t.count > n || f.count > n ? String(f.prefix(n - 1)) + "…" : f
    }

    /// Quebras de linha viram "⏎" e os demais controles (inclusive os que invertem a direção do texto) ficam visíveis.
    static func flat(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        var afterCR = false
        for u in s.unicodeScalars {
            defer { afterCR = u == "\r" }
            if u == "\n", afterCR { continue }
            switch u.value {
            case 0x0A...0x0D, 0x85, 0x2028, 0x2029: out.append(contentsOf: " ⏎ ".unicodeScalars)
            case 0x09: out.append(" ")
            case 0x00...0x1F, 0x7F...0x9F, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: out.append("\u{FFFD}")
            default: out.append(u)
            }
        }
        return String(out)
    }

    static func step(tool: String, input: [String: Any]) -> String {
        let s = summary(tool: tool, input: input)
        switch tool {
        case "Bash", "shell", "local_shell", "exec_command": return String(localized: "Running \(clip(s, 60))")
        case "Read": return String(localized: "Reading \(s)")
        case "Write": return String(localized: "Writing \(s)")
        case "Edit", "MultiEdit", "NotebookEdit": return String(localized: "Editing \(s)")
        case "apply_patch": return String(localized: "Editing files")
        case "AskUserQuestion": return String(localized: "Asking")
        case "ExitPlanMode": return String(localized: "Presenting the plan")
        case "TodoWrite", "TaskCreate", "TaskUpdate", "update_plan": return String(localized: "Updating the steps")
        case "Grep", "Glob": return String(localized: "Searching \(clip(s, 50))")
        case "WebFetch", "WebSearch": return String(localized: "Searching the web")
        case "Task", "Agent": return String(localized: "Subagent: \(clip(s, 50))")
        default: return toolLabel(tool)
        }
    }

    static func clip(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > n ? String(t.prefix(n - 1)) + "…" : t
    }
}
