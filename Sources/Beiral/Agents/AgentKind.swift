import SwiftUI

/// Agents tracked by the notch. Only capabilities exposed through documented hooks belong here.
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

    /// Only these request permission through a hook that accepts the decision. The others have no "ask the user" event:
    /// their hooks run before every tool, so replying there would allow actions that would never have prompted you.
    var supportsApprovals: Bool { self == .claude || self == .codex || self == .copilot }

    /// Only these log tokens in local files documented well enough to total usage and cost.
    static let withUsage: [AgentKind] = [.claude, .codex]

    /// The primary agent first; the others in their usual order.
    static func ordered(_ kinds: [AgentKind], primary: String) -> [AgentKind] {
        kinds.filter { $0.rawValue == primary } + kinds.filter { $0.rawValue != primary }
    }
}
