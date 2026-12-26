import AppKit

/// Checks the latest public release anonymously; no token or usage data is sent.
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    enum State: Equatable {
        case idle, checking, upToDate
        case available(String)
        case failed(String)
    }

    nonisolated static let repository = "LucasRuon/beiral"
    static let updateCommand = "curl -fsSL --retry 3 https://raw.githubusercontent.com/LucasRuon/beiral/main/scripts/install.sh | bash"
    nonisolated static let interval: TimeInterval = 24 * 3600

    private let defaults: UserDefaults
    private let fetch: (URLRequest) async throws -> (Data, URLResponse)

    init(defaults: UserDefaults = .standard,
         fetch: @escaping (URLRequest) async throws -> (Data, URLResponse) = UpdateChecker.download) {
        self.defaults = defaults
        self.fetch = fetch
    }

    nonisolated static func download(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let session = URLSession(configuration: configuration())
        defer { session.invalidateAndCancel() }
        return try await session.data(for: request)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var failureMessage: String?
    private var timer: Timer?

    var available: String? { if case .available(let v) = state { v } else { nil } }

    var lastCheck: Date? {
        let t = defaults.double(forKey: Pref.updateLastCheck)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    private var enabled: Bool { defaults.bool(forKey: Pref.updateCheck) }

    func start() {
        // Restore the last available version after relaunching.
        if enabled, let v = defaults.string(forKey: Pref.updateAvailable), AppVersion.isNewer(v, than: AppVersion.current) {
            state = .available(v)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        let t = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkIfDue() } }
        t.tolerance = 600
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Turning notices off hides the current notice; turning them on restores it.
    func preferenceChanged() {
        guard state != .checking else { return }
        failureMessage = nil
        if !enabled {
            state = .idle
            LiveActivityService.shared.remove("update")
        } else if let v = defaults.string(forKey: Pref.updateAvailable), AppVersion.isNewer(v, than: AppVersion.current) {
            state = .available(v)
        } else {
            checkIfDue()
        }
    }

    nonisolated static func isDue(last: Date?, now: Date) -> Bool {
        guard let last else { return true }
        // A clock moved backward must not prevent checks indefinitely.
        return abs(now.timeIntervalSince(last)) >= interval
    }

    private func checkIfDue() {
        guard enabled else { return }
        // Retry notices hidden by full screen or the lock screen on the next hourly tick.
        if let available { announce(available) }
        if Self.isDue(last: lastCheck, now: Date()) { check(manual: false) }
    }

    nonisolated static func request() -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.setValue("Beiral", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        return request
    }

    nonisolated static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        return config
    }

    nonisolated static func version(data: Data, status: Int) -> String? {
        guard status == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = object["tag_name"] as? String,
              tag.range(of: #"^v[0-9]+\.[0-9]+\.[0-9]+\z"#, options: .regularExpression) != nil else { return nil }
        return String(tag.dropFirst())
    }

    static func result(remote: String?, current: String, previous: State) -> State {
        guard let remote else {
            // A network failure must not erase an existing update notice.
            if case .available = previous { return previous }
            return .failed(String(localized: "Couldn’t check for updates. Check your internet connection and try again."))
        }
        return AppVersion.isNewer(remote, than: current) ? .available(remote) : .upToDate
    }

    nonisolated static func shouldCheck(enabled: Bool, manual: Bool, last: Date?, now: Date) -> Bool {
        enabled && (manual || isDue(last: last, now: now))
    }

    @discardableResult func check(manual: Bool = true) -> Task<Void, Never>? {
        guard state != .checking,
              Self.shouldCheck(enabled: enabled, manual: manual, last: lastCheck, now: Date()) else { return nil }
        let previous = state
        state = .checking
        failureMessage = nil
        // Attempts count toward the daily limit, including offline and rate-limited attempts.
        defaults.set(Date().timeIntervalSince1970, forKey: Pref.updateLastCheck)
        return Task {
            var remote: String?
            do {
                let (data, response) = try await fetch(Self.request())
                remote = Self.version(data: data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
            } catch { remote = nil }
            finish(remote, previous: previous)
        }
    }

    private func finish(_ remote: String?, previous: State) {
        // Discard the result if notices were turned off while the request was running.
        guard enabled else { state = .idle; return }
        state = Self.result(remote: remote, current: AppVersion.current, previous: previous)
        guard let remote else {
            failureMessage = String(localized: "Couldn’t check for updates. Check your internet connection and try again.")
            return
        }
        if case .available = state {
            defaults.set(remote, forKey: Pref.updateAvailable)
            announce(remote)
        } else {
            defaults.removeObject(forKey: Pref.updateAvailable)
        }
    }

    /// How long "Remind Me" delays the next card.
    nonisolated static let remindAfter: TimeInterval = 4 * 3600

    /// Once per version unless skipped; "Remind Me" postpones the notice.
    nonisolated static func shouldAnnounce(_ version: String, notified: String?, skipped: String?, remindAt: Double, now: Date) -> Bool {
        version != notified && version != skipped && now.timeIntervalSince1970 >= remindAt
    }

    /// Show a card below the notch; the menu and Settings still show the version.
    func announce(_ version: String, force: Bool = false) {
        let d = defaults
        // Only mark a notice as shown when it can actually be seen.
        guard force || Self.shouldAnnounce(version, notified: d.string(forKey: Pref.updateNotified), skipped: d.string(forKey: Pref.updateSkipped),
                                           remindAt: d.double(forKey: Pref.updateRemindAt), now: Date()),
              LiveActivity.Kind.update.isAllowed(master: Preferences.liveActivitiesEnabled),
              !LockScreenService.shared.isLocked, NotchManager.current?.canShow(.updates) ?? false else { return }
        if !force { d.set(version, forKey: Pref.updateNotified) }
        LiveActivityService.shared.post(
            LiveActivity(id: "update", kind: .update, symbol: "arrow.down.circle.fill", tint: .blue,
                         title: String(localized: "New version"), detail: version, progress: nil, priority: 30,
                         inlineDetail: version, card: .update(version)),
            duration: 15)
    }

    /// Copy the install command and open its explanation; updates are not installed automatically.
    func updateNow(copy: @MainActor (String) -> Void = {
        NSPasteboard.general.clearForOwnWrite()
        NSPasteboard.general.setString($0, forType: .string)
    }, showAbout: @MainActor () -> Void = { SettingsWindowController.shared.show(page: .about) }) {
        copy(Self.updateCommand)
        LiveActivityService.shared.remove("update")
        showAbout()
    }

    func remindLater(now: Date = Date()) {
        defaults.set(now.timeIntervalSince1970 + Self.remindAfter, forKey: Pref.updateRemindAt)
        defaults.removeObject(forKey: Pref.updateNotified)
        LiveActivityService.shared.remove("update")
    }

    /// Hide this version from the notch; the next version can still appear.
    func skip(_ version: String) {
        defaults.set(version, forKey: Pref.updateSkipped)
        LiveActivityService.shared.remove("update")
    }

}
