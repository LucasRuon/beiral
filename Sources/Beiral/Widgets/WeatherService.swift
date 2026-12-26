import CoreLocation
import Foundation

/// Previsão do widget Clima. Só busca com o widget ligado, uma origem escolhida e o widget à vista.
@MainActor
final class WeatherService: ObservableObject {
    static let shared = WeatherService()

    enum Status: Equatable {
        case idle, loading, failed, locationDenied, locationFailed
    }

    /// Idade a partir da qual a previsão é buscada de novo; depois de uma falha, a espera é menor.
    nonisolated static let maxAge: TimeInterval = 30 * 60
    nonisolated static let retryAfter: TimeInterval = 5 * 60
    private nonisolated static let file = "weather"

    @Published private(set) var snapshot: WeatherSnapshot?
    @Published private(set) var status = Status.idle
    /// Muda com a resposta do macOS sobre a localização: o widget à vista busca na hora.
    @Published private(set) var authorizationChanges = 0

    private let defaults: UserDefaults
    private let directory: URL
    private let fetch: @Sendable (URL) async throws -> Data
    private let locate: @MainActor () async throws -> WeatherPlace
    private let isDenied: @MainActor () -> Bool

    private var lastFailure: Date?
    private var fix: (place: WeatherPlace, date: Date)?
    /// Muda quando a origem muda: a resposta de uma busca antiga é descartada.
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

    /// Origem trocada ou apagada: a previsão do lugar anterior sai da tela e do disco.
    func sourceChanged() {
        reset()
        if !(source == .city && city?.key == snapshot?.placeKey) { discardSnapshot() }
    }

    /// Widget desligado: nada do lugar fica em memória nem em disco.
    func forget() {
        reset()
        discardSnapshot()
    }

    /// O macOS respondeu (ou mudou de ideia): a espera depois de uma falha deixa de valer.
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

    /// Chamado enquanto o widget está à vista. `force` é o botão de atualizar.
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
                // Consultar não custa nada: sem acesso, nem a posição guardada é usada.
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
            // A posição voltou e a previsão ainda vale: o aviso de antes sai.
            if status == .locationFailed || status == .locationDenied { status = .idle }
            return
        }
        status = .loading
        do {
            // A qualidade do ar é um extra: sem ela a previsão continua valendo.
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
            // Fechar o notch no meio da busca a cancela: não é falha, e a próxima abertura tenta na hora.
            guard !Task.isCancelled, !(error is CancellationError), (error as? URLError)?.code != .cancelled else {
                status = .idle
                return
            }
            lastFailure = now
            status = .failed
        }
    }

    /// Busca de cidade, a pedido de quem digita nos Ajustes.
    func search(_ name: String) async throws -> [WeatherPlace] {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count >= 2 else { return [] }
        return try OpenMeteo.places(try await fetch(OpenMeteo.searchURL(name)))
    }

    /// Sem cache em disco: a URL leva as coordenadas.
    private nonisolated static let session = URLSession(configuration: .ephemeral)

    @Sendable nonisolated static func download(_ url: URL) async throws -> Data {
        var r = URLRequest(url: url, timeoutInterval: 10)
        // Nome genérico: o padrão do URLSession levaria o nome do app e a versão do sistema.
        r.setValue("weather-client", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: r)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}

enum LocationError: Error, Equatable { case denied, unavailable }

/// Localização aproximada do Mac, pedida só quando você escolhe usá-la.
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

    /// Faz o macOS perguntar, se ainda não perguntou.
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
            // Sem resposta (pergunta ignorada ou Wi-Fi desligado), quem espera não fica preso.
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
        // Fora deste ciclo: o serviço pode ainda estar sendo criado.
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
