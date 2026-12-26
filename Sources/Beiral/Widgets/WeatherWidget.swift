import SwiftUI

/// Weather widget: now, upcoming hours, upcoming days (if wide enough), air quality, and sun.
struct WeatherWidget: View {
    /// In the Home row: omits the days column.
    var compact = false
    @ObservedObject private var service = WeatherService.shared
    @AppStorage(Pref.weatherSource) private var sourceRaw = ""
    @AppStorage(Pref.weatherCity) private var cityData = Data()
    @AppStorage(Pref.weatherUnit) private var unitRaw = TemperatureUnit.celsius.rawValue

    private var unit: TemperatureUnit { TemperatureUnit(rawValue: unitRaw) ?? .celsius }
    private var source: WeatherSource { WeatherSource(rawValue: sourceRaw) ?? .none }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Only while the widget is visible; forecast age determines whether to fetch.
            .task(id: "\(sourceRaw) \(cityData.base64EncodedString()) \(service.authorizationChanges)") {
                while !Task.isCancelled {
                    // In a separate task: closing the notch stops the loop but does not interrupt an ongoing fetch.
                    await Task { await service.refresh() }.value
                    try? await Task.sleep(for: .seconds(60))
                }
            }
    }

    @ViewBuilder private var content: some View {
        if source == .none || (source == .city && cityData.isEmpty) {
            setup
        } else if let s = service.snapshot, service.status != .locationDenied {
            forecast(s)
        } else {
            empty
        }
    }

    private var setup: some View {
        VStack(spacing: 6) {
            Image(systemName: "cloud.sun.fill").symbolRenderingMode(.multicolor).font(.system(size: 22))
            Text("Where should the forecast be from?").font(.system(size: 12, weight: .semibold))
            HStack(spacing: 6) {
                button(String(localized: "Where I Am")) { LocationProvider.shared.requestAuthorization(); service.use(.current) }
                button(String(localized: "Choose City…")) { SettingsWindowController.shared.show(page: .widgets) }
            }
            Text("The approximate position or the city is sent to Open-Meteo.")
                .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.45)).multilineTextAlignment(.center)
        }
    }

    private var empty: some View {
        VStack(spacing: 6) {
            switch service.status {
            case .locationDenied:
                message(String(localized: "No access to location."))
                HStack(spacing: 6) {
                    button(String(localized: "Open Settings")) { NSWorkspace.shared.open(AppPermission.location.settingsURL) }
                    button(String(localized: "Choose City…")) { SettingsWindowController.shared.show(page: .widgets) }
                }
            case .locationFailed:
                message(String(localized: "Couldn’t tell where the Mac is."))
                button(String(localized: "Try Again")) { Task { await service.refresh(force: true) } }
            case .failed:
                message(String(localized: "No response from the forecast service."))
                button(String(localized: "Try Again")) { Task { await service.refresh(force: true) } }
            case .idle, .loading:
                ProgressView().controlSize(.small)
                message(String(localized: "Fetching the forecast…"))
            }
        }
    }

    private func forecast(_ s: WeatherSnapshot) -> some View {
        GeometryReader { space in
            // Each hourly column needs about 36 points.
            let wide = !compact && space.size.width >= 430
            let width = wide ? space.size.width - 172 : space.size.width
            HStack(alignment: .center, spacing: 12) {
                VStack(spacing: 6) {
                    now(s)
                    hours(s, count: max(min(Int(width / 36), 8), 3))
                    footer(s)
                }
                if wide {
                    Rectangle().fill(.white.opacity(0.12)).frame(width: 1)
                    days(s).frame(width: 147)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func now(_ s: WeatherSnapshot) -> some View {
        let condition = WeatherCondition(code: s.code, isDay: s.isDay)
        let today = s.days(from: .now).first
        return HStack(spacing: 8) {
            Image(systemName: condition.symbol).symbolRenderingMode(.multicolor).font(.system(size: 22))
                .frame(width: 30)
            Text(unit.text(s.temperature)).font(.system(size: 28, weight: .medium).monospacedDigit()).fixedSize()
            VStack(alignment: .leading, spacing: 1) {
                Text(condition.title).font(.system(size: 11.5, weight: .semibold))
                Text(service.placeName).font(.system(size: 10)).foregroundStyle(.white.opacity(0.6))
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 1) {
                if let today { Text("↑\(unit.text(today.high)) ↓\(unit.text(today.low))").font(.system(size: 11).monospacedDigit()) }
                Text("Feels like \(unit.text(s.feelsLike))").font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.55))
            }
            .lineLimit(1)
        }
        .help(details(s))
    }

    private func details(_ s: WeatherSnapshot) -> String {
        var parts: [String] = []
        if let h = s.humidity { parts.append(String(localized: "Humidity \(h)%")) }
        if let w = s.wind { parts.append(unit == .celsius ? String(localized: "Wind \(Int(w.rounded())) km/h") : String(localized: "Wind \(Int((w / 1.609344).rounded())) mph")) }
        if let r = s.days(from: .now).first?.rainChance { parts.append(String(localized: "Chance of rain today \(r)%")) }
        parts.append(String(localized: "Updated at \(s.fetchedAt.formatted(date: .omitted, time: .shortened))"))
        return parts.joined(separator: " · ")
    }

    private func hours(_ s: WeatherSnapshot, count: Int) -> some View {
        HStack(spacing: 0) {
            ForEach(s.upcomingHours(after: .now, count: count), id: \.time) { h in
                VStack(spacing: 2) {
                    Text(s.hourLabel(h.time)).font(.system(size: 9)).foregroundStyle(.white.opacity(0.55))
                    Image(systemName: WeatherCondition(code: h.code, isDay: h.isDay).symbol)
                        .symbolRenderingMode(.multicolor).font(.system(size: 12)).frame(height: 14)
                    Text(unit.text(h.temperature)).font(.system(size: 10.5, weight: .medium).monospacedDigit())
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func footer(_ s: WeatherSnapshot) -> some View {
        let today = s.days(from: .now).first
        return HStack(spacing: 8) {
            if let air = s.air {
                let level = AirQualityLevel(aqi: air.aqi)
                HStack(spacing: 3) {
                    Circle().fill(color(level)).frame(width: 6, height: 6)
                    Text(compact ? "AQI \(air.aqi)" : "AQI \(air.aqi) · \(level.title)")
                }
                .help("Air quality (US index): \(level.title)")
            }
            Spacer(minLength: 0)
            if service.status == .failed || service.status == .locationFailed {
                // The cached forecast stays visible; the icon indicates it could not be refreshed.
                Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange)
                    .help("Not updated since \(s.fetchedAt.formatted(date: .omitted, time: .shortened))")
            }
            if let sunrise = today?.sunrise { sun("sunrise.fill", s.clock(sunrise), String(localized: "Sunrise")) }
            if let sunset = today?.sunset { sun("sunset.fill", s.clock(sunset), String(localized: "Sunset")) }
            Button { Task { await service.refresh(force: true) } } label: {
                Image(systemName: "arrow.clockwise").font(.system(size: 9, weight: .bold))
                    .frame(width: 16, height: 16).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.white.opacity(0.55))
            .disabled(service.status == .loading).help("Update Now")
        }
        .font(.system(size: 10).monospacedDigit())
        .lineLimit(1)
    }

    private func sun(_ symbol: String, _ time: String, _ help: String) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol).symbolRenderingMode(.multicolor)
            Text(time)
        }
        .help(help)
    }

    private func days(_ s: WeatherSnapshot) -> some View {
        VStack(spacing: 6) {
            ForEach(Array(s.days(from: .now).dropFirst().prefix(4)), id: \.date) { d in
                HStack(spacing: 6) {
                    Text(s.weekday(d.date)).frame(width: 30, alignment: .leading)
                    Image(systemName: WeatherCondition(code: d.code, isDay: true).symbol)
                        .symbolRenderingMode(.multicolor).frame(width: 18)
                    Spacer(minLength: 0)
                    Text(unit.text(d.low)).foregroundStyle(.white.opacity(0.5))
                    Text(unit.text(d.high)).frame(width: 28, alignment: .trailing)
                }
                .font(.system(size: 10.5).monospacedDigit())
                .help(WeatherCondition(code: d.code, isDay: true).title + (d.rainChance.map { String(localized: " · rain \($0)%") } ?? ""))
            }
        }
    }

    private func color(_ level: AirQualityLevel) -> Color {
        switch level {
        case .good: .green
        case .moderate: .yellow
        case .sensitive: .orange
        case .unhealthy: .red
        case .veryUnhealthy: .purple
        case .hazardous: .brown
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center)
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1).fixedSize()
                .padding(.horizontal, 9).frame(height: 22)
                .background(.white.opacity(0.14), in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
