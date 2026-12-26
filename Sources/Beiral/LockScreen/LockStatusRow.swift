import SwiftUI

/// A small status row widget.
struct LockStatusItem: Identifiable, Equatable {
    let id: LockStatus
    let symbol: String
    let value: String
    let help: String
}

/// Data read by the status row. Only show what the app already has: never request permissions or keys on the lock
/// screen.
@MainActor
final class LockStatusModel: ObservableObject {
    @Published private(set) var headset: Int?
    private var task: Task<Void, Never>?

    static func isOn(_ s: LockStatus, _ d: UserDefaults = .standard) -> Bool { d.bool(forKey: s.key) }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            // The window may disappear without `onDisappear`: the loop ends with the model.
            while !Task.isCancelled, self != nil {
                if Self.isOn(.audioBattery) { self?.headset = AccessoryBattery.headsets().first?.level }
                if Self.isOn(.aiUsage), Preferences.agentsEnabled { AgentUsage.shared.refreshIfOld() }
                // Only with a selected city: using location could trigger a macOS prompt here.
                if LockStatus.allCases.contains(where: { $0.needsWeather && Self.isOn($0) }), WeatherService.shared.source == .city {
                    await WeatherService.shared.refresh()
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func stop() { task?.cancel(); task = nil }

    func items(now: Date, event: DayEvent?, timers: [NotchTimer]) -> [LockStatusItem] {
        let defaults = UserDefaults.standard
        let weather = defaults.bool(forKey: WidgetKind.weather.prefKey) && WeatherService.shared.source != .none
            ? WeatherService.shared.snapshot : nil
        let unit = TemperatureUnit(rawValue: defaults.string(forKey: Pref.weatherUnit) ?? "") ?? .celsius
        var usage: Double?
        if Preferences.agentsEnabled {
            usage = AgentKind.withUsage.filter(Preferences.agentEnabled)
                .flatMap { AgentUsage.shared.limits($0, now: now) }.map(\.usedPercent).max()
        }
        return Self.items(on: LockStatus.allCases.filter { Self.isOn($0) }, now: now, event: event, timers: timers,
                          usage: usage, headset: headset, mac: BatteryMonitor.read().map { ($0.percent, $0.charging) },
                          weather: weather, unit: unit)
    }

    static func items(on: [LockStatus], now: Date, event: DayEvent?, timers: [NotchTimer], usage: Double?, headset: Int?,
                      mac: (percent: Int, charging: Bool)?, weather: WeatherSnapshot?, unit: TemperatureUnit) -> [LockStatusItem] {
        let weather = weather.flatMap { now.timeIntervalSince($0.fetchedAt) < LockStatus.weatherMaxAge ? $0 : nil }
        return on.compactMap { s in
            func item(_ symbol: String, _ value: String, _ help: String? = nil) -> LockStatusItem {
                LockStatusItem(id: s, symbol: symbol, value: value, help: help ?? s.title)
            }
            switch s {
            case .event:
                guard let event, let start = event.start else { return nil }
                // Omit the title: VoiceOver would read it while the screen is locked.
                return item("calendar", NextEvent.when(start: start, now: now))
            case .timer:
                // Whichever ends first.
                guard let t = timers.filter({ $0.isRunning && !$0.isStopwatch && !$0.isFinished && $0.value(at: now) > 0 })
                    .min(by: { $0.value(at: now) < $1.value(at: now) }) else { return nil }
                return item("timer", t.clock(at: now), t.name)
            case .aiUsage:
                return usage.map { item("sparkles", UsageFormat.percent($0), String(localized: "Highest AI limit in use")) }
            case .audioBattery:
                return headset.map { item("headphones", "\($0)%") }
            case .macBattery:
                return mac.map { item($0.charging ? "battery.100percent.bolt" : BatteryMonitor.batterySymbol($0.percent), "\($0.percent)%") }
            case .weather:
                return weather.map {
                    let c = WeatherCondition(code: $0.code, isDay: $0.isDay)
                    return item(c.symbol, unit.text($0.temperature), c.title)
                }
            case .sun:
                guard let weather, let sun = weather.nextSunEvent(after: now) else { return nil }
                return item(sun.isSunrise ? "sunrise.fill" : "sunset.fill", weather.clock(sun.date),
                            sun.isSunrise ? String(localized: "Sunrise") : String(localized: "Sunset"))
            case .air:
                return weather?.air.map { item("aqi.medium", "\($0.aqi)", String(localized: "Air: \(AirQualityLevel(aqi: $0.aqi).title)")) }
            }
        }
    }
}

/// Small pills, four per row.
struct LockStatusRow: View {
    let items: [LockStatusItem]
    static let perRow = 4

    var body: some View {
        VStack(spacing: 6) {
            ForEach(Array(stride(from: 0, to: items.count, by: Self.perRow)), id: \.self) { start in
                HStack(spacing: 6) {
                    ForEach(items[start..<min(start + Self.perRow, items.count)]) { item in
                        HStack(spacing: 4) {
                            Image(systemName: item.symbol).symbolRenderingMode(.hierarchical)
                            Text(item.value).monospacedDigit().lineLimit(1)
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .modifier(LockCardBackground(radius: 14))
                        .help(item.help)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(item.help): \(item.value)")
                    }
                }
            }
        }
    }
}

/// Sessions shown over the lock screen. Only project name and status: requests, commands and responses never appear
/// on the lock screen.
enum LockAgents {
    static let limit = 3

    static func shown(_ sessions: [AgentSession]) -> [AgentSession] {
        Array(sessions.filter { $0.state == .working || $0.state == .waiting }
            // Sessions waiting for you come first.
            .sorted { ($0.state == .waiting ? 0 : 1, $1.lastEvent) < ($1.state == .waiting ? 0 : 1, $0.lastEvent) }
            .prefix(limit))
    }

    static func title(_ s: AgentSession, privacy: Bool) -> String { privacy ? s.kind.title : s.project }
}

struct LockAgentList: View {
    let sessions: [AgentSession]
    let now: Date
    @AppStorage(Pref.agentPrivacy) private var privacy = false
    @AppStorage(Pref.agentShowDuration) private var showDuration = true

    var body: some View {
        VStack(spacing: 7) {
            ForEach(sessions) { s in
                HStack(spacing: 8) {
                    Image(systemName: s.kind.symbol).frame(width: 20).foregroundStyle(s.kind.tint)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(LockAgents.title(s, privacy: privacy)).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        Text(s.state.title).font(.system(size: 10.5)).foregroundStyle(s.state == .waiting ? .orange : .secondary)
                    }
                    Spacer(minLength: 6)
                    if showDuration, s.state == .working, let since = s.workingSince {
                        Text(TimerDuration.clock(max(now.timeIntervalSince(since), 0).rounded(.down)))
                            .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
