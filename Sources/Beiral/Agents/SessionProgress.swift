import Foundation

/// Um passo da lista de tarefas ou do plano do agente.
struct AgentStep: Identifiable, Equatable, Sendable {
    enum Status: String, Sendable { case pending, inProgress, done }
    let id: String
    var title: String
    var status: Status = .pending

    static func status(_ raw: String?) -> Status {
        switch raw {
        case "completed", "done": .done
        case "in_progress": .inProgress
        default: .pending
        }
    }
}

/// Um subagente rodando dentro da sessão.
struct AgentSubagent: Identifiable, Equatable, Sendable {
    let id: String
    var type: String
    var step: String?
}

/// Como um evento muda a lista de passos.
enum StepsChange: Equatable, Sendable {
    /// Lista inteira (`TodoWrite` do Claude Code, `update_plan` do Codex).
    case replace([AgentStep])
    case add(AgentStep)
    case update(id: String, status: AgentStep.Status?, title: String?, deleted: Bool)

    init?(kind: AgentKind, event: String, tool: String?, input: [String: Any], body: [String: Any]) {
        func title(_ v: Any?) -> String? { (v as? String).flatMap { $0.isEmpty ? nil : AgentText.line($0, 200) } }
        if event == "TaskCreated" {
            guard let id = body["task_id"] as? String, let t = title(body["task_subject"]) else { return nil }
            self = .add(AgentStep(id: id, title: t))
            return
        }
        guard event == "PreToolUse" else { return nil }
        switch (kind, tool) {
        case (.claude, "TodoWrite"):
            guard let list = input["todos"] as? [[String: Any]] else { return nil }
            self = .replace(list.enumerated().compactMap { i, t in
                title(t["content"]).map { AgentStep(id: "\(i)", title: $0, status: AgentStep.status(t["status"] as? String)) }
            })
        case (.codex, "update_plan"):
            guard let list = input["plan"] as? [[String: Any]] else { return nil }
            self = .replace(list.enumerated().compactMap { i, t in
                title(t["step"]).map { AgentStep(id: "\(i)", title: $0, status: AgentStep.status(t["status"] as? String)) }
            })
        case (.claude, "TaskUpdate"):
            guard let id = input["taskId"] as? String else { return nil }
            let raw = input["status"] as? String
            self = .update(id: id, status: raw.map(AgentStep.status), title: title(input["subject"]), deleted: raw == "deleted")
        default:
            return nil
        }
    }

    func apply(to steps: [AgentStep]) -> [AgentStep] {
        var out = steps
        switch self {
        case .replace(let list): return Array(list.prefix(60))
        case .add(let step):
            out.removeAll { $0.id == step.id }
            out.append(step)
        case .update(let id, let status, let title, let deleted):
            guard let i = out.firstIndex(where: { $0.id == id }) else { return out }
            if deleted { out.remove(at: i); return out }
            if let status { out[i].status = status }
            if let title { out[i].title = title }
        }
        return Array(out.suffix(60))
    }
}

/// Os blocos de código cercados por ``` de uma resposta.
enum CodeBlocks {
    static func extract(_ text: String) -> String? {
        var blocks: [String] = [], current: [String]?
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if let c = current { blocks.append(c.joined(separator: "\n")); current = nil }
                else { current = [] }
            } else {
                current?.append(line)
            }
        }
        // Resposta cortada no meio de um bloco: o que há dele ainda serve.
        if let c = current, !c.isEmpty { blocks.append(c.joined(separator: "\n")) }
        let out = blocks.joined(separator: "\n\n")
        return out.isEmpty ? nil : out
    }
}
