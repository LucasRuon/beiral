import Foundation

/// Forecast source. `none` is the default: nothing leaves the Mac until you choose.
enum WeatherSource: String {
    case none = "", current, city
}

enum TemperatureUnit: String, CaseIterable, Identifiable {
    case celsius, fahrenheit
    var id: String { rawValue }
    var title: String { self == .celsius ? String(localized: "Celsius (°C)") : String(localized: "Fahrenheit (°F)") }
    /// Temperatures are stored in Celsius and converted only for display.
    func text(_ celsius: Double) -> String {
        "\(Int((self == .celsius ? celsius : celsius * 9 / 5 + 32).rounded()))°"
    }
}

struct WeatherPlace: Codable, Equatable, Identifiable {
    var name: String
    /// State and country, to distinguish cities with the same name.
    var detail = ""
    var latitude: Double
    var longitude: Double

    var id: String { "\(key)|\(name)|\(detail)" }
    /// Two decimal places (about 1 km): this is what leaves the Mac.
    var key: String { String(format: "%.2f,%.2f", locale: Locale(identifier: "en_US_POSIX"), latitude, longitude) }
}

/// WMO weather codes used by Open-Meteo, in Portuguese.
struct WeatherCondition: Equatable {
    let title: String
    let symbol: String

    init(code: Int, isDay: Bool) {
        func pick(_ day: String, _ night: String) -> String { isDay ? day : night }
        (title, symbol) = switch code {
        case 0: (pick(String(localized: "Sunny"), String(localized: "Clear sky")), pick("sun.max.fill", "moon.stars.fill"))
        case 1: (pick(String(localized: "Mostly clear"), String(localized: "Mostly clear")), pick("sun.max.fill", "moon.stars.fill"))
        case 2: (String(localized: "Partly cloudy"), pick("cloud.sun.fill", "cloud.moon.fill"))
        case 3: (String(localized: "Cloudy"), "cloud.fill")
        case 45, 48: (String(localized: "Fog"), "cloud.fog.fill")
        case 51, 53, 55: (String(localized: "Drizzle"), "cloud.drizzle.fill")
        case 56, 57: (String(localized: "Freezing drizzle"), "cloud.sleet.fill")
        case 61: (String(localized: "Light rain"), "cloud.rain.fill")
        case 63: (String(localized: "Rain"), "cloud.rain.fill")
        case 65: (String(localized: "Heavy rain"), "cloud.heavyrain.fill")
        case 66, 67: (String(localized: "Freezing rain"), "cloud.sleet.fill")
        case 71, 73, 75, 77: (String(localized: "Snow"), "cloud.snow.fill")
        case 80, 81: (String(localized: "Rain showers"), pick("cloud.sun.rain.fill", "cloud.moon.rain.fill"))
        case 82: (String(localized: "Storm"), "cloud.heavyrain.fill")
        case 85, 86: (String(localized: "Snow showers"), "cloud.snow.fill")
        case 95, 96, 99: (String(localized: "Thunderstorms"), "cloud.bolt.rain.fill")
        default: (String(localized: "No description"), "cloud.fill")
        }
    }
}

/// Air quality index (US scale, 0 to 500).
enum AirQualityLevel: Int, CaseIterable {
    case good, moderate, sensitive, unhealthy, veryUnhealthy, hazardous

    init(aqi: Int) {
        self = switch aqi {
        case ...50: .good
        case ...100: .moderate
        case ...150: .sensitive
        case ...200: .unhealthy
        case ...300: .veryUnhealthy
        default: .hazardous
        }
    }
    var title: String {
        switch self {
        case .good: String(localized: "Good")
        case .moderate: String(localized: "Moderate")
        case .sensitive: String(localized: "Unhealthy (sensitive)")
        case .unhealthy: String(localized: "Unhealthy")
        case .veryUnhealthy: String(localized: "Very unhealthy")
        case .hazardous: String(localized: "Hazardous")
        }
    }
}

/// Display data. Saved to disk so the widget does not open empty.
struct WeatherSnapshot: Codable, Equatable {
    struct Hour: Codable, Equatable { var time: Date; var temperature: Double; var code: Int; var isDay: Bool }
    struct Day: Codable, Equatable {
        var date: Date
        var code: Int
        var high: Double
        var low: Double
        /// Absent near the poles, where the sun may not rise or set.
        var sunrise: Date?
        var sunset: Date?
        var rainChance: Int?
    }
    struct Air: Codable, Equatable { var aqi: Int; var pm25: Double?; var pm10: Double? }

    var placeKey: String
    var fetchedAt: Date
    /// Local time zone: displayed times belong to that location.
    var utcOffset: Int
    var temperature: Double
    var feelsLike: Double
    var code: Int
    var isDay: Bool
    var humidity: Int?
    var wind: Double?
    var hours: [Hour]
    var days: [Day]
    var air: Air?

    var timeZone: TimeZone { TimeZone(secondsFromGMT: utcOffset) ?? .current }

    func upcomingHours(after now: Date, count: Int) -> [Hour] {
        Array(hours.filter { $0.time > now }.prefix(count))
    }

    /// Today and subsequent days at the location. After midnight, a cached forecast does not show yesterday.
    func days(from now: Date) -> [Day] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)
        return days.filter { $0.date >= today }
    }

    /// The next sunrise or sunset.
    func nextSunEvent(after now: Date) -> (isSunrise: Bool, date: Date)? {
        days.flatMap { d in [d.sunrise.map { (true, $0) }, d.sunset.map { (false, $0) }].compactMap { $0 } }
            .filter { $0.1 > now }
            .min { $0.1 < $1.1 }
            .map { (isSunrise: $0.0, date: $0.1) }
    }

    func clock(_ date: Date, language: AppLanguage = .current) -> String {
        var style = Date.FormatStyle(timeZone: timeZone)
        style.locale = language.locale
        // A 12-hour clock without "AM"/"PM" would not say which half of the day it is.
        let hour: Date.FormatStyle.Symbol.Hour = language == .portuguese ? .twoDigits(amPM: .omitted)
            : .defaultDigits(amPM: .abbreviated)
        return date.formatted(style.hour(hour).minute(.twoDigits))
    }

    /// "3 PM" in English, "15h" in Portuguese.
    func hourLabel(_ date: Date, language: AppLanguage = .current) -> String {
        Self.hourLabel(date, timeZone: timeZone, language: language)
    }

    static func hourLabel(_ date: Date, timeZone: TimeZone, language: AppLanguage = .current) -> String {
        guard language == .portuguese else {
            var style = Date.FormatStyle(timeZone: timeZone)
            style.locale = language.locale
            return date.formatted(style.hour(.defaultDigits(amPM: .abbreviated)))
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return "\(calendar.component(.hour, from: date))h"
    }

    func weekday(_ date: Date) -> String {
        var style = Date.FormatStyle(timeZone: timeZone)
        style.locale = AppLanguage.current.locale
        return date.formatted(style.weekday(.abbreviated)).replacingOccurrences(of: ".", with: "").firstUpper
    }
}

/// Open-Meteo endpoints and responses (open service, no account or key required).
enum OpenMeteo {
    private static func url(_ base: String, _ items: [(String, String)]) -> URL {
        var c = URLComponents(string: base)!
        c.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        // The server reads "+" in a query as a space.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }

    private static func coordinates(_ place: WeatherPlace) -> [(String, String)] {
        let parts = place.key.split(separator: ",").map(String.init)
        return [("latitude", parts[0]), ("longitude", parts[1])]
    }

    static func forecastURL(_ place: WeatherPlace) -> URL {
        url("https://api.open-meteo.com/v1/forecast", coordinates(place) + [
            ("current", "temperature_2m,apparent_temperature,weather_code,is_day,relative_humidity_2m,wind_speed_10m"),
            ("hourly", "temperature_2m,weather_code,is_day"),
            ("daily", "weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset,precipitation_probability_max"),
            ("timezone", "auto"), ("timeformat", "unixtime"), ("forecast_days", "5"),
        ])
    }

    static func airURL(_ place: WeatherPlace) -> URL {
        url("https://air-quality-api.open-meteo.com/v1/air-quality", coordinates(place) + [("current", "us_aqi,pm2_5,pm10")])
    }

    /// City, state and country names come back in the interface language.
    static func searchURL(_ name: String, language: AppLanguage = .current) -> URL {
        url("https://geocoding-api.open-meteo.com/v1/search", [("name", name), ("count", "8"), ("language", language == .portuguese ? "pt" : "en"), ("format", "json")])
    }

    private struct Forecast: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let apparent_temperature: Double?
            let weather_code: Int
            let is_day: Int
            let relative_humidity_2m: Double?
            let wind_speed_10m: Double?
        }
        struct Hourly: Decodable { let time: [Double]; let temperature_2m: [Double?]; let weather_code: [Int?]; let is_day: [Int?] }
        struct Daily: Decodable {
            let time: [Double]
            let weather_code: [Int?]
            let temperature_2m_max: [Double?]
            let temperature_2m_min: [Double?]
            let sunrise: [Double?]?
            let sunset: [Double?]?
            let precipitation_probability_max: [Double?]?
        }
        let utc_offset_seconds: Int
        let current: Current
        let hourly: Hourly
        let daily: Daily
    }

    /// List item, or `nil` if the list is too short or the value is missing.
    private static func at<T>(_ list: [T?]?, _ i: Int) -> T? {
        guard let list, list.indices.contains(i) else { return nil }
        return list[i]
    }

    static func snapshot(forecast data: Data, air: Data?, place: WeatherPlace, now: Date) throws -> WeatherSnapshot {
        let f = try JSONDecoder().decode(Forecast.self, from: data)
        let hours = f.hourly.time.enumerated().compactMap { i, t -> WeatherSnapshot.Hour? in
            guard let temp = at(f.hourly.temperature_2m, i), let code = at(f.hourly.weather_code, i) else { return nil }
            return .init(time: Date(timeIntervalSince1970: t), temperature: temp, code: code, isDay: at(f.hourly.is_day, i) != 0)
        }
        let days = f.daily.time.enumerated().compactMap { i, t -> WeatherSnapshot.Day? in
            guard let code = at(f.daily.weather_code, i), let high = at(f.daily.temperature_2m_max, i),
                  let low = at(f.daily.temperature_2m_min, i) else { return nil }
            // The service returns 0 when there is no sunrise or sunset that day.
            func sun(_ list: [Double?]?) -> Date? { at(list, i).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil } }
            return .init(date: Date(timeIntervalSince1970: t), code: code, high: high, low: low,
                         sunrise: sun(f.daily.sunrise), sunset: sun(f.daily.sunset),
                         rainChance: at(f.daily.precipitation_probability_max, i).map { Int($0.rounded()) })
        }
        let c = f.current
        return WeatherSnapshot(placeKey: place.key, fetchedAt: now, utcOffset: f.utc_offset_seconds,
                               temperature: c.temperature_2m, feelsLike: c.apparent_temperature ?? c.temperature_2m,
                               code: c.weather_code, isDay: c.is_day != 0,
                               humidity: c.relative_humidity_2m.map { Int($0.rounded()) }, wind: c.wind_speed_10m,
                               hours: hours, days: days, air: air.flatMap(airQuality))
    }

    static func airQuality(_ data: Data) -> WeatherSnapshot.Air? {
        struct Response: Decodable {
            struct Current: Decodable { let us_aqi: Double?; let pm2_5: Double?; let pm10: Double? }
            let current: Current
        }
        guard let c = try? JSONDecoder().decode(Response.self, from: data).current, let aqi = c.us_aqi else { return nil }
        return .init(aqi: Int(aqi.rounded()), pm25: c.pm2_5, pm10: c.pm10)
    }

    static func places(_ data: Data) throws -> [WeatherPlace] {
        struct Response: Decodable {
            struct Result: Decodable { let name: String; let latitude: Double; let longitude: Double; let admin1: String?; let country: String? }
            /// The field is omitted when there are no results.
            let results: [Result]?
        }
        return try JSONDecoder().decode(Response.self, from: data).results?.map { r in
            WeatherPlace(name: r.name, detail: [r.admin1, r.country].compactMap { $0 }.filter { $0 != r.name }.joined(separator: ", "),
                         latitude: r.latitude, longitude: r.longitude)
        } ?? []
    }
}
