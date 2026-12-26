import SwiftUI

/// Agents area in the expanded notch: sessions (with approvals), usage, limits, and overview.
struct AgentsView: View {
    @ObservedObject private var store = AgentStore.shared
    @State private var tab: Tab = .sessions
    @AppStorage(Pref.agentPrivacy) private var privacy = false
    /// The focused request and the choice to view sessions while a request is pending.
    @State private var index = 0
    @State private var listing = false

    enum Tab: String, CaseIterable, Identifiable {
        case sessions, usage, limits, overview
        var id: String { rawValue }
        var title: String {
            switch self {
            case .sessions: String(localized: "Sessions")
            case .usage: String(localized: "Usage")
            case .limits: String(localized: "Limits")
            case .overview: String(localized: "Overview")
            }
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 290)
                Spacer()
                if tab == .sessions, listing, !store.approvals.isEmpty {
                    Button { listing = false } label: {
                        Label("\(store.approvals.count) waiting", systemImage: "hand.raised.fill")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                }
                Button { privacy.toggle() } label: {
                    Image(systemName: privacy ? "eye.slash.fill" : "eye")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(privacy ? .orange : .white.opacity(0.55))
                        .frame(width: 24, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(privacy ? "Privacy mode on: prompts and commands hidden" : "Hide prompts and commands (for screen sharing)")
            }
            switch tab {
            case .sessions:
                if !listing, !store.approvals.isEmpty {
                    let i = min(index, store.approvals.count - 1)
                    let a = store.approvals[i]
                    AgentRequestView(approval: a, position: i, count: store.approvals.count,
                                     next: { index = (i + 1) % store.approvals.count },
                                     showSessions: { listing = true })
                        .id(a.id)
                } else {
                    SessionsList(showRequest: { key in
                        index = store.approvals.firstIndex { $0.sessionKey == key } ?? 0
                        listing = false
                    })
                }
            case .usage: UsageView()
            case .limits: LimitsView()
            case .overview: OverviewView()
            }
        }
        // With no requests left, the next one fills the area again.
        .onChange(of: store.approvals.isEmpty) { _, empty in if empty { listing = false; index = 0 } }
    }
}

private struct SessionsList: View {
    let showRequest: (String) -> Void
    @ObservedObject private var store = AgentStore.shared
    @AppStorage(Pref.agents) private var enabled = true
    @ObservedObject private var archive = SessionArchive.shared
    @State private var showFinished = false
    /// Read from disk once on appearance, rather than on every redraw.
    @State private var hooksInstalled = true
    /// Sessions you expanded or collapsed; the others use the default (only the first expanded).
    @State private var expanded: [String: Bool] = [:]

    var body: some View {
        content.task {
            hooksInstalled = await Task.detached { AgentKind.allCases.contains { HookInstaller.isInstalled($0) } }.value
        }
    }

    @ViewBuilder private var content: some View {
        if !enabled {
            placeholder(String(localized: "Agents off"), String(localized: "Turn on in Settings > Agents to follow your agents."))
        } else if store.sessions.isEmpty, archive.items.isEmpty {
            placeholder(String(localized: "No active agent"), hooksInstalled
                        ? String(localized: "Open an agent with the hooks installed and the session shows up here.")
                        : String(localized: "Install the hooks in Settings > Agents so sessions show up here."))
        } else {
            ScrollView {
                VStack(spacing: 6) {
                    let ordered = store.orderedSessions
                    ForEach(ordered) { s in
                        let open = expanded[s.id] ?? (s.id == ordered.first?.id)
                        SessionRow(session: s, expanded: open, toggle: { expanded[s.id] = !open },
                                   showRequest: { showRequest(s.id) })
                    }
                    finished
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    /// Finished sessions stay here until archived.
    @ViewBuilder private var finished: some View {
        if !archive.items.isEmpty {
            HStack(spacing: 6) {
                Button { showFinished.toggle() } label: {
                    Label("Finished (\(archive.items.count))", systemImage: showFinished ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                if showFinished { PillButton(String(localized: "Archive All")) { archive.clear() } }
            }
            .padding(.horizontal, 4).padding(.top, 2)
            if showFinished {
                ForEach(archive.items) { f in FinishedRow(session: f) { archive.remove(f.id) } }
            }
        }
    }

    private func placeholder(_ title: String, _ text: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "sparkles").font(.system(size: 22)).foregroundStyle(.white.opacity(0.5))
            Text(title).font(.system(size: 13, weight: .semibold))
            SettingsText(text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).multilineTextAlignment(.center)
            Button("Open Settings") { SettingsWindowController.shared.show(page: .agents) }.buttonStyle(.link).font(.system(size: 11))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SessionRow: View {
    let session: AgentSession
    let expanded: Bool
    let toggle: () -> Void
    let showRequest: () -> Void
    @ObservedObject private var store = AgentStore.shared
    @State private var copied: String?
    @AppStorage(Pref.agentPrivacy) private var privacy = false
    @AppStorage(Pref.agentShowDuration) private var showDuration = true

    private var waiting: Bool { store.approvals.contains { $0.sessionKey == session.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(session.kind.tint.opacity(0.22))
                    Image(systemName: session.kind.symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(session.kind.tint)
                }
                .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(session.project).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                        StatePill(state: session.state)
                        if let f = session.stats?.contextFraction, !expanded {
                            Text("\(Int((f * 100).rounded()))%").font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(f > 0.8 ? .orange : .white.opacity(0.5)).help("Context used")
                        }
                        if !session.steps.isEmpty {
                            Text("\(session.steps.filter { $0.status == .done }.count)/\(session.steps.count)")
                                .font(.system(size: 10).monospacedDigit()).foregroundStyle(.white.opacity(0.5))
                        }
                        if !session.subagents.isEmpty {
                            Label("\(session.subagents.count)", systemImage: "person.2.fill")
                                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                        }
                    }
                    Text(privacy ? session.state.title : (expanded ? session.prompt : nil) ?? session.step ?? session.prompt ?? session.state.title)
                        .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                Spacer(minLength: 8)
                if waiting { PillButton(String(localized: "View Request"), .orange.opacity(0.8), action: showRequest) }
                if session.state == .working, let since = session.workingSince {
                    if showDuration {
                        Text(since, style: .timer).font(.system(size: 11, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.6))
                    }
                } else {
                    Text(session.lastEvent, style: .relative).font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
                }
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.4))
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            if session.state == .working { TaskEffectBar(color: session.kind.tint) }
            if expanded { details }
            if let window = store.replies[session.id] { ReplyField(window: window).id(window.id) }
        }
        .padding(8)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder private var details: some View {
        if let stats = session.stats { StatsLine(stats: stats, duration: session.lastEvent.timeIntervalSince(session.started)) }
        if !privacy, session.state == .working, let step = session.step {
            Text(step).font(.system(size: 14, weight: .medium)).lineLimit(2)
        }
        if !privacy, !session.steps.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(session.steps) { step in
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: step.status == .done ? "checkmark.circle.fill" : step.status == .inProgress ? "circle.lefthalf.filled" : "circle")
                            .foregroundStyle(step.status == .done ? .green : step.status == .inProgress ? .orange : .white.opacity(0.35))
                        Text(step.title).foregroundStyle(.white.opacity(step.status == .done ? 0.45 : 0.85))
                    }
                    .font(.system(size: 11))
                }
            }
        }
        ForEach(session.subagents) { sub in
            HStack(spacing: 5) {
                Spinner(color: session.kind.tint, size: 8)
                Text(sub.type).fontWeight(.semibold)
                Text((privacy ? nil : sub.step) ?? String(localized: "Working")).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            }
            .font(.system(size: 11))
        }
        if !privacy, session.state != .working, let text = session.lastReply, !waiting {
            Text(text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.65)).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        HStack(spacing: 6) {
            if let text = session.lastReply {
                copyButton(String(localized: "Copy Message"), text)
                if let code = CodeBlocks.extract(text) { copyButton(String(localized: "Copy Code"), code) }
            }
            Spacer(minLength: 0)
            if session.terminal != nil { PillButton(String(localized: "Open the Session")) { store.reveal(session) } }
        }
        if store.canType(session) || store.sends[session.id] != nil { TerminalField(session: session) }
    }

    private func copyButton(_ title: String, _ text: String) -> some View {
        PillButton(copied == title ? String(localized: "Copied") : title) {
            store.copy(text)
            copied = title
        }
    }
}

/// Write to the session's own terminal tab while the agent is idle.
private struct TerminalField: View {
    let session: AgentSession
    @ObservedObject private var store = AgentStore.shared
    @State private var text = ""

    private var state: AgentSend? { store.sends[session.id] }
    private var direct: Bool { session.terminal.map { $0.host != .other } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if store.canType(session) {
                HStack(spacing: 6) {
                    TextField(direct ? "Type into the session…" : "Type and copy for the session…", text: $text)
                        .textFieldStyle(.plain).font(.system(size: 11.5))
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(.white.opacity(0.1), in: Capsule())
                        .onSubmit(send)
                    PillButton(direct ? String(localized: "Send") : String(localized: "Copy and Open"), .blue, action: send)
                        .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty || state == .sending)
                }
            }
            switch state {
            case .sending: Text("Sending…").font(.system(size: 10)).foregroundStyle(.white.opacity(0.55))
            case .typed: Text("Typed in the terminal (this agent doesn’t confirm receipt).").font(.system(size: 10)).foregroundStyle(.white.opacity(0.55))
            case .sent: Text("Sent").font(.system(size: 10, weight: .semibold)).foregroundStyle(.green)
            case .failed(let why): Text(why).font(.system(size: 10)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            case nil: EmptyView()
            }
        }
        .onAppear { text = store.terminalDrafts[session.id] ?? "" }
        .onChange(of: text) { _, new in store.terminalDrafts[session.id] = new }
        // Removed from the draft queue (sent or copied): clear the field.
        .onChange(of: state) { _, new in if new == .sent || new == .typed { text = "" } }
    }

    private func send() { store.typeInTerminal(session.id, text: text) }
}

private struct StatePill: View {
    let state: AgentState
    var body: some View {
        HStack(spacing: 4) {
            if state == .working { ThinkingIndicator(color: .green, size: 10) }
            Text(state.title)
        }
        .font(.system(size: 9.5, weight: .semibold))
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(color.opacity(0.2), in: Capsule())
        .foregroundStyle(color)
    }
    private var color: Color {
        switch state {
        case .working: .green
        case .waiting: .orange
        case .done: .blue
        case .idle: .gray
        }
    }
}

/// Completed session waiting: type to resume the agent; "End" releases the hook immediately.
private struct ReplyField: View {
    let window: AgentReplyWindow
    private var text: Binding<String> {
        Binding(get: { AgentStore.shared.replies[window.sessionKey]?.draft ?? "" },
                set: { AgentStore.shared.setDraft(window.sessionKey, $0) })
    }

    var body: some View {
        HStack(spacing: 6) {
            TextField("Reply and continue…", text: text)
                .textFieldStyle(.plain).font(.system(size: 11.5))
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(.white.opacity(0.1), in: Capsule())
                .onSubmit(send)
            Text(window.deadline, style: .timer).font(.system(size: 10, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.45)).frame(width: 34)
            button(String(localized: "Send"), .blue, send).disabled(window.draft.trimmingCharacters(in: .whitespaces).isEmpty)
            button(String(localized: "End"), .white.opacity(0.16)) { AgentStore.shared.closeReply(window.sessionKey) }
        }
    }

    private func send() { AgentStore.shared.sendReply(window.sessionKey, text: window.draft) }

    private func button(_ title: String, _ tint: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 4).background(tint, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Rotating arc in Core Animation: SwiftUI's `repeatForever` used about 6% CPU.
struct Spinner: View {
    var color: Color = .white
    var size: CGFloat = 14
    var lineWidth: CGFloat = 1.8

    var body: some View {
        LayerAnimation(color: NSColor(color), build: AgentLayers.arc(lineWidth: lineWidth))
            .frame(width: size, height: size)
    }
}
