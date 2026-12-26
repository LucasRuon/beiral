import AppKit
import SwiftUI

enum AgentState: Equatable {
    case idle, working, waiting, done
    var title: String {
        switch self {
        case .idle: String(localized: "Stopped")
        case .working: String(localized: "Working")
        case .waiting: String(localized: "Waiting for you")
        case .done: String(localized: "Completed")
        }
    }
}

struct AgentSession: Identifiable, Equatable {
    var id: String { "\(kind.rawValue):\(sessionId)" }
    let kind: AgentKind
    let sessionId: String
    var cwd: String
    var state: AgentState = .idle
    /// Current step ("Reading Package.swift").
    var step: String? { didSet { isStepDone = false } }
    /// The step on screen is the "done" label of a finished turn: the next tool call restarts it.
    private(set) var isStepDone = false
    var prompt: String?
    var note: String?
    var toolCount = 0
    /// Última resposta do agente, quando o hook a traz.
    var lastReply: String?
    var steps: [AgentStep] = []
    var subagents: [AgentSubagent] = []
    var transcript: String?
    /// Modelo, tokens e contexto, quando o registro já foi lido.
    var stats: SessionStats?
    /// Onde a sessão roda, quando o hook informou.
    var terminal: TerminalRef?
    /// O agente confirmou que está parado no prompt. "Parado" sozinho não basta: pode ser o
    /// palpite de 15 min sem sinal, ou uma negação com o agente ainda gerando.
    var atPrompt = false
    var workingSince: Date?
    var lastEvent = Date()
    let started = Date()

    /// O que vai para "Concluídas"; nil se a sessão não chegou a fazer nada.
    var finished: FinishedSession? {
        guard prompt != nil || stats?.tokens ?? 0 > 0 || toolCount > 0 else { return nil }
        return FinishedSession(id: id, kind: kind.rawValue, project: project, stats: stats, started: started, ended: lastEvent)
    }

    var project: String {
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty || cwd == "/" ? String(localized: "Session") : name
    }
}

/// Um pedido de permissão esperando o seu clique.
struct AgentApproval: Identifiable {
    let id = UUID()
    let sessionKey: String
    let kind: AgentKind
    let project: String
    let tool: String
    /// O que o agente quer fazer, em uma linha ("npm install", "Package.swift").
    let summary: String
    let received = Date()
    var always: PermissionRule? = nil
    var opaque = false
    var detail = ApprovalDetail()
    var questions: [AgentQuestion]? = nil
    var input: Data? = nil
    var subagent: String? = nil
    fileprivate let responder: HookResponder

    var isPlan: Bool { tool == "ExitPlanMode" }
    var isQuestion: Bool { questions != nil }

    var title: String {
        if isQuestion { return String(localized: "\(kind.title) is asking") }
        if isPlan { return String(localized: "\(kind.title) presented a plan") }
        return String(localized: "\(kind.title) wants to use \(tool)")
    }
    /// Dá para permitir direto do cartão fechado: o que ele mostra é o pedido inteiro.
    var cardAllows: Bool { !Preferences.agentPrivacy && fitsCard && !unreadable && detail.fitsSummary && !truncated && !opaque }
    /// O cartão do notch fechado mostra 2 linhas. Se o texto não cabe, não dá para aprovar às cegas por ali.
    var fitsCard: Bool { Self.fitsCard(summary) }
    /// Mede o texto como o cartão o desenha (monoespaçada de 11 pt, 2 linhas, na largura mínima). Quebra de linha
    /// nunca cabe: empurraria o resto para fora da vista.
    static func fitsCard(_ summary: String) -> Bool {
        guard summary.count <= 80, !summary.contains("⏎"), !summary.contains(where: \.isNewline) else { return false }
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let box = (summary as NSString).boundingRect(with: NSSize(width: 340, height: CGFloat.greatestFiniteMagnitude),
                                                     options: .usesLineFragmentOrigin, attributes: [.font: font])
        return box.height <= 2 * NSLayoutManager().defaultLineHeight(for: font) + 1
    }
    /// Os botões só valem depois deste tempo: um pedido que troca sob o mouse não leva o clique do anterior.
    static let armDelay: Duration = .milliseconds(600)
    /// O resumo foi cortado ("…"): o que você vê não é o pedido inteiro, então não dá para permitir por aqui.
    var truncated: Bool { summary.hasSuffix("…") }
    /// Só dá para permitir o que se lê: o pedido aberto mostra tudo, menos quando passa do limite
    /// ou quando não sobrou nada para mostrar.
    var unreadable: Bool { !detail.complete || (opaque && detail.lines.isEmpty) }
}

/// Uma sessão que terminou e ficou esperando um instante pela sua resposta (o hook `Stop` segue aberto).
struct AgentReplyWindow: Identifiable {
    let id = UUID()
    let sessionKey: String
    let kind: AgentKind
    var deadline: Date
    /// O prazo escolhido nos Ajustes, para voltar a ele se você apagar o texto.
    let chosen: Date
    /// O que você já escreveu: não se perde se o notch fechar.
    var draft = ""
    /// Enquanto você escreve o prazo estica, até o limite do hook.
    let limit: Date
    fileprivate let responder: HookResponder
}

/// O que aconteceu com um texto mandado para o terminal da sessão.
enum AgentSend: Equatable {
    case sending
    /// O agente confirmou que recebeu.
    case sent
    /// Digitado num agente que não avisa o recebimento.
    case typed
    case failed(String)
}

/// Estado dos agentes de IA: sessões vindas dos hooks, aprovações pendentes e respostas a sessões concluídas.
@MainActor
final class AgentStore: ObservableObject {
    static let shared = AgentStore()

    @Published private(set) var sessions: [AgentSession] = []
    @Published private(set) var approvals: [AgentApproval] = []
    @Published private(set) var replies: [String: AgentReplyWindow] = [:]
    @Published private(set) var sends: [String: AgentSend] = [:]
    /// Rascunhos por sessão: não se perdem se o notch fechar.
    var terminalDrafts: [String: String] = [:]
    /// O começo do texto enviado, para reconhecer o aviso do agente.
    private var awaiting: [String: (id: UUID, start: String)] = [:]
    /// Maior espera que o comando do `Stop` aguenta (ver `HookInstaller`).
    static let replyLimit: TimeInterval = 300

    private var server: HookServer?
    private var pruner: Timer?
    private var defaultsObserver: Any?
    private var kvo: NSKeyValueObservation?

    static var socketPath: String { AgentPaths.socket }
    var isServing: Bool { server?.isRunning ?? false }

    private init() {}

    func start() {
        if defaultsObserver == nil {
            defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.preferencesChanged() }
            }
        }
        // KVO também pega mudanças feitas por fora do processo (`defaults write`).
        kvo = UserDefaults.standard.observe(\.agents, options: []) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.preferencesChanged() } }
        }
        HookInstaller.refreshScript()
        HookInstaller.refreshStatusline()
        preferencesChanged()
    }

    private func preferencesChanged() {
        if Preferences.agentsEnabled {
            if pruner == nil {
                pruner = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
                    MainActor.assumeIsolated { AgentStore.shared.prune() }
                }
            }
            startServerIfNeeded()
            dropDisallowed()
            refreshActivity()
        } else if server != nil || pruner != nil {
            // Desligar remove o agente e o anel do notch na hora e para de seguir as sessões.
            server?.stop(); server = nil
            pruner?.invalidate(); pruner = nil
            for a in approvals { a.responder.send() }
            approvals = []
            closeAllReplies()
            for s in sessions { forgetStats(s.id) }
            sessions = []
            sends = [:]; awaiting = [:]; terminalDrafts = [:]
            refreshActivity()
        }
    }

    /// Uma opção específica desligada solta na hora o que estava preso por ela.
    private func dropDisallowed() {
        for (key, w) in replies where Preferences.agentReplyWindow == 0 || !Preferences.agentEnabled(w.kind) { closeReply(key) }
        for a in approvals where !canApprove(a.kind) || !Preferences.agentEnabled(a.kind) {
            a.responder.send()
            withdraw(a.id)
        }
        if sessions.contains(where: { !Preferences.agentEnabled($0.kind) }) {
            for s in sessions where !Preferences.agentEnabled(s.kind) { forgetStats(s.id) }
            sessions.removeAll { !Preferences.agentEnabled($0.kind) }
        }
    }

    private func canApprove(_ kind: AgentKind) -> Bool {
        Preferences.agentApprovals && kind.supportsApprovals && (kind != .copilot || Preferences.agentCopilotApprovals)
    }

    /// Só guarda o servidor se o socket subiu (falhou? tenta de novo no próximo ciclo do timer de 30 s).
    private var lastServerAttempt = Date.distantPast
    private func startServerIfNeeded() {
        guard server == nil, Date().timeIntervalSince(lastServerAttempt) > 5 else { return }
        lastServerAttempt = Date()
        let s = HookServer(path: Self.socketPath) { req, responder in
            // O JSON é lido aqui, na fila do servidor: um PostToolUse pode trazer megabytes de saída da ferramenta.
            let event = HookEvent(req)
            DispatchQueue.main.async { MainActor.assumeIsolated { AgentStore.shared.receive(event, responder) } }
        }
        if s.start() { server = s } else { NSLog("Beiral: couldn’t open the agents socket (%@)", Self.socketPath) }
    }

    // MARK: Eventos

    func receive(_ event: HookEvent?, _ responder: HookResponder) {
        guard Preferences.agentsEnabled, let event, Preferences.agentEnabled(event.kind) else {
            responder.send(); return
        }
        let kind = event.kind
        let key = "\(kind.rawValue):\(event.sessionId)"
        var s = sessions.first { $0.id == key } ?? AgentSession(kind: kind, sessionId: event.sessionId, cwd: event.cwd)
        // Um sinal de que a sessão seguiu por outro caminho encerra a espera pela resposta.
        // (Avisos e o texto da resposta podem chegar junto do próprio fim do turno.)
        // Um subagente em segundo plano continuar não é a sessão seguir: a resposta ainda pode ser dada.
        if !["SessionStart", "Notification", "Response", "SubagentStart", "SubagentStop", "TaskCreated"].contains(event.name),
           event.agentId == nil { closeReply(key) }
        if !event.cwd.isEmpty { s.cwd = event.cwd }
        s.lastEvent = Date()
        if let terminal = event.terminal { s.terminal = terminal }
        if let change = event.steps { s.steps = change.apply(to: s.steps) }
        if let path = event.transcript, TranscriptReader.supports(kind, path: path) { s.transcript = path }
        // Voltou a dar sinal: não está mais concluída.
        if event.name != "SessionEnd" { SessionArchive.shared.remove(key) }
        readStats(s, now: ["Stop", "Cancelled", "SessionEnd", "SessionStart"].contains(event.name))
        // Qualquer sinal de atividade tira do prompt; só o começo e o fim de um turno põem.
        switch event.name {
        case "SessionStart": s.atPrompt = !event.midTurn
        case "Stop", "Cancelled": s.atPrompt = true
        case "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "SubagentStart": s.atPrompt = false
        case "Notification": if event.asks { s.atPrompt = false }
        default: break
        }

        // Ferramentas de um subagente mexem na linha dele, não no passo principal.
        if let id = event.agentId, ["PreToolUse", "PostToolUse", "SubagentStart", "SubagentStop"].contains(event.name) {
            if event.name == "SubagentStop" {
                s.subagents.removeAll { $0.id == id }
            } else {
                if let i = s.subagents.firstIndex(where: { $0.id == id }) {
                    if let step = event.step { s.subagents[i].step = step }
                } else {
                    s.subagents.append(AgentSubagent(id: id, type: event.agentType ?? String(localized: "Subagent"), step: event.step))
                }
                if s.state != .waiting { s.state = .working }
                if s.workingSince == nil { s.workingSince = Date() }
            }
            upsert(s)
            responder.send()
            refreshActivity()
            return
        }

        switch event.name {
        case "SessionStart":
            if !event.midTurn { s.state = .idle; s.step = nil }
        case "UserPromptSubmit":
            s.state = .working; s.workingSince = Date(); s.toolCount = 0
            s.lastReply = nil
            // O fim de uma tarefa em segundo plano chega como um pedido interno: o seu continua na tela.
            if !event.prompt.hasPrefix("<task-notification>") { s.prompt = AgentText.clip(event.prompt, 140) }
            s.step = String(localized: "Thinking"); s.note = nil
            // Uma lista toda concluída é do pedido anterior.
            if s.steps.allSatisfy({ $0.status == .done }) { s.steps = [] }
            if awaiting[key] == nil { sends[key] = nil }
            confirmSend(key, prompt: event.prompt)
            dropApprovals(for: key)
        case "PreToolUse":
            s.state = .working
            if s.workingSince == nil { s.workingSince = Date() }
            s.toolStarted(event.step)
            s.note = nil
        case "PostToolUse":
            // Não descarta aprovações: com ferramentas em paralelo, o fim de uma não responde pela outra.
            // Se você aprovar no terminal, o hook morre e a conexão caindo já tira o cartão (whenClosed).
            s.state = .working; s.toolCount += 1
            if s.workingSince == nil { s.workingSince = Date() }
            if let step = event.step { s.step = step }
        case "PermissionRequest":
            guard let tool = event.tool, let summary = event.summary else { responder.send(); return }
            handlePermission(session: &s, tool: tool, summary: summary, event: event, responder: responder)
            upsert(s); refreshActivity()
            return
        case "Notification":
            s.note = event.message
            // Um pedido respondido no terminal também para o trabalho. O que já está no cartão não muda nada.
            if event.asks, !approvals.contains(where: { $0.sessionKey == key }) {
                if s.state != .waiting { announceAttention(s) }
                s.state = .waiting; s.step = event.message.isEmpty ? String(localized: "Waiting for you in the terminal") : event.message
            } else {
                s.state = s.state.afterNotice
            }
        case "Response":
            s.lastReply = event.reply
        case "Stop":
            // Com subagentes em segundo plano, o agente volta sozinho quando eles terminarem.
            if event.backgroundSubagents == 0 { s.subagents = [] }
            if !s.subagents.isEmpty, event.backgroundSubagents != nil {
                s.state = .working
                s.step = s.subagents.count == 1 ? String(localized: "Waiting for the subagent") : String(localized: "Waiting for \(s.subagents.count) subagents")
                if let r = event.reply { s.lastReply = r }
                break
            }
            // O Antigravity e o Cursor podem repetir o fim do turno; o aviso sai uma vez só.
            let first = s.state != .done
            s.finishTurn(); s.workingSince = nil
            if let r = event.reply { s.lastReply = r }
            dropApprovals(for: key)
            let held = openReply(for: s, responder: responder)
            upsert(s)
            if first || held { announceDone(s, waitingReply: held) }
            if !held { responder.send() }
            refreshActivity()
            return
        case "Cancelled":
            s.state = .idle; s.step = String(localized: "Interrupted"); s.workingSince = nil; s.subagents = []
            dropApprovals(for: key)
        case "SessionEnd":
            dropApprovals(for: key)
            if let done = sessions.first(where: { $0.id == key })?.finished { SessionArchive.shared.add(done) }
            sessions.removeAll { $0.id == key }
            forgetStats(key)
            sends[key] = nil; awaiting[key] = nil; terminalDrafts[key] = nil
            responder.send(); refreshActivity()
            return
        default:
            break
        }
        upsert(s)
        responder.send()
        refreshActivity()
    }

    private func handlePermission(session s: inout AgentSession, tool: String, summary: String, event: HookEvent, responder: HookResponder) {
        // O Copilot chama este hook antes de toda ferramenta que não é leitura, mesmo as que você já liberou:
        // só vale para quem ligou a opção.
        guard canApprove(s.kind) else { responder.send(); return }
        // Uma pergunta que não sabemos ler fica para o terminal: "Permitir" a soltaria sem resposta.
        if tool == "AskUserQuestion", event.questions == nil {
            responder.send()
            s.state = .waiting; s.step = String(localized: "Asking in the terminal")
            return
        }
        // Nenhuma tela pode mostrar o cartão (app em tela cheia): ele não apareceria e o hook ficaria
        // preso até 10 min. Sem decisão, o agente cai no prompt do próprio terminal.
        if let m = NotchManager.current, !m.canShow(.approvals) { responder.send(); return }
        // Com a tela bloqueada é o mesmo: ninguém veria o cartão.
        if LockScreenService.shared.isLocked { responder.send(); return }
        s.state = .waiting
        s.step = event.questions != nil ? String(localized: "Asking") : tool == "ExitPlanMode" ? String(localized: "Waiting for you to approve the plan") : String(localized: "Asking for permission")
        // A pergunta diz o que é; o resumo genérico seria o JSON das opções.
        let shown = event.questions?.first.map { AgentText.line($0.question, 160) }
            ?? (tool == "ExitPlanMode" ? String(localized: "Open the plan to read and decide.") : summary)
        let approval = AgentApproval(sessionKey: s.id, kind: s.kind, project: s.project, tool: tool,
                                     summary: shown, always: event.questions == nil && tool != "ExitPlanMode" ? event.always : nil,
                                     opaque: event.opaque, detail: event.detail ?? ApprovalDetail(), questions: event.questions,
                                     input: event.input, subagent: event.agentType, responder: responder)
        approvals.append(approval)
        playSound()
        let id = approval.id
        responder.whenClosed { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.withdraw(id) } }
        }
    }

    /// O notch sumiu (tela cheia): quem esperava um cartão invisível é respondido vazio e usa o terminal.
    func dropApprovalsWithoutNotch() {
        guard !approvals.isEmpty else { return }
        for a in approvals { a.responder.send() }
        approvals = []
        for i in sessions.indices where sessions[i].state == .waiting { sessions[i].state = .working }
        refreshActivity()
    }

    /// O cliente desistiu (respondido no terminal): tira o cartão sem responder.
    private func withdraw(_ id: UUID) {
        guard let a = approvals.first(where: { $0.id == id }) else { return }
        approvals.removeAll { $0.id == id }
        if let i = sessions.firstIndex(where: { $0.id == a.sessionKey }), sessions[i].state == .waiting,
           !approvals.contains(where: { $0.sessionKey == a.sessionKey }) {
            sessions[i].state = .working
            sessions[i].step = String(localized: "Working")
        }
        refreshActivity()
    }

    private func dropApprovals(for key: String) {
        let gone = approvals.filter { $0.sessionKey == key }
        guard !gone.isEmpty else { return }
        for a in gone { a.responder.send() }
        approvals.removeAll { $0.sessionKey == key }
    }

    // MARK: Respostas do usuário

    func allow(_ a: AgentApproval) { answer(a, allow: true, message: nil) }

    /// Libera e guarda a regra que o próprio agente sugeriu.
    func allowAlways(_ a: AgentApproval) { answer(a, allow: true, message: nil, always: a.always) }

    /// Nega; com `message`, ela vai para o agente como motivo (é assim que se "responde" a ele).
    func deny(_ a: AgentApproval, message: String? = nil) { answer(a, allow: false, message: message) }

    /// Responde as perguntas do agente: a ferramenta roda com as respostas, sem abrir o diálogo no terminal.
    func answerQuestions(_ a: AgentApproval, answers: [String: String]) {
        guard a.input != nil else { return }
        answer(a, allow: true, message: nil, answers: answers)
    }

    /// Solta o pedido sem decidir: o diálogo do próprio terminal continua valendo.
    func leaveToTerminal(_ a: AgentApproval) {
        a.responder.send()
        withdraw(a.id)
        if let s = sessions.first(where: { $0.id == a.sessionKey }) { reveal(s) }
    }

    private func answer(_ a: AgentApproval, allow: Bool, message: String?, always: PermissionRule? = nil,
                        answers: [String: String]? = nil) {
        a.responder.send(HookReply.decision(a.kind, allow: allow, message: message, always: always,
                                            input: a.input, answers: answers))
        approvals.removeAll { $0.id == a.id }
        if let i = sessions.firstIndex(where: { $0.id == a.sessionKey }), !approvals.contains(where: { $0.sessionKey == a.sessionKey }) {
            sessions[i].state = allow ? .working : .idle
            sessions[i].step = allow ? String(localized: "Working") : String(localized: "denied.masculine", defaultValue: "Denied")
        }
        refreshActivity()
    }

    // MARK: Responder a uma sessão que terminou

    /// Segura o `Stop` pelo tempo escolhido em Ajustes. false = responder já, o agente termina como sempre.
    private func openReply(for s: AgentSession, responder: HookResponder) -> Bool {
        let seconds = TimeInterval(Preferences.agentReplyWindow)
        // Em tela cheia o notch só aparece enquanto dura o aviso: segurar só atrasaria o terminal.
        guard seconds > 0, NotchManager.current?.hasWindowedNotch != false else { return false }
        let now = Date()
        let end = now.addingTimeInterval(min(seconds, Self.replyLimit))
        let w = AgentReplyWindow(sessionKey: s.id, kind: s.kind, deadline: end, chosen: end,
                                 limit: now.addingTimeInterval(Self.replyLimit), responder: responder)
        replies[s.id] = w
        let key = s.id, id = w.id
        responder.whenClosed { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                if self?.replies[key]?.id == id { self?.replies[key] = nil }
            } }
        }
        scheduleExpiry(key, id)
        return true
    }

    private func scheduleExpiry(_ key: String, _ id: UUID) {
        guard let w = replies[key], w.id == id else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + max(w.deadline.timeIntervalSinceNow, 0)) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let now = self.replies[key], now.id == id else { return }
                if now.deadline.timeIntervalSinceNow > 0.1 { self.scheduleExpiry(key, id) } else { self.closeReply(key) }
            }
        }
    }

    /// Escrevendo, o prazo não acaba no meio da frase; com o campo vazio de novo, volta o escolhido.
    func setDraft(_ key: String, _ text: String) {
        guard let w = replies[key], w.draft != text else { return }
        replies[key]?.draft = text
        replies[key]?.deadline = text.isEmpty ? w.chosen : w.limit
        // O prazo encurtou: o relógio antigo só acordaria no limite.
        if text.isEmpty { scheduleExpiry(key, w.id) }
    }

    func closeAllReplies() {
        for key in Array(replies.keys) { closeReply(key) }
    }

    /// Solta o hook sem resposta: o agente termina.
    func closeReply(_ key: String) {
        replies[key]?.responder.send()
        replies[key] = nil
    }

    func sendReply(_ key: String, text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let w = replies[key] else { return }
        w.responder.send(HookReply.followUp(w.kind, text: t))
        replies[key] = nil
        if let i = sessions.firstIndex(where: { $0.id == key }) {
            sessions[i].state = .working; sessions[i].workingSince = Date(); sessions[i].lastEvent = Date()
            sessions[i].step = String(localized: "Continuing with your reply"); sessions[i].prompt = AgentText.clip(t, 140)
        }
        LiveActivityService.shared.remove("agent-done-\(key)")
        refreshActivity()
    }

    // MARK: Escrever no terminal da sessão

    /// Só com o agente parado no prompt: trabalhando ou com um diálogo aberto, o Enter responderia outra coisa.
    func canType(_ s: AgentSession) -> Bool {
        s.terminal != nil && s.atPrompt && (s.state == .done || s.state == .idle) && replies[s.id] == nil
            && !approvals.contains { $0.sessionKey == s.id }
    }

    func typeInTerminal(_ key: String, text: String) {
        let line = TerminalSender.clean(text)
        guard !line.isEmpty, sends[key] != .sending, let s = sessions.first(where: { $0.id == key }),
              canType(s), let ref = s.terminal else { return }
        let id = UUID()
        awaiting[key] = (id, Self.matchable(line))
        sends[key] = .sending
        // Fora da thread principal: o AppleScript e o tmux esperam entre o texto e o Enter.
        TerminalSender.queue.async {
            let outcome = TerminalSender.send(line, to: ref)
            DispatchQueue.main.async { MainActor.assumeIsolated { AgentStore.shared.typed(key, id, outcome, line, ref, s.cwd) } }
        }
    }

    private func typed(_ key: String, _ id: UUID, _ outcome: TerminalSender.Outcome, _ text: String, _ ref: TerminalRef, _ cwd: String) {
        // Já confirmado pelo aviso do agente, ou um envio mais novo tomou o lugar.
        guard awaiting[key]?.id == id else { return }
        switch outcome {
        case .typed:
            terminalDrafts[key] = nil
            // O Cursor não tem hook de envio de pedido: não há o que esperar.
            if sessions.first(where: { $0.id == key })?.kind == .cursor {
                awaiting[key] = nil
                sends[key] = .typed
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.awaiting[key]?.id == id else { return }
                    self.awaiting[key] = nil
                    self.sends[key] = .failed(String(localized: "Typed, but the agent didn’t confirm: check the terminal."))
                }
            }
        case .unavailable, .denied:
            awaiting[key] = nil
            copy(text)
            TerminalSender.reveal(ref, cwd: cwd)
            sends[key] = .failed(outcome == .denied
                                 ? String(localized: "No Automation permission for the terminal. The reply was copied: paste it in the session.")
                                 : String(localized: "This session can’t be typed into from here. The reply was copied: paste it there."))
        }
    }

    private func confirmSend(_ key: String, prompt: String) {
        guard let a = awaiting[key], Self.matchable(prompt).contains(a.start) else { return }
        awaiting[key] = nil
        terminalDrafts[key] = nil
        sends[key] = .sent
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            MainActor.assumeIsolated { if self?.sends[key] == .sent { self?.sends[key] = nil } }
        }
    }

    private static func matchable(_ s: String) -> String {
        String(s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ").prefix(40))
    }

    func reveal(_ s: AgentSession) {
        guard let ref = s.terminal else { return }
        TerminalSender.reveal(ref, cwd: s.cwd)
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearForOwnWrite()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Sessões

    private func upsert(_ s: AgentSession) {
        if let i = sessions.firstIndex(where: { $0.id == s.id }) { sessions[i] = s } else { sessions.append(s) }
    }

    /// Sessões paradas somem depois de um tempo; "trabalhando" sem sinal por 15 min vira parada (processo morto).
    private func prune() {
        if Preferences.agentsEnabled { startServerIfNeeded() }   // nova tentativa se o socket não subiu
        let now = Date()
        var changed = false
        for i in sessions.indices where sessions[i].state == .working && now.timeIntervalSince(sessions[i].lastEvent) > 900 {
            sessions[i].state = .idle; sessions[i].workingSince = nil; changed = true
        }
        let before = sessions.count
        let gone = sessions.filter { s in s.expired(now: now, hasApproval: approvals.contains { $0.sessionKey == s.id }) }
        for s in gone {
            if let done = s.finished { SessionArchive.shared.add(done) }
            forgetStats(s.id)
        }
        sessions.removeAll { s in gone.contains { $0.id == s.id } }
        for key in sends.keys where !sessions.contains(where: { $0.id == key }) { sends[key] = nil; awaiting[key] = nil; terminalDrafts[key] = nil }
        if changed || before != sessions.count { refreshActivity() }
    }

    /// Lê o que chegou no registro da sessão. Entre um fim de turno e outro, no máximo a cada 3 s.
    private var lastRead: [String: Date] = [:]
    private func readStats(_ s: AgentSession, now: Bool) {
        guard let path = s.transcript, now || Date().timeIntervalSince(lastRead[s.id] ?? .distantPast) >= 3 else { return }
        lastRead[s.id] = Date()
        let key = s.id, kind = s.kind
        readStats(key: key, kind: kind, path: path)
        // O hook do fim do turno chega antes de o agente terminar de gravar a última linha: mais uma leitura.
        if now {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                MainActor.assumeIsolated { self?.readStats(key: key, kind: kind, path: path) }
            }
        }
    }

    private func readStats(key: String, kind: AgentKind, path: String) {
        TranscriptReaders.shared.read(key: key, kind: kind, path: path) { stats in
            guard stats.tokens > 0 || stats.model != nil else { return }
            let store = AgentStore.shared
            if let i = store.sessions.firstIndex(where: { $0.id == key }) {
                if store.sessions[i].stats != stats { store.sessions[i].stats = stats }
            } else {
                SessionArchive.shared.update(key, stats: stats)
            }
        }
    }

    /// Solta o leitor de uma sessão que saiu. Espera a releitura do fim do turno (2 s): esquecer antes a faria
    /// recriar o leitor e reler o registro inteiro.
    private func forgetStats(_ key: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.sessions.contains(where: { $0.id == key }) else { return }
                self.lastRead[key] = nil
                TranscriptReaders.shared.forget(key)
            }
        }
    }

    /// Saindo do app: o que estava na lista continua em "Concluídas" (e volta para a lista se der sinal).
    func archiveAll() {
        for s in sessions { if let done = s.finished { SessionArchive.shared.add(done) } }
    }

    var orderedSessions: [AgentSession] {
        sessions.sorted { ($0.state.rank, $1.lastEvent) < ($1.state.rank, $0.lastEvent) }
    }

    // MARK: Live Activity

    private func announceDone(_ s: AgentSession, waitingReply: Bool) {
        guard Preferences.agentEnabled(s.kind) else { return }
        playSound()
        LiveActivityService.shared.post(LiveActivity(
            id: "agent-done-\(s.id)", kind: .agent, symbol: "checkmark.circle.fill", tint: .green,
            title: String(localized: "\(s.kind.title) finished"), detail: waitingReply ? String(localized: "\(s.project) · reply in the notch") : s.project,
            progress: nil, priority: 45),
            duration: DoneCardTime.seconds(UserDefaults.standard.integer(forKey: Pref.agentDoneSeconds), waitingReply: waitingReply))
    }

    private func announceAttention(_ s: AgentSession) {
        playSound()
        LiveActivityService.shared.post(LiveActivity(
            id: "agent-attention-\(s.id)", kind: .agent, symbol: "hand.raised.fill", tint: .orange,
            title: String(localized: "\(s.kind.title) needs you"), detail: s.project, progress: nil, priority: 46), duration: 6)
    }

    /// Som do sistema, só com a opção ligada.
    private func playSound() {
        if Preferences.agentSound { NSSound(named: "Glass")?.play() }
    }

    func refreshActivity() {
        let live = LiveActivityService.shared
        guard Preferences.agentsEnabled else {
            for a in live.all where a.id.hasPrefix("agent") { live.remove(a.id) }
            return
        }
        if let a = approvals.first {
            live.post(LiveActivity(
                id: "agent-approval", kind: .agentApproval, symbol: a.kind.symbol, tint: a.kind.tint,
                title: a.title, detail: Preferences.agentPrivacy ? String(localized: "Hidden") : a.summary, progress: nil, priority: 90))
        } else {
            live.remove("agent-approval")
        }
        let working = sessions.filter { $0.state == .working }
        if let s = working.max(by: { $0.lastEvent < $1.lastEvent }) {
            // O passo traz o comando: no modo privacidade fica só o estado.
            let detail = working.count > 1 ? String(localized: "\(working.count) agents") : ((Preferences.agentPrivacy ? nil : s.step) ?? String(localized: "Working"))
            live.post(LiveActivity(
                id: "agent-working", kind: .agent, symbol: s.kind.symbol, tint: s.kind.tint,
                title: s.project, detail: detail, progress: nil, priority: 30))
        } else {
            live.remove("agent-working")
        }
    }
}

extension AgentState {
    /// Um aviso que não pede nada (o `idle_prompt` chega um minuto depois do fim) não desfaz o "Concluído".
    var afterNotice: AgentState { self == .working || self == .done ? self : .waiting }
}

extension AgentSession {
    /// A tool call: its own description, or "thinking" when there is none and nothing current is on screen.
    mutating func toolStarted(_ description: String?) {
        if let description { step = description } else if step == nil || isStepDone { step = String(localized: "Thinking") }
    }

    mutating func finishTurn(label: String = AgentState.done.title) {
        state = .done
        step = label
        isStepDone = true
    }

    /// Sessão que já pode sair da lista. "Esperando" só fica para sempre enquanto há um pedido no cartão.
    func expired(now: Date, hasApproval: Bool) -> Bool {
        let age = now.timeIntervalSince(lastEvent)
        return switch state {
        case .done: age > 2 * 3600
        case .idle: age > 3600
        case .waiting: !hasApproval && age > 2 * 3600
        case .working: false
        }
    }
}

private extension AgentState {
    var rank: Int {
        switch self {
        case .waiting: 0
        case .working: 1
        case .done: 2
        case .idle: 3
        }
    }
}

enum AgentPaths {
    static var support: String {
        NSString(string: "~/Library/Application Support/Beiral").expandingTildeInPath
    }
    static var socket: String { support + "/agent.sock" }
    static var hookScript: String { support + "/agent-hook.sh" }
}

extension UserDefaults {
    /// Nome igual à chave `Pref.agents`, para o KVO.
    @objc dynamic var agents: Bool { bool(forKey: Pref.agents) }
}
