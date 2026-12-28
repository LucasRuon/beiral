import AppKit
import SwiftUI

enum AgentState: Equatable {
    case idle, working, waiting, done
    var title: String {
        switch self {
        case .idle: String(localized: "Idle")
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
    /// The agent's latest reply, when provided by the hook.
    var lastReply: String?
    var steps: [AgentStep] = []
    var subagents: [AgentSubagent] = []
    var transcript: String?
    /// Model, tokens, and context, once the log has been read.
    var stats: SessionStats?
    /// Where the session runs, when reported by the hook.
    var terminal: TerminalRef?
    /// The agent confirmed it is idle at the prompt. "Idle" alone is insufficient: it may be inferred after 15 min
    /// without a signal, or follow a denial while the agent is still generating.
    var atPrompt = false
    var workingSince: Date?
    var lastEvent = Date()
    let started = Date()

    /// What goes into "Completed"; nil if the session never did anything.
    var finished: FinishedSession? {
        guard prompt != nil || stats?.tokens ?? 0 > 0 || toolCount > 0 else { return nil }
        return FinishedSession(id: id, kind: kind.rawValue, project: project, stats: stats, started: started, ended: lastEvent)
    }

    var project: String {
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty || cwd == "/" ? String(localized: "Session") : name
    }
}

/// A permission request waiting for your click.
struct AgentApproval: Identifiable {
    let id = UUID()
    let sessionKey: String
    let kind: AgentKind
    let project: String
    let tool: String
    /// What the agent wants to do, in one line ("npm install", "Package.swift").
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
    /// Allow directly from the collapsed card: it shows the entire request.
    var cardAllows: Bool { !Preferences.agentPrivacy && fitsCard && !unreadable && detail.fitsSummary && !truncated && !opaque }
    /// The collapsed notch card shows 2 lines. If the text does not fit, approval from there would be blind.
    var fitsCard: Bool { Self.fitsCard(summary) }
    /// Measure text as the card renders it (11 pt monospaced, 2 lines, minimum width). Newlines never fit: they would
    /// push the rest out of view.
    static func fitsCard(_ summary: String) -> Bool {
        guard summary.count <= 80, !summary.contains("⏎"), !summary.contains(where: \.isNewline) else { return false }
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let box = (summary as NSString).boundingRect(with: NSSize(width: 340, height: CGFloat.greatestFiniteMagnitude),
                                                     options: .usesLineFragmentOrigin, attributes: [.font: font])
        return box.height <= 2 * NSLayoutManager().defaultLineHeight(for: font) + 1
    }
    /// Buttons activate only after this delay so a replacement request under the pointer cannot take the previous one's
    /// click.
    static let armDelay: Duration = .milliseconds(600)
    /// The summary was truncated ("…"): the visible text is not the entire request, so it cannot be allowed here.
    var truncated: Bool { summary.hasSuffix("…") }
    /// Only readable requests can be allowed: the expanded request shows everything unless it exceeds the limit or
    /// nothing remains to display.
    var unreadable: Bool { !detail.complete || (opaque && detail.lines.isEmpty) }
}

/// A finished session briefly waiting for your reply (the `Stop` hook remains open).
struct AgentReplyWindow: Identifiable {
    let id = UUID()
    let sessionKey: String
    let kind: AgentKind
    var deadline: Date
    /// The deadline chosen in Settings, restored if you clear the text.
    let chosen: Date
    /// Your draft survives closing the notch.
    var draft = ""
    /// Typing extends the deadline, up to the hook's limit.
    let limit: Date
    fileprivate let responder: HookResponder
}

/// What happened to text sent to the session's terminal.
enum AgentSend: Equatable {
    case sending
    /// The agent confirmed receipt.
    case sent
    /// Typed into an agent that does not acknowledge receipt.
    case typed
    case failed(String)
}

/// AI agent state: sessions from hooks, pending approvals, and replies to completed sessions.
@MainActor
final class AgentStore: ObservableObject {
    static let shared = AgentStore()

    @Published private(set) var sessions: [AgentSession] = []
    @Published private(set) var approvals: [AgentApproval] = []
    @Published private(set) var replies: [String: AgentReplyWindow] = [:]
    @Published private(set) var sends: [String: AgentSend] = [:]
    /// Per-session drafts survive closing the notch.
    var terminalDrafts: [String: String] = [:]
    /// The start of the sent text, used to recognize the agent's acknowledgment.
    private var awaiting: [String: (id: UUID, start: String)] = [:]
    /// Maximum wait supported by the `Stop` command (see `HookInstaller`).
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
        // KVO also catches changes made outside the process (`defaults write`).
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
            // Disabling immediately removes the agent and notch ring and stops tracking sessions.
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

    /// Disabling a specific option immediately releases anything held by it.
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

    /// Keep the server only if the socket starts (on failure, retry on the next 30 s timer tick).
    private var lastServerAttempt = Date.distantPast
    private func startServerIfNeeded() {
        guard server == nil, Date().timeIntervalSince(lastServerAttempt) > 5 else { return }
        lastServerAttempt = Date()
        let s = HookServer(path: Self.socketPath) { req, responder in
            // Parse JSON here on the server queue: a PostToolUse may carry megabytes of tool output.
            let event = HookEvent(req)
            DispatchQueue.main.async { MainActor.assumeIsolated { AgentStore.shared.receive(event, responder) } }
        }
        if s.start() { server = s } else { NSLog("Beiral: couldn’t open the agents socket (%@)", Self.socketPath) }
    }

    // MARK: Events

    func receive(_ event: HookEvent?, _ responder: HookResponder) {
        guard Preferences.agentsEnabled, let event, Preferences.agentEnabled(event.kind) else {
            responder.send(); return
        }
        let kind = event.kind
        let key = "\(kind.rawValue):\(event.sessionId)"
        var s = sessions.first { $0.id == key } ?? AgentSession(kind: kind, sessionId: event.sessionId, cwd: event.cwd)
        // A signal that the session has moved on ends the wait for a reply. (Notifications and reply text may arrive
        // alongside the end of the turn.) A background subagent continuing does not mean the session has moved on: a reply
        // can still be given.
        if !["SessionStart", "Notification", "Response", "SubagentStart", "SubagentStop", "TaskCreated"].contains(event.name),
           event.agentId == nil { closeReply(key) }
        if !event.cwd.isEmpty { s.cwd = event.cwd }
        s.lastEvent = Date()
        if let terminal = event.terminal { s.terminal = terminal }
        if let change = event.steps { s.steps = change.apply(to: s.steps) }
        if let path = event.transcript, TranscriptReader.supports(kind, path: path) { s.transcript = path }
        // Active again: no longer completed.
        if event.name != "SessionEnd" { SessionArchive.shared.remove(key) }
        readStats(s, now: ["Stop", "Cancelled", "SessionEnd", "SessionStart"].contains(event.name))
        // Any activity clears the at-prompt state; only the start and end of a turn set it.
        switch event.name {
        case "SessionStart": s.atPrompt = !event.midTurn
        case "Stop", "Cancelled": s.atPrompt = true
        case "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "SubagentStart": s.atPrompt = false
        case "Notification": if event.asks { s.atPrompt = false }
        default: break
        }

        // A subagent's tools update its own row, rather than the main step.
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
            // A background task's completion arrives as an internal request: your request stays on screen.
            if !event.prompt.hasPrefix("<task-notification>") { s.prompt = AgentText.clip(event.prompt, 140) }
            s.step = String(localized: "Thinking"); s.note = nil
            // A fully completed list belongs to the previous request.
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
            // Keep approvals: with parallel tools, one finishing does not answer for another. Approving in the terminal ends
            // the hook, and the connection closing removes the card (whenClosed).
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
            // A request answered in the terminal also pauses work. One already on the card changes nothing.
            if event.asks, !approvals.contains(where: { $0.sessionKey == key }) {
                if s.state != .waiting { announceAttention(s) }
                s.state = .waiting; s.step = event.message.isEmpty ? String(localized: "Waiting for you in the terminal") : event.message
            } else {
                s.state = s.state.afterNotice
            }
        case "Response":
            s.lastReply = event.reply
        case "Stop":
            // With background subagents, the agent resumes automatically when they finish.
            if event.backgroundSubagents == 0 { s.subagents = [] }
            if !s.subagents.isEmpty, event.backgroundSubagents != nil {
                s.state = .working
                s.step = s.subagents.count == 1 ? String(localized: "Waiting for the subagent") : String(localized: "Waiting for \(s.subagents.count) subagents")
                if let r = event.reply { s.lastReply = r }
                break
            }
            // Antigravity and Cursor may repeat the end-of-turn event; notify only once.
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
        // Copilot calls this hook before every non-read tool, even those already allowed: apply it only when the option is
        // enabled.
        guard canApprove(s.kind) else { responder.send(); return }
        // A question we cannot parse stays in the terminal: "Allow" would release it unanswered.
        if tool == "AskUserQuestion", event.questions == nil {
            responder.send()
            s.state = .waiting; s.step = String(localized: "Asking in the terminal")
            return
        }
        // No screen can show the card (a fullscreen app): it would be invisible and hold the hook for up to 10 min.
        // Without a decision, the agent falls back to its terminal prompt.
        if let m = NotchManager.current, !m.canShow(.approvals) { responder.send(); return }
        // The same applies with the screen locked: nobody would see the card.
        if LockScreenService.shared.isLocked { responder.send(); return }
        s.state = .waiting
        s.step = event.questions != nil ? String(localized: "Asking") : tool == "ExitPlanMode" ? String(localized: "Waiting for you to approve the plan") : String(localized: "Asking for permission")
        // The question describes itself; the generic summary would be the options' JSON.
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

    /// The notch disappeared (fullscreen): send an empty reply to requests awaiting an invisible card so they use the
    /// terminal.
    func dropApprovalsWithoutNotch() {
        guard !approvals.isEmpty else { return }
        for a in approvals { a.responder.send() }
        approvals = []
        for i in sessions.indices where sessions[i].state == .waiting { sessions[i].state = .working }
        refreshActivity()
    }

    /// The client gave up (answered in the terminal): remove the card without replying.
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

    // MARK: User replies

    func allow(_ a: AgentApproval) { answer(a, allow: true, message: nil) }

    /// Allow and save the rule suggested by the agent itself.
    func allowAlways(_ a: AgentApproval) { answer(a, allow: true, message: nil, always: a.always) }

    /// Deny; if provided, `message` goes to the agent as the reason (this is how to "reply" to it).
    func deny(_ a: AgentApproval, message: String? = nil) { answer(a, allow: false, message: message) }

    /// Answer the agent's questions: the tool runs with the answers without opening the terminal dialog.
    func answerQuestions(_ a: AgentApproval, answers: [String: String]) {
        guard a.input != nil else { return }
        answer(a, allow: true, message: nil, answers: answers)
    }

    /// Release the request without deciding: the terminal's own dialog remains active.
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

    // MARK: Replying to a finished session

    /// Hold `Stop` for the duration chosen in Settings. false = reply immediately; the agent finishes as usual.
    private func openReply(for s: AgentSession, responder: HookResponder) -> Bool {
        let seconds = TimeInterval(Preferences.agentReplyWindow)
        // In fullscreen, the notch appears only for the notification's duration: holding would only delay the terminal.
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

    /// While typing, the deadline cannot expire mid-sentence; clearing the field restores the chosen duration.
    func setDraft(_ key: String, _ text: String) {
        guard let w = replies[key], w.draft != text else { return }
        replies[key]?.draft = text
        replies[key]?.deadline = text.isEmpty ? w.chosen : w.limit
        // The deadline shortened: the old timer would wake only at the limit.
        if text.isEmpty { scheduleExpiry(key, w.id) }
    }

    func closeAllReplies() {
        for key in Array(replies.keys) { closeReply(key) }
    }

    /// Release the hook without a reply: the agent finishes.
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

    // MARK: Writing to the session's terminal

    /// Only while the agent is idle at the prompt: while working or in a dialog, Enter would answer something else.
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
        // Off the main thread: AppleScript and tmux wait between the text and Enter.
        TerminalSender.queue.async {
            let outcome = TerminalSender.send(line, to: ref)
            DispatchQueue.main.async { MainActor.assumeIsolated { AgentStore.shared.typed(key, id, outcome, line, ref, s.cwd) } }
        }
    }

    private func typed(_ key: String, _ id: UUID, _ outcome: TerminalSender.Outcome, _ text: String, _ ref: TerminalRef, _ cwd: String) {
        // Already acknowledged by the agent's notification, or superseded by a newer send.
        guard awaiting[key]?.id == id else { return }
        switch outcome {
        case .typed:
            terminalDrafts[key] = nil
            // Cursor has no prompt submission hook: there is nothing to wait for.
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

    // MARK: Sessions

    private func upsert(_ s: AgentSession) {
        if let i = sessions.firstIndex(where: { $0.id == s.id }) { sessions[i] = s } else { sessions.append(s) }
    }

    /// Idle sessions disappear after a while; "working" with no signal for 15 min becomes idle (dead process).
    private func prune() {
        if Preferences.agentsEnabled { startServerIfNeeded() }   // Retry if the socket did not start.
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

    /// Read new entries in the session log. Between turn endings, read at most every 3 s.
    private var lastRead: [String: Date] = [:]
    private func readStats(_ s: AgentSession, now: Bool) {
        guard let path = s.transcript, now || Date().timeIntervalSince(lastRead[s.id] ?? .distantPast) >= 3 else { return }
        lastRead[s.id] = Date()
        let key = s.id, kind = s.kind
        readStats(key: key, kind: kind, path: path)
        // The end-of-turn hook arrives before the agent finishes writing the last line: read once more.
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

    /// Release the reader for a session that left. Wait for the end-of-turn reread (2 s): forgetting sooner would
    /// recreate the reader and reread the entire log.
    private func forgetStats(_ key: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.sessions.contains(where: { $0.id == key }) else { return }
                self.lastRead[key] = nil
                TranscriptReaders.shared.forget(key)
            }
        }
    }

    /// On app exit, listed sessions remain in "Completed" (and return to the list if they signal activity).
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

    /// System sound, only when the option is enabled.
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
            // The step contains the command: privacy mode shows only the state.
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
    /// A notification that asks for nothing (`idle_prompt` arrives a minute after the end) does not undo "Completed".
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

    /// A session ready to leave the list. "Waiting" persists indefinitely only while a request is on the card.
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
    /// The same folder as the rest of the data, so `BEIRAL_DATA_DIR` keeps a test copy away from the real socket and scripts.
    static var support: String { JSONStore.directory.path }
    static var socket: String { support + "/agent.sock" }
    static var hookScript: String { support + "/agent-hook.sh" }
}

extension UserDefaults {
    /// Same name as the `Pref.agents` key, for KVO.
    @objc dynamic var agents: Bool { bool(forKey: Pref.agents) }
}
