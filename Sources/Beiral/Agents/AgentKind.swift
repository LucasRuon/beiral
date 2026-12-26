import SwiftUI

/// Os agentes que o notch acompanha. Só entra aqui o que cada um permite por hooks documentados.
enum AgentKind: String, CaseIterable, Identifiable, Sendable {
    case claude, codex, cursor, copilot, antigravity, grok
    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .copilot: "Copilot CLI"
        case .antigravity: "Antigravity"
        case .grok: "Grok"
        }
    }

    var symbol: String {
        switch self {
        case .claude: "sparkle"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .cursor: "cursorarrow"
        case .copilot: "airplane"
        case .antigravity: "arrow.up.circle"
        case .grok: "bolt.fill"
        }
    }

    var tint: Color {
        switch self {
        case .claude: Color(red: 0.85, green: 0.47, blue: 0.34)
        case .codex: Color(red: 0.45, green: 0.62, blue: 1.0)
        case .cursor: Color(red: 0.75, green: 0.75, blue: 0.8)
        case .copilot: Color(red: 0.66, green: 0.5, blue: 1.0)
        case .antigravity: Color(red: 0.36, green: 0.8, blue: 0.62)
        case .grok: Color(red: 0.95, green: 0.75, blue: 0.3)
        }
    }

    /// Só estes pedem permissão por um hook que aceita a decisão. Os outros não têm evento de "vou perguntar a você":
    /// os hooks deles rodam antes de toda ferramenta, e responder por ali liberaria o que você nem seria perguntado.
    var supportsApprovals: Bool { self == .claude || self == .codex || self == .copilot }

    /// Só estes registram tokens em arquivos locais documentados o bastante para somar uso e custo.
    static let withUsage: [AgentKind] = [.claude, .codex]

    /// O agente principal primeiro; os outros na ordem de sempre.
    static func ordered(_ kinds: [AgentKind], primary: String) -> [AgentKind] {
        kinds.filter { $0.rawValue == primary } + kinds.filter { $0.rawValue != primary }
    }
}
