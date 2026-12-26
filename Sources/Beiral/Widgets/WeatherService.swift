import CoreLocation
import Foundation

/// Weather widget forecast. Fetches only when enabled, with a source selected and the widget visible.
@MainActor
final class WeatherService: ObservableObject {
    static let shared = WeatherService()

    enum Status: Equatable {
        case idle, loading, failed, locationDenied, locationFailed
    }

    /// Age at which the forecast is fetched again; the wait is shorter after a failure.
    nonisolated static let maxAge: TimeInterval = 30 * 60
    nonisolated static let retryAfter: TimeInterval = 5 * 60
    private nonisolated static let file = "weather"

    @Published private(set) var snapshot: WeatherSnapshot?
    @Published private(set) var status = Status.idle
    /// Changes when macOS responds about location access: a visible widget fetches immediately.
    @Published private(set) var authorizationChanges = 0

    private let defaults: UserDefaults
    private let directory: URL
    private let fetch: @Sendable (URL) async throws -> Data
    private let locate: @MainActor () async throws -> WeatherPlace
    private let isDenied: @MainActor () -> Bool

    private var lastFailure: Date?
    private var fix: (place: WeatherPlace, date: Date)?
    /// Changes with the source: responses from older fetches are discarded.
    private var generation = 0
    private var running = false

    init(defaults: UserDefaults = .standard, directory: URL = JSONStore.directory,
         fetch: @escaping @Sendable (URL) async throws -> Data = WeatherService.download,
         locate: @escaping @MainActor () async throws -> WeatherPlace = { try await LocationProvider.shared.current() },
         isDenied: @escaping @MainActor () -> Bool = { LocationProvider.shared.isDenied }) {
        self.defaults = defaults
        self.directory = directory
        self.fetch = fetch
        self.locate = locate
        self.isDenied = isDenied
        snapshot = JSONStore.load(Self.file, in: directory)
    }

    var source: WeatherSource { WeatherSource(rawValue: defaults.string(forKey: Pref.weatherSource) ?? "") ?? .none }

    var city: WeatherPlace? {
        defaults.data(forKey: Pref.weatherCity).flatMap { try? JSONDecoder().decode(WeatherPlace.self, from: $0) }
    }

    var placeName: String {
        switch source {
        case .city: city?.name ?? ""
        case .current: String(localized: "Current location")
        case .none: ""
        }
    }

    func use(_ source: WeatherSource) {
        defaults.set(source.rawValue, forKey: Pref.weatherSource)
        sourceChanged()
    }

    func choose(_ place: WeatherPlace) {
        defaults.set(try? JSONEncoder().encode(place), forKey: Pref.weatherCity)
        use(.city)
    }

    /// Source changed or cleared: removes the previous location's forecast from the screen and disk.
    func sourceChanged() {
        reset()
        if !(source == .city && city?.key == snapshot?.placeKey) { discardSnapshot() }
    }

    /// Widget disabled: no location data remains in memory or on disk.
    func forget() {
        reset()
        discardSnapshot()
    }

    /// macOS responded (or changed its mind): the retry delay no longer applies.
    func authorizationChanged() {
        lastFailure = nil
        authorizationChanges += 1
    }

    private func reset() {
        generation += 1
        running = false
        lastFailure = nil
        fix = nil
        status = .idle
    }

    private func discardSnapshot() {
        snapshot = nil
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(Self.file).json"))
    }

    nonisolated static func needsRefresh(_ snapshot: WeatherSnapshot?, key: String, now: Date, lastFailure: Date?) -> Bool {
        if let lastFailure, now.timeIntervalSince(lastFailure) < retryAfter { return false }
        guard let snapshot, snapshot.placeKey == key else { return true }
        return now.timeIntervalSince(snapshot.fetchedAt) >= maxAge
    }

    /// Called while the widget is visible. `force` is the refresh button.
    func refresh(force: Bool = false, now: Date = .now) async {
        guard !running, defaults.bool(forKey: WidgetKind.weather.prefKey), source != .none else { return }
        running = true
        let mine = generation
        defer { if mine == generation { running = false } }

        let place: WeatherPlace
        do {
            switch source {
            case .city:
                guard let city else { return }
                place = city
            case .current:
                // Checking is free: without access, even the cached location is unused.
                if isDenied() {
                    fix = nil
                    discardSnapshot()
                    status = .locationDenied
                    return
                }
                if !force, let fix, now.timeIntervalSince(fix.date) < Self.maxAge {
                    place = fix.place
                } else {
                    if !force, let lastFailure, now.timeIntervalSince(lastFailure) < Self.retryAfter { return }
                    if snapshot == nil { status = .loading }
                    place = try await locate()
                    guard mine == generation else { return }
                    fix = (place, now)
                }
            case .none: return
            }
        } catch {
            guard mine == generation else { return }
            lastFailure = now
            status = error as? LocationError == .denied ? .locationDenied : .locationFailed
            return
        }

        guard force || Self.needsRefresh(snapshot, key: place.key, now: now, lastFailure: lastFailure) else {
            // Location is available again and the forecast is still valid: clears the previous warning.
            if status == .locationFailed || status == .locationDenied { status = .idle }
            return
        }
        status = .loading
        do {
            // Air quality is optional: the forecast remains valid without it.
            async let air = try? fetch(OpenMeteo.airURL(place))
            let forecast = try await fetch(OpenMeteo.forecastURL(place))
            let new = try OpenMeteo.snapshot(forecast: forecast, air: await air, place: place, now: now)
            guard mine == generation else { return }
            snapshot = new
            lastFailure = nil
            status = .idle
            JSONStore.save(new, as: Self.file, in: directory)
        } catch {
            guard mine == generation else { return }
            // Closing the notch during a fetch cancels it: this is not a failure; reopening retries immediately.
            guard !Task.isCancelled, !(error is CancellationError), (error as? URLError)?.code != .cancelled else {
                status = .idle
                return
            }
            lastFailure = now
            status = .failed
        }
    }

    /// City search requested by someone typing in Settings.
    func search(_ name: String) async throws -> [WeatherPlace] {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count >= 2 else { return [] }
        return try OpenMeteo.places(try await fetch(OpenMeteo.searchURL(name)))
    }

    /// No disk cache: the URL contains coordinates.
    private nonisolated static let session = URLSession(configuration: .ephemeral)

    @Sendable nonisolated static func download(_ url: URL) async throws -> Data {
        var r = URLRequest(url: url, timeoutInterval: 10)
        // Generic name: URLSession's default would include the app name and system version.
        r.setValue("weather-client", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: r)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}

enum LocationError: Error, Equatable { case denied, unavailable }

/// Approximate Mac location, requested only when you choose to use it.
@MainActor
final class LocationProvider: NSObject, @preconcurrency CLLocationManagerDelegate {
    static let shared = LocationProvider()

    private let manager = CLLocationManager()
    private var waiting: [CheckedContinuation<WeatherPlace, Error>] = []
    private var timeout: Task<Void, Never>?

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyReduced
    }

    var authorization: CLAuthorizationStatus { manager.authorizationStatus }
    var isDenied: Bool { authorization == .denied || authorization == .restricted }

    /// Makes macOS ask for permission if it has not already.
    func requestAuthorization() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    }

    func current() async throws -> WeatherPlace {
        switch manager.authorizationStatus {
        case .denied, .restricted: throw LocationError.denied
        default: break
        }
        return try await withCheckedThrowingContinuation { c in
            waiting.append(c)
            guard waiting.count == 1 else { return }
            if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
            else { manager.requestLocation() }
            // Without a response (prompt ignored or Wi-Fi off), the caller does not remain stuck waiting.
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                self?.finish(.failure(LocationError.unavailable))
            }
        }
    }

    private func finish(_ result: Result<WeatherPlace, Error>) {
        timeout?.cancel()
        let all = waiting
        waiting = []
        for c in all { c.resume(with: result) }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        // Outside this cycle: the service may still be initializing.
        Task { @MainActor in WeatherService.shared.authorizationChanged() }
        guard !waiting.isEmpty else { return }
        switch manager.authorizationStatus {
        case .notDetermined: break
        case .denied, .restricted: finish(.failure(LocationError.denied))
        default: manager.requestLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let c = locations.last?.coordinate else { return }
        finish(.success(WeatherPlace(name: String(localized: "Current location"), latitude: c.latitude, longitude: c.longitude)))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let denied = (error as? CLError)?.code == .denied
        finish(.failure(denied ? LocationError.denied : LocationError.unavailable))
    }
}
