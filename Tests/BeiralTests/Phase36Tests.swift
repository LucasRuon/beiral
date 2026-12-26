import Foundation
import Testing
@testable import Beiral

/// Responses in Open-Meteo format, with invented numbers. `start` is 23/12/2026 00:00 in UTC−3.
private let start = 1_797_994_800.0

private func forecastJSON(temperature: Double = 24.6) -> Data {
    let hours = (0..<48).map { start + Double($0) * 3600 }
    let days = (0..<3).map { start + Double($0) * 86_400 }
    let object: [String: Any] = [
        "utc_offset_seconds": -10_800,
        "current": ["temperature_2m": temperature, "apparent_temperature": 26.1, "weather_code": 2, "is_day": 1,
                    "relative_humidity_2m": 70, "wind_speed_10m": 12.4],
        "hourly": ["time": hours, "temperature_2m": hours.indices.map { Double($0) },
                   "weather_code": hours.indices.map { _ in 0 }, "is_day": hours.indices.map { $0 % 24 > 5 ? 1 : 0 }],
        "daily": ["time": days, "weather_code": [2, 61, 95], "temperature_2m_max": [28.0, 25.0, 22.0],
                  "temperature_2m_min": [19.0, 18.0, 17.0], "sunrise": days.map { $0 + 6 * 3600 },
                  "sunset": days.map { $0 + 18.5 * 3600 }, "precipitation_probability_max": [10, NSNull(), 90]],
    ]
    return try! JSONSerialization.data(withJSONObject: object)
}

private let airJSON = Data(#"{"current":{"us_aqi":57,"pm2_5":14.2,"pm10":20.0}}"#.utf8)
private let city = WeatherPlace(name: "Lisboa", detail: "Portugal", latitude: 38.71667, longitude: -9.13333)

private final class Requests: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [URL] = []
    var fail = false
    var cancel = false
    func add(_ u: URL) { lock.withLock { list.append(u) } }
    var all: [URL] { lock.withLock { list } }
}

@MainActor private func makeService(_ requests: Requests, _ temp: TempDir, _ d: UserDefaults,
                                    locate: @escaping @MainActor () async throws -> WeatherPlace = { throw LocationError.denied },
                                    isDenied: @escaping @MainActor () -> Bool = { false }) -> WeatherService {
    WeatherService(defaults: d, directory: temp.url, fetch: { url in
        requests.add(url)
        if requests.cancel { throw URLError(.cancelled) }
        if requests.fail { throw URLError(.notConnectedToInternet) }
        return url.host?.hasPrefix("air") == true ? airJSON : forecastJSON()
    }, locate: locate, isDenied: isDenied)
}

private func makeDefaults() -> (UserDefaults, () -> Void) {
    let domain = testSuiteName()
    let d = UserDefaults(suiteName: domain)!
    return (d, { d.removePersistentDomain(forName: domain) })
}

@Suite struct WeatherModelTests {
    @Test func serviceForecastIsParsed() throws {
        let now = Date(timeIntervalSince1970: start + 10.5 * 3600)
        let s = try OpenMeteo.snapshot(forecast: forecastJSON(), air: airJSON, place: city, now: now)
        #expect(s.temperature == 24.6 && s.humidity == 70)
        #expect(s.air == .init(aqi: 57, pm25: 14.2, pm10: 20))
        #expect(s.upcomingHours(after: now, count: 3).map(\.temperature) == [11, 12, 13])
        let next = s.upcomingHours(after: now, count: 1)[0].time
        #expect(s.hourLabel(next) == "11\u{202F}AM")
        #expect(s.hourLabel(next, language: .portuguese) == "11h")
        #expect(s.days.count == 3 && s.days[1].rainChance == nil)
        #expect(s.clock(s.days[0].sunrise!) == "6:00\u{202F}AM")
        #expect(s.clock(s.days[0].sunset!) == "6:30\u{202F}PM")
        #expect(s.weekday(s.days[0].date) == "Wed")
    }

    @Test func yesterdayDisappearsAfterMidnight() throws {
        let s = try OpenMeteo.snapshot(forecast: forecastJSON(), air: nil, place: city, now: Date(timeIntervalSince1970: start))
        #expect(s.days(from: Date(timeIntervalSince1970: start + 86_400 + 60)).map(\.code) == [61, 95])
        #expect(s.air == nil)
    }

    @Test func nextSolarEventIsCalculated() throws {
        let s = try OpenMeteo.snapshot(forecast: forecastJSON(), air: nil, place: city, now: .now)
        let noon = s.nextSunEvent(after: Date(timeIntervalSince1970: start + 12 * 3600))
        #expect(noon?.isSunrise == false && noon?.date == Date(timeIntervalSince1970: start + 18.5 * 3600))
        let night = s.nextSunEvent(after: Date(timeIntervalSince1970: start + 20 * 3600))
        #expect(night?.isSunrise == true && night?.date == Date(timeIntervalSince1970: start + 30 * 3600))
    }

    @Test func brokenResponseIsNotConverted() {
        #expect(throws: (any Error).self) { try OpenMeteo.snapshot(forecast: Data("{}".utf8), air: nil, place: city, now: .now) }
        #expect(OpenMeteo.airQuality(Data(#"{"current":{"us_aqi":null}}"#.utf8)) == nil)
    }

    @Test func onlyRoundedCoordinatesLeaveTheApp() {
        let u = OpenMeteo.forecastURL(city).absoluteString
        #expect(u.contains("latitude=38.72&longitude=-9.13&"))
        #expect(!u.contains("38.71667"))
        #expect(OpenMeteo.searchURL("A+B").absoluteString.contains("name=A%2BB"))
    }

    @Test func citySearchFindsMatches() throws {
        let data = Data(#"{"results":[{"name":"Lisboa","latitude":38.7,"longitude":-9.1,"admin1":"Lisboa","country":"Portugal"}]}"#.utf8)
        #expect(try OpenMeteo.places(data) == [WeatherPlace(name: "Lisboa", detail: "Portugal", latitude: 38.7, longitude: -9.1)])
        #expect(try OpenMeteo.places(Data(#"{"generationtime_ms":1}"#.utf8)).isEmpty)
    }

    @Test func hookTextsAreGenerated() {
        #expect(TemperatureUnit.celsius.text(24.6) == "25°")
        #expect(TemperatureUnit.fahrenheit.text(24.6) == "76°")
        #expect(WeatherCondition(code: 0, isDay: false).symbol == "moon.stars.fill")
        #expect(WeatherCondition(code: 95, isDay: true).title == "Thunderstorms")
        #expect([0, 50, 51, 150, 151, 301].map { AirQualityLevel(aqi: $0) }
                == [.good, .good, .moderate, .sensitive, .unhealthy, .hazardous])
    }

    @Test func weatherStartsDisabled() {
        #expect(Preferences.factory[WidgetKind.weather.prefKey] as? Bool == false)
        #expect(Preferences.factory[WidgetKind.pulse.prefKey] as? Bool == true)
        #expect(Preferences.factory[Pref.weatherSource] as? String == "")
    }
}

@MainActor @Suite struct WeatherServiceTests {
    @Test func nothingIsEmittedWithoutAnEnabledWidgetAndSource() async {
        let (d, clean) = makeDefaults(); defer { clean() }
        let temp = TempDir(), requests = Requests()
        let service = makeService(requests, temp, d)
        service.choose(city)
        await service.refresh(force: true)
        d.set(true, forKey: WidgetKind.weather.prefKey)
        service.use(.none)
        await service.refresh(force: true)
        #expect(requests.all.isEmpty)
    }

    @Test func searchCachesResultsAndRespectsTheirAge() async {
        let (d, clean) = makeDefaults(); defer { clean() }
        let temp = TempDir(), requests = Requests()
        d.set(true, forKey: WidgetKind.weather.prefKey)
        let service = makeService(requests, temp, d)
        service.choose(city)
        let now = Date(timeIntervalSince1970: start)
        await service.refresh(now: now)
        #expect(service.snapshot?.air?.aqi == 57 && requests.all.count == 2)
        await service.refresh(now: now.addingTimeInterval(60))
        #expect(requests.all.count == 2)
        // On reopening, the app shows the last forecast without fetching.
        #expect(makeService(requests, temp, d).snapshot?.placeKey == city.key)
        await service.refresh(now: now.addingTimeInterval(WeatherService.maxAge))
        #expect(requests.all.count == 4)
    }

    @Test func failureKeepsTheForecastAndDelaysRetry() async {
        let (d, clean) = makeDefaults(); defer { clean() }
        let temp = TempDir(), requests = Requests()
        d.set(true, forKey: WidgetKind.weather.prefKey)
        let service = makeService(requests, temp, d)
        service.choose(city)
        let now = Date(timeIntervalSince1970: start)
        await service.refresh(now: now)
        requests.fail = true
        let later = now.addingTimeInterval(WeatherService.maxAge)
        await service.refresh(now: later)
        #expect(service.status == .failed && service.snapshot != nil)
        let count = requests.all.count
        await service.refresh(now: later.addingTimeInterval(60))
        #expect(requests.all.count == count)
    }

    @Test func cancelledSearchDoesNotCountAsFailure() async {
        let (d, clean) = makeDefaults(); defer { clean() }
        let temp = TempDir(), requests = Requests()
        d.set(true, forKey: WidgetKind.weather.prefKey)
        let service = makeService(requests, temp, d)
        service.choose(city)
        requests.cancel = true
        await service.refresh()
        #expect(service.status == .idle && service.snapshot == nil)
        requests.cancel = false
        await service.refresh()
        #expect(service.snapshot != nil)
    }

    @Test func disablingDeletesTheFile() async {
        let (d, clean) = makeDefaults(); defer { clean() }
        let temp = TempDir(), requests = Requests()
        d.set(true, forKey: WidgetKind.weather.prefKey)
        let service = makeService(requests, temp, d)
        service.choose(city)
        await service.refresh()
        #expect(FileManager.default.fileExists(atPath: temp.path("weather.json")))
        service.use(.none)
        #expect(service.snapshot == nil && !FileManager.default.fileExists(atPath: temp.path("weather.json")))
    }

    @Test func deniedLocationIsHandled() async {
        let (d, clean) = makeDefaults(); defer { clean() }
        let temp = TempDir(), requests = Requests()
        d.set(true, forKey: WidgetKind.weather.prefKey)
        let service = makeService(requests, temp, d)
        service.use(.current)
        await service.refresh()
        #expect(service.status == .locationDenied && requests.all.isEmpty)
    }

    @Test func revokedAccessDoesNotUseTheSavedLocation() async {
        let (d, clean) = makeDefaults(); defer { clean() }
        let temp = TempDir(), requests = Requests()
        d.set(true, forKey: WidgetKind.weather.prefKey)
        var denied = false
        let service = makeService(requests, temp, d, locate: { city }, isDenied: { denied })
        service.use(.current)
        let now = Date(timeIntervalSince1970: start)
        await service.refresh(now: now)
        denied = true
        await service.refresh(force: true, now: now.addingTimeInterval(60))
        #expect(requests.all.count == 2 && service.status == .locationDenied && service.snapshot == nil)
        #expect(!FileManager.default.fileExists(atPath: temp.path("weather.json")))
        // Access restored: fetching does not wait the 5 minutes.
        denied = false
        service.authorizationChanged()
        await service.refresh(now: now.addingTimeInterval(120))
        #expect(service.snapshot != nil && service.status == .idle)
    }

    @Test func warningDisappearsWhenLocationReturns() async {
        let (d, clean) = makeDefaults(); defer { clean() }
        let temp = TempDir(), requests = Requests()
        d.set(true, forKey: WidgetKind.weather.prefKey)
        var fail = false
        let service = makeService(requests, temp, d, locate: {
            if fail { throw LocationError.unavailable }
            return city
        })
        service.use(.current)
        let now = Date(timeIntervalSince1970: start)
        await service.refresh(now: now)
        fail = true
        await service.refresh(force: true, now: now.addingTimeInterval(60))
        #expect(service.status == .locationFailed)
        fail = false
        // After the retry delay, while the forecast is still recent.
        await service.refresh(now: now.addingTimeInterval(60 + WeatherService.retryAfter))
        #expect(service.status == .idle && requests.all.count == 2)
    }

    @Test func disabledWidgetForgetsItsPosition() async {
        let (d, clean) = makeDefaults(); defer { clean() }
        let temp = TempDir(), requests = Requests()
        d.set(true, forKey: WidgetKind.weather.prefKey)
        let service = makeService(requests, temp, d)
        service.choose(city)
        await service.refresh()
        service.forget()
        #expect(service.snapshot == nil && !FileManager.default.fileExists(atPath: temp.path("weather.json")))
    }

    @Test func approximateLocationIsUsed() async {
        let (d, clean) = makeDefaults(); defer { clean() }
        let temp = TempDir(), requests = Requests()
        d.set(true, forKey: WidgetKind.weather.prefKey)
        let service = makeService(requests, temp, d) { city }
        service.use(.current)
        await service.refresh()
        #expect(service.snapshot?.placeKey == "38.72,-9.13" && service.placeName == "Current location")
    }
}
