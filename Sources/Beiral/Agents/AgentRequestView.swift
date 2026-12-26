import SwiftUI

/// A request filling the entire area: the command or diff, the plan, or the questions.
struct AgentRequestView: View {
    let approval: AgentApproval
    /// The request count and this request's position.
    let position: Int
    let count: Int
    let next: () -> Void
    let showSessions: () -> Void
    @AppStorage(Pref.agentPrivacy) private var privacy = false
    /// With privacy enabled, the request appears only when you choose to reveal it (the view is recreated per request).
    @State private var revealed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: approval.kind.symbol).foregroundStyle(approval.kind.tint)
                Text(approval.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(approval.subagent.map { String(localized: "\(approval.project) · subagent \($0)") } ?? approval.project)
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                Spacer(minLength: 4)
                if count > 1 {
                    Button(action: next) { Text("\(position + 1) of \(count) ›").font(.system(size: 10.5, weight: .semibold)) }
                        .buttonStyle(.plain).foregroundStyle(.orange).help("Next request")
                }
                Button("Sessions", action: showSessions).buttonStyle(.link).font(.system(size: 11))
            }
            if privacy, !revealed {
                VStack(spacing: 8) {
                    Image(systemName: "eye.slash.fill").font(.system(size: 20)).foregroundStyle(.white.opacity(0.5))
                    Text("Content hidden by privacy mode.").font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.65))
                    HStack(spacing: 6) {
                        PillButton(String(localized: "Show This Request"), .blue) { revealed = true }
                        PillButton(String(localized: "Reply in Terminal")) { AgentStore.shared.leaveToTerminal(approval) }.modifier(Armed())
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if approval.isQuestion {
                QuestionForm(approval: approval)
            } else {
                PermissionBody(approval: approval)
            }
        }
        .padding(8)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        // Reenabling privacy hides previously revealed content again.
        .onChange(of: privacy) { revealed = false }
    }
}

/// Request buttons activate after a brief delay so a replacement request under the pointer cannot take the previous
/// one's click.
private struct Armed: ViewModifier {
    @State private var armed = false
    func body(content: Content) -> some View {
        content.disabled(!armed).task {
            try? await Task.sleep(for: AgentApproval.armDelay)
            if !Task.isCancelled { armed = true }
        }
    }
}

struct PillButton: View {
    let title: String
    let tint: Color
    let action: () -> Void

    init(_ title: String, _ tint: Color = .white.opacity(0.16), action: @escaping () -> Void) {
        self.title = title
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white).lineLimit(1).fixedSize()
                .padding(.horizontal, 11).padding(.vertical, 4).background(tint, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Command, diff, or plan, with Deny, Allow, and a field for replying to the agent.
private struct PermissionBody: View {
    let approval: AgentApproval
    @State private var reply = ""
    @State private var replying = false
    /// The end of the request has appeared on screen.
    @State private var seenEnd = false
    @State private var copied = false

    private var detail: ApprovalDetail { approval.detail }

    var body: some View {
        DetailScroll(lines: detail.lines, monospaced: !approval.isPlan) { seenEnd = true }
        if replying {
            HStack(spacing: 6) {
                TextField(approval.isPlan ? "What to change in the plan…" : "Tell the agent what to do instead…", text: $reply)
                    .textFieldStyle(.plain).font(.system(size: 11.5))
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(.white.opacity(0.1), in: Capsule())
                    .onSubmit(send)
                PillButton(String(localized: "Send"), .blue, action: send).disabled(reply.trimmingCharacters(in: .whitespaces).isEmpty)
                PillButton(String(localized: "Back")) { replying = false }
            }
        } else {
            HStack(spacing: 6) {
                PillButton(approval.isPlan ? String(localized: "Ask for Changes") : String(localized: "Reply")) { replying = true }
                if !approval.isPlan {
                    PillButton(copied ? String(localized: "Copied") : detail.command != nil ? String(localized: "Copy Command") : String(localized: "Copy")) {
                        AgentStore.shared.copy(detail.text)
                        copied = true
                    }
                }
                Spacer(minLength: 4)
                if let rule = approval.always, !approval.unreadable, seenEnd {
                    PillButton(String(localized: "Always Allow"), .green.opacity(0.4)) { AgentStore.shared.allowAlways(approval) }
                        .help("From now on allows \(rule.label)")
                }
                PillButton(approval.isPlan ? String(localized: "Keep Planning") : String(localized: "Deny"), .red.opacity(0.75)) { AgentStore.shared.deny(approval) }
                if approval.unreadable {
                    Text(detail.complete ? "This request can’t be shown: approve it in the terminal." : "Request too long: approve it in the terminal.")
                        .font(.system(size: 9.5)).foregroundStyle(.orange)
                } else if !seenEnd {
                    Text(approval.isPlan ? "Scroll to the end to approve" : "Scroll to the end to allow").font(.system(size: 10)).foregroundStyle(.orange)
                } else {
                    PillButton(approval.isPlan ? String(localized: "Approve Plan") : String(localized: "Allow"), .green.opacity(0.85)) { AgentStore.shared.allow(approval) }
                }
            }
            .modifier(Armed())
            // What "Always allow" permits is written out, rather than shown only in a tooltip.
            if let rule = approval.always, !approval.unreadable, seenEnd {
                Text("Always: \(rule.label)").font(.system(size: 9.5, design: .monospaced)).foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity, alignment: .trailing).lineLimit(2)
            }
        }
    }

    private func send() {
        let t = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        AgentStore.shared.deny(approval, message: String(localized: "The user denied and replied: \(t)"))
    }
}

/// Request lines colored as a diff. `reachedEnd` signals when the last line appears.
private struct DetailScroll: View {
    let lines: [DetailLine]
    let monospaced: Bool
    let reachedEnd: () -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines) { l in
                    HStack(alignment: .top, spacing: 4) {
                        if monospaced, l.kind == .add || l.kind == .remove {
                            Text(l.kind == .add ? "+" : "−").frame(width: 8)
                        }
                        Text(l.text.isEmpty ? " " : l.text).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: l.kind == .header ? 10.5 : 11, weight: l.kind == .header ? .semibold : .regular,
                                  design: monospaced && l.kind != .header ? .monospaced : .default))
                    .foregroundStyle(color(l.kind))
                    .padding(.horizontal, 6)
                    .background(background(l.kind))
                }
                Color.clear.frame(height: 1).onAppear(perform: reachedEnd)
            }
            .textSelection(.enabled)
            .padding(.vertical, 4)
        }
        .scrollIndicators(.visible)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func color(_ kind: DetailLine.Kind) -> Color {
        switch kind {
        case .plain: .white.opacity(0.92)
        case .header: .orange
        case .add: Color(red: 0.6, green: 0.95, blue: 0.65)
        case .remove: Color(red: 1, green: 0.65, blue: 0.62)
        case .context: .white.opacity(0.55)
        }
    }

    private func background(_ kind: DetailLine.Kind) -> Color {
        switch kind {
        case .add: .green.opacity(0.14)
        case .remove: .red.opacity(0.16)
        default: .clear
        }
    }
}

/// Questions from `AskUserQuestion`: choose an option or write another answer.
private struct QuestionForm: View {
    let approval: AgentApproval
    @State private var chosen: [String: Set<String>] = [:]
    @State private var other: [String: String] = [:]
    @EnvironmentObject private var model: NotchModel
    @State private var contentHeight: CGFloat = 0
    @State private var visibleHeight: CGFloat = 0

    /// Request more space for content that did not fit; return unused space.
    private func fit() {
        guard contentHeight > 0, visibleHeight > 0 else { return }
        let wanted = min(max(0, model.agentsOverflow + contentHeight - visibleHeight), 440 - NotchGeometry.openHeight)
        if abs(wanted - model.agentsOverflow) > 1 { model.agentsOverflow = wanted }
    }

    private var questions: [AgentQuestion] { approval.questions ?? [] }

    private var answers: [String: String]? {
        var out: [String: String] = [:]
        for q in questions {
            guard let a = q.answer(chosen: chosen[q.id] ?? [], other: other[q.id] ?? "") else { return nil }
            out[q.question] = a
        }
        return out
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(questions) { q in question(q) }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0; fit() }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0; fit() }
        .onDisappear { model.agentsOverflow = 0 }
        .scrollIndicators(.visible)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        HStack(spacing: 6) {
            PillButton(String(localized: "Reply in Terminal")) { AgentStore.shared.leaveToTerminal(approval) }
            Spacer(minLength: 4)
            PillButton(questions.count > 1 ? String(localized: "Send Answers") : String(localized: "Send Answer"), answers == nil ? .blue.opacity(0.3) : .blue) {
                if let answers { AgentStore.shared.answerQuestions(approval, answers: answers) }
            }
            .disabled(answers == nil)
        }
        .modifier(Armed())
    }

    @ViewBuilder private func question(_ q: AgentQuestion) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(AgentText.flat(q.question)).font(.system(size: 12, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            if q.multiSelect { Text("You can check more than one.").font(.system(size: 10)).foregroundStyle(.white.opacity(0.5)) }
            // Use columns: the area is wide and short.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 4, alignment: .top)], alignment: .leading, spacing: 4) {
            ForEach(q.options) { o in
                let on = chosen[q.id]?.contains(o.label) == true
                Button { toggle(q, o.label) } label: {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: q.multiSelect ? (on ? "checkmark.square.fill" : "square") : (on ? "largecircle.fill.circle" : "circle"))
                            .foregroundStyle(on ? .blue : .white.opacity(0.5))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(AgentText.flat(o.label)).font(.system(size: 11.5, weight: .medium))
                            if !o.detail.isEmpty {
                                Text(AgentText.flat(o.detail)).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.55))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.white.opacity(on ? 0.14 : 0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            }
            TextField("Another answer…", text: Binding(
                get: { other[q.id] ?? "" },
                set: {
                    other[q.id] = $0
                    // For a single-choice question, typing clears the selected option.
                    if !q.multiSelect, !$0.isEmpty { chosen[q.id] = [] }
                }))
                .textFieldStyle(.plain).font(.system(size: 11.5))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.white.opacity(0.1), in: Capsule())
        }
    }

    private func toggle(_ q: AgentQuestion, _ label: String) {
        var set = chosen[q.id] ?? []
        if set.contains(label) { set.remove(label) }
        else if q.multiSelect { set.insert(label) }
        else { set = [label]; other[q.id] = "" }
        chosen[q.id] = set
    }
}
