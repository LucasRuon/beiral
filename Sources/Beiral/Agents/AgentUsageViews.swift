import SwiftUI
import Charts

// MARK: Usage

enum UsageMetric: String, CaseIterable, Identifiable {
    // Raw values are what is saved in `agentUsageMetric`: they never change.
    case cost = "Custo", tokens = "Tokens"
    var id: String { rawValue }
    var title: String { self == .cost ? String(localized: "Cost") : String(localized: "Tokens") }
}

enum UsageStyle: String, CaseIterable, Identifiable {
    // Raw values are what is saved in `agentUsageStyle`: they never change.
    case bars = "Barras", line = "Linha", area = "Área"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bars: String(localized: "Bars")
        case .line: String(localized: "Line")
        case .area: String(localized: "Area")
        }
    }
    var symbol: String {
        switch self {
        case .bars: "chart.bar.fill"
        case .line: "chart.xyaxis.line"
        case .area: "chart.line.uptrend.xyaxis.circle.fill"
        }
    }
}

enum UsageFormat {
    /// The decimal separator is the interface's.
    static func money(_ v: Double, language: AppLanguage = .current) -> String {
        v < 10 ? String(format: String(localized: "$%.2f"), locale: language.locale, v) : String(format: String(localized: "$%.0f"), locale: language.locale, v)
    }
    static func tokens(_ n: Int, language: AppLanguage = .current) -> String {
        n >= 1_000_000_000 ? String(format: String(localized: "%.1fB"), locale: language.locale, Double(n) / 1e9)
            : n >= 1_000_000 ? String(format: String(localized: "%.1fM"), locale: language.locale, Double(n) / 1e6) : n >= 1000 ? String(format: String(localized: "%.0fK"), Double(n) / 1e3) : "\(n)"
    }
    static func percent(_ v: Double) -> String { "\(Int(v.rounded()))%" }
}

/// A thin limit bar; orange near the end.
struct LimitBar: View {
    let limit: UsageLimit
    let tint: Color
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.12))
                Capsule().fill(limit.usedPercent >= 90 ? .red : limit.usedPercent >= 75 ? .orange : tint)
                    .frame(width: max(geo.size.width * min(limit.usedPercent, 100) / 100, limit.usedPercent > 0 ? height : 0))
            }
        }
        .frame(height: height)
    }
}

struct UsageView: View {
    @ObservedObject private var usage = AgentUsage.shared
    @AppStorage("agentUsageMetric") private var metricRaw = UsageMetric.cost.rawValue
    @AppStorage("agentUsageDays") private var period = 14
    @AppStorage("agentUsageStyle") private var styleRaw = UsageStyle.bars.rawValue
    private var style: UsageStyle { UsageStyle(rawValue: styleRaw) ?? .bars }
    @State private var selected: Date?
    /// Stays `true` until the particles finish drawing the chart, once per page opening.
    @State private var drawing = true
    @AppStorage(Pref.agentChartParticles) private var particles = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var swarming: Bool { drawing && particles && !reduceMotion && style != .bars }
    @AppStorage(Pref.agentPrimary) private var primary = ""
    private var kinds: [AgentKind] { AgentKind.ordered(AgentKind.withUsage, primary: primary) }
    private var metric: UsageMetric { UsageMetric(rawValue: metricRaw) ?? .cost }
    private var shown: [DailyUsage] { AgentUsage.window(usage.days, lastDays: period) }
    private var selectedDay: Date? { selected.map { Calendar.current.startOfDay(for: $0) } }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(kinds) { k in summary(k) }
                Text("Cost estimated from list prices. Only Claude Code and Codex record tokens on the Mac.")
                    .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.4))
                Spacer(minLength: 0)
            }
            .frame(width: 190)
            VStack(alignment: .leading, spacing: 4) {
                controls
                if !shown.isEmpty { header }
                chart
            }
        }
        .onAppear { usage.refresh() }
        .onChange(of: styleRaw) { drawing = false }
    }

    private func summary(_ k: AgentKind) -> some View {
        let today = usage.total(k, lastDays: 1), all = usage.total(k, lastDays: period)
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Image(systemName: k.symbol).foregroundStyle(k.tint)
                Text(k.title).font(.system(size: 11.5, weight: .semibold))
            }
            Text("Today \(UsageFormat.money(today.cost)) · \(UsageFormat.tokens(today.tokens))")
                .font(.system(size: 10).monospacedDigit()).foregroundStyle(.white.opacity(0.75))
            Text("\(period) days \(UsageFormat.money(all.cost)) · \(UsageFormat.tokens(all.tokens))")
                .font(.system(size: 10).monospacedDigit()).foregroundStyle(.white.opacity(0.55))
        }
    }

    /// The day under the pointer; otherwise, the period's total and daily average.
    private var header: some View {
        Group {
            if let day = selectedDay {
                let parts = shown.filter { $0.day == day }
                let total = AgentUsage.sum(parts)
                let detail = parts.sorted { $0.kind.rawValue < $1.kind.rawValue }
                    .map { "\($0.kind.title) \(value($0.cost, $0.tokens))" }.joined(separator: " · ")
                Text("\(day.formatted(.dateTime.day().month(.abbreviated))): \(value(total.cost, total.tokens))"
                     + (parts.count > 1 ? "  (\(detail))" : ""))
            } else {
                let total = AgentUsage.sum(shown)
                Text("Total \(value(total.cost, total.tokens)) · average \(value(total.cost / Double(period), total.tokens / period)) per day")
            }
        }
        .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
    }

    private func value(_ cost: Double, _ tokens: Int) -> String { metric == .cost ? UsageFormat.money(cost) : UsageFormat.tokens(tokens) }

    private var controls: some View {
        HStack(spacing: 8) {
            Picker("", selection: $period) { ForEach([7, 14, 30], id: \.self) { Text("\($0) d").tag($0) } }.frame(width: 100)
            Picker("", selection: $metricRaw) { ForEach(UsageMetric.allCases) { Text($0.title).tag($0.rawValue) } }.frame(width: 110)
            Picker("", selection: $styleRaw) { ForEach(UsageStyle.allCases) { Image(systemName: $0.symbol).help($0.title).tag($0.rawValue) } }.frame(width: 90)
            Spacer(minLength: 0)
            Button { usage.refresh() } label: {
                if usage.isLoading { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
            }
            .buttonStyle(.plain).help("Recalculate")
        }
        .pickerStyle(.segmented).labelsHidden().controlSize(.small)
    }

    @ViewBuilder private var chart: some View {
        if shown.isEmpty {
            VStack { if usage.isLoading { ProgressView().controlSize(.small); Text("Reading logs…").font(.system(size: 11)) } else { Text("No usage in the last \(period) days").font(.system(size: 11)) } }
                .foregroundStyle(.white.opacity(0.5)).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Chart(style == .bars ? shown : filled) { d in
                let x: PlottableValue = .value("Day", d.day, unit: .day)
                let y: PlottableValue = .value(metric.title, metric == .cost ? d.cost : Double(d.tokens))
                switch style {
                case .bars:
                    BarMark(x: x, y: y)
                        .foregroundStyle(by: .value("Agent", d.kind.title))
                        .opacity(selectedDay == nil || selectedDay == d.day ? 1 : 0.35)
                        .cornerRadius(2)
                case .line:
                    LineMark(x: x, y: y).foregroundStyle(by: .value("Agent", d.kind.title))
                        .interpolationMethod(.monotone)
                case .area:
                    AreaMark(x: x, y: y).foregroundStyle(by: .value("Agent", d.kind.title))
                        .interpolationMethod(.monotone).opacity(0.75)
                }
                if style != .bars, selectedDay == d.day {
                    RuleMark(x: x).foregroundStyle(.white.opacity(0.25))
                }
            }
            .chartForegroundStyleScale(domain: kinds.map(\.title), range: kinds.map(\.tint))
            .chartLegend(.hidden)
            .chartPlotStyle { $0.opacity(swarming ? 0 : 1) }
            .chartOverlay { proxy in
                if swarming {
                    GeometryReader { geo in
                        if let plot = proxy.plotFrame {
                            let frame = geo[plot]
                            ParticleSwarm(curves: curves(proxy, frame), size: frame.size) {
                                withAnimation(.easeIn(duration: 0.25)) { drawing = false }
                            }
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY)
                        }
                    }
                }
            }
            // The entire period, including days without usage.
            .chartXScale(domain: domain)
            .chartXSelection(value: $selected)
            .chartYAxis {
                AxisMarks { v in
                    AxisGridLine().foregroundStyle(.white.opacity(0.1))
                    AxisValueLabel {
                        if let x = v.as(Double.self) { Text(metric == .cost ? UsageFormat.money(x) : UsageFormat.tokens(Int(x))).font(.system(size: 9)) }
                    }
                }
            }
            .chartXAxis { AxisMarks(values: .stride(by: .day, count: period > 14 ? 5 : period > 7 ? 2 : 1)) { _ in AxisValueLabel(format: .dateTime.day(), centered: true).font(.system(size: 9)) } }
        }
    }

    /// Points of each curve within the chart. In the area chart, series are stacked.
    private func curves(_ proxy: ChartProxy, _ frame: CGRect) -> [ParticleCurve] {
        var below: [Date: Double] = [:]
        return kinds.compactMap { k in
            let points = filled.filter { $0.kind == k }.compactMap { d -> CGPoint? in
                var v = metric == .cost ? d.cost : Double(d.tokens)
                if style == .area { v += below[d.day, default: 0]; below[d.day] = v }
                // Draw the data point at midday.
                let noon = Calendar.current.date(byAdding: .hour, value: 12, to: d.day) ?? d.day
                guard let x = proxy.position(forX: noon), let y = proxy.position(forY: v) else { return nil }
                return CGPoint(x: x, y: y)
            }
            return points.isEmpty ? nil : ParticleCurve(points: points, tint: k.tint)
        }
    }

    /// Line and area charts need every day: no log means zero, rather than a jump between neighboring days.
    private var filled: [DailyUsage] {
        let cal = Calendar.current, today = cal.startOfDay(for: Date())
        let present = Set(shown.map(\.kind))
        return (0..<period).reversed().flatMap { back -> [DailyUsage] in
            let day = cal.date(byAdding: .day, value: -back, to: today)!
            return self.kinds.filter(present.contains).map { k in
                shown.first { $0.kind == k && $0.day == day } ?? DailyUsage(kind: k, day: day, tokens: 0, cost: 0)
            }
        }
    }

    private var domain: ClosedRange<Date> {
        let cal = Calendar.current, today = cal.startOfDay(for: Date())
        return cal.date(byAdding: .day, value: -(period - 1), to: today)!...cal.date(byAdding: .day, value: 1, to: today)!
    }
}

// MARK: Limits

struct LimitsView: View {
    @ObservedObject private var usage = AgentUsage.shared
    @State private var hasStatusline = false
    @AppStorage(Pref.agentPrimary) private var primary = ""

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 14) {
                ForEach(AgentKind.ordered(AgentKind.withUsage, primary: primary)) { k in card(k) }
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
        // Reread while the tab is open: the session's first response may arrive now. SwiftUI cancels on exit.
        .task {
            hasStatusline = HookInstaller.statuslineInstalled()
            while !Task.isCancelled {
                usage.refreshIfOld(60)
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func card(_ kind: AgentKind) -> some View {
        let limits = usage.limits(kind)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: kind.symbol).foregroundStyle(kind.tint)
                Text(kind.title).font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 4)
                if kind == .claude, !limits.isEmpty, let date = usage.claudeUpdated {
                    Text("read \(date, style: .relative) ago").font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.4))
                }
            }
            ForEach(Array(limits.enumerated()), id: \.offset) { _, l in row(l, tint: kind.tint) }
            if limits.isEmpty { empty(kind) }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func row(_ limit: UsageLimit, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("\(limit.name) (\(limit.windowTitle))").font(.system(size: 11, weight: .medium))
                Spacer(minLength: 4)
                Text("\(UsageFormat.percent(limit.usedPercent)) used").font(.system(size: 11, weight: .semibold).monospacedDigit())
            }
            LimitBar(limit: limit, tint: tint)
            // Use a single row when it fits: both windows must be visible without scrolling.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { details(limit) }
                VStack(alignment: .leading, spacing: 1) { details(limit) }
            }
            .font(.system(size: 9.5))
        }
    }

    @ViewBuilder private func details(_ limit: UsageLimit) -> some View {
        Text("Resets \(limit.resetText())").foregroundStyle(.white.opacity(0.55)).lineLimit(1)
        if let pace = limit.paceText() {
            Text("· \(pace)").foregroundStyle(isRisk(limit) ? .orange : .white.opacity(0.55)).lineLimit(1)
        }
    }

    private func isRisk(_ l: UsageLimit) -> Bool {
        switch l.pace() {
        case .exhausted, .runsOut: true
        default: false
        }
    }

    @ViewBuilder private func empty(_ kind: AgentKind) -> some View {
        if kind == .claude {
            Text(hasStatusline
                 ? "Waiting for the first reply of a Claude Code session (only Pro and Max plans report limits)."
                 : "Claude Code only reports limits to its status line. Turn it on in Settings > Agents.")
                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.55)).fixedSize(horizontal: false, vertical: true)
            if !hasStatusline {
                Button("Open Settings") { SettingsWindowController.shared.show(page: .agents) }.buttonStyle(.link).font(.system(size: 11))
            }
        } else {
            Text(usage.isLoading ? "Reading logs…" : "No limit in recent logs. They appear after a conversation in Codex.")
                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.55)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: Overview

struct OverviewView: View {
    @ObservedObject private var usage = AgentUsage.shared
    private let periods = [(String(localized: "Today"), 1), (String(localized: "7 days"), 7), (String(localized: "30 days"), 30), (String(localized: "12 months"), 365)]
    @AppStorage(Pref.agentPrimary) private var primary = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 9) {
                GridRow {
                    Text("Agent").gridColumnAlignment(.leading)
                    Text("Limit remaining").gridColumnAlignment(.leading)
                    ForEach(periods, id: \.1) { Text($0.0) }
                }
                .font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.45))
                ForEach(AgentKind.ordered(AgentKind.withUsage, primary: primary)) { k in
                    GridRow {
                        HStack(spacing: 5) {
                            Image(systemName: k.symbol).foregroundStyle(k.tint)
                            Text(k.title).font(.system(size: 11.5, weight: .semibold))
                        }
                        remaining(k)
                        ForEach(periods, id: \.1) { total(k, $0.1) }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text("Cost estimated from list prices. The year adds up what Beiral has already read: Claude Code deletes old logs.")
                .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.4))
            Spacer(minLength: 0)
        }
        .onAppear { usage.refreshIfOld(60) }
    }

    private func total(_ kind: AgentKind, _ days: Int) -> some View {
        let t = usage.history.total(kind, lastDays: days)
        return VStack(alignment: .trailing, spacing: 1) {
            Text(UsageFormat.tokens(t.tokens)).font(.system(size: 11.5, weight: .medium).monospacedDigit())
            Text(UsageFormat.money(t.cost)).font(.system(size: 9.5).monospacedDigit()).foregroundStyle(.white.opacity(0.5))
        }
    }

    /// What remains in the most constrained window.
    @ViewBuilder private func remaining(_ kind: AgentKind) -> some View {
        if let l = usage.limits(kind).max(by: { $0.usedPercent < $1.usedPercent }) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(UsageFormat.percent(max(100 - l.usedPercent, 0))) · \(l.name.lowercased())").font(.system(size: 11).monospacedDigit())
                LimitBar(limit: l, tint: kind.tint, height: 4).frame(width: 90)
            }
        } else {
            Text("—").foregroundStyle(.white.opacity(0.35))
        }
    }
}

// MARK: Sessions

/// Model, tokens, cost, speed, context, and duration of a session.
struct StatsLine: View {
    let stats: SessionStats
    let duration: TimeInterval
    @AppStorage(Pref.agentShowSpeed) private var showSpeed = true
    @AppStorage(Pref.agentShowTokens) private var showTokens = true
    @AppStorage(Pref.agentShowDuration) private var showDuration = true
    @AppStorage(Pref.agentShowModel) private var showModel = true

    var body: some View {
        HStack(spacing: 6) {
            if showModel, let model = stats.model { Text(SessionStats.shortModel(model)).fontWeight(.semibold) }
            // Cost is calculated from tokens: show or hide both together.
            if showTokens {
                Text("\(UsageFormat.tokens(stats.tokens)) tokens")
                Text(UsageFormat.money(stats.cost))
            }
            if showSpeed, let speed = stats.speed {
                Text("\(Int(speed.rounded())) tok/s").help("Speed of the last reply")
            }
            if showDuration, duration >= 60 { Text(UsageLimit.duration(duration)) }
            if let f = stats.contextFraction {
                HStack(spacing: 4) {
                    Text("context \(Int((f * 100).rounded()))%")
                    ProgressView(value: f).tint(f > 0.8 ? .orange : .white.opacity(0.6)).frame(width: 46).scaleEffect(y: 0.6)
                }
                .help("\(UsageFormat.tokens(stats.context)) of \(UsageFormat.tokens(stats.window))")
            }
        }
        .font(.system(size: 10).monospacedDigit()).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
    }
}

struct FinishedRow: View {
    let session: FinishedSession
    let archive: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: session.agent.symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(session.agent.tint)
                .frame(width: 18)
            Text(session.project).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
            if let stats = session.stats { StatsLine(stats: stats, duration: session.duration) }
            Spacer(minLength: 4)
            Text(session.ended, format: .dateTime.day().month().hour().minute())
                .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.4))
            PillButton(String(localized: "Archive"), action: archive)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
