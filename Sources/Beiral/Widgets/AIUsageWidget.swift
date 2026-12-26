import SwiftUI

/// Widget Uso de IA: os limites de sessão e de semana de cada provedor; sem limite conhecido, o gasto de hoje.
struct AIUsageWidget: View {
    @ObservedObject private var usage = AgentUsage.shared
    @AppStorage(Pref.agents) private var enabled = true

    @AppStorage(Pref.agentPrimary) private var primary = ""

    private var providers: [AgentKind] { AgentKind.ordered(AgentKind.withUsage, primary: primary).filter(Preferences.agentEnabled) }
    /// Só os que têm o que mostrar; sem nenhum, todos (com o zero de hoje).
    private var shown: [AgentKind] {
        let some = providers.filter { !usage.limits($0).isEmpty || usage.total($0, lastDays: 30).tokens > 0 }
        return some.isEmpty ? providers : some
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // Com os agentes desligados nada é lido.
            .task(id: enabled) {
                while enabled, !Task.isCancelled {
                    usage.refreshIfOld()
                    try? await Task.sleep(for: .seconds(60))
                }
            }
    }

    @ViewBuilder private var content: some View {
        if !enabled {
            SettingsText(String(localized: "Turn on agents in Settings > Agents to see usage."))
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
        } else {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(shown) { k in provider(k, detailed: shown.count == 1) }
                if shown.isEmpty { Text("No provider being followed.").font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)) }
            }
        }
    }

    private func provider(_ kind: AgentKind, detailed: Bool) -> some View {
        let limits = usage.limits(kind), today = usage.total(kind, lastDays: 1)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: kind.symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(kind.tint)
                Text(kind.title).font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 4)
                Text("today \(UsageFormat.money(today.cost))")
                    .font(.system(size: 9.5).monospacedDigit()).foregroundStyle(.white.opacity(0.55))
                    .help("\(UsageFormat.tokens(today.tokens)) tokens today")
            }
            .lineLimit(1)
            ForEach(Array(limits.enumerated()), id: \.offset) { _, l in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(l.name).frame(width: 44, alignment: .leading)
                        LimitBar(limit: l, tint: kind.tint, height: detailed ? 6 : 4)
                        Text(UsageFormat.percent(l.usedPercent)).monospacedDigit().frame(width: 32, alignment: .trailing)
                    }
                    .font(.system(size: 9.5))
                    if detailed {
                        Text("Resets \(l.resetText())").font(.system(size: 9)).foregroundStyle(.white.opacity(0.45))
                    }
                }
                .help("Resets \(l.resetText())")
            }
        }
    }
}
