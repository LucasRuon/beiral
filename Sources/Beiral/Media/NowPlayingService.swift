import AppKit
import Combine

/// "Now Playing" from any player via MediaRemote (see `MediaRemoteBridge`). If the bridge fails, fall back to Apple
/// Events, only for Spotify and Apple Music when already running (a `tell application` would launch the app).
@MainActor
final class NowPlayingService: ObservableObject {
    static let shared = NowPlayingService()

    struct Source: Equatable {
        static let spotify = Source(rawValue: "com.spotify.client")
        static let music = Source(rawValue: "com.apple.Music")
        let rawValue: String
        var appName: String { self == .spotify ? "Spotify" : "Music" }
        var icon: NSImage? {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: rawValue).map { NSWorkspace.shared.icon(forFile: $0.path) }
        }
        var isAppleMusic: Bool { self == .music }
    }

    struct Track: Equatable {
        var title: String
        var artist: String
        var album: String
        var duration: Double
    }

    @Published private(set) var track: Track?
    @Published private(set) var isPlaying = false
    @Published private(set) var artwork: NSImage?
    @Published private(set) var source: Source?
    /// Position from the last poll and when it was read; the view interpolates between polls.
    private var position: Double = 0
    private var positionDate = Date()
    private var rate: Double = 1
    private var artworkKey: String?
    private var bridge: MediaRemoteBridge?
    private var bridgeActive = false

    private let runner = ScriptRunner()
    private var timer: Timer?
    private var fallbackOn = false
    private var polling = false     // an AppleScript is running: do not queue another
    private var pollAgain = false   // another read was requested during the previous one
    private var appObservers: [Any] = []

    var estimatedPosition: Double {
        guard isPlaying else { return position }
        let end = (track?.duration ?? 0) > 0 ? track!.duration : .infinity
        return min(position + Date().timeIntervalSince(positionDate) * rate, end)
    }

    /// Source selected in Settings. Fixed Spotify and Music sources use only Apple Events: the bridge follows whichever
    /// app is playing system-wide, which may be another app.
    private var chosen = Preferences.mediaSource

    func start() {
        observePlayers()
        connect()
        spectrumObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsChanged() }
        }
    }

    private func settingsChanged() {
        let choice = Preferences.mediaSource
        if choice != chosen {
            chosen = choice
            reconnect()
        }
        updateSpectrum()
    }

    private func reconnect() {
        bridge?.stop(); bridge = nil
        bridgeID += 1
        bridgeActive = false; bridgeProven = false; bridgeRetry = 0
        bridgeArtwork = nil
        stopFallback()
        clear()
        connect()
    }

    private func connect() {
        if chosen == .system && MediaRemoteBridge.isAvailable {
            connectBridge()
            // If the bridge does not respond, Apple Events takes over (the bridge stays alive and takes over again on
            // response).
            let id = bridgeID
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { MainActor.assumeIsolated {
                if self.bridgeID == id && !self.bridgeActive { self.startFallback() }
            } }
        } else { startFallback() }
    }

    private var spectrumObserver: Any?

    private var bridgeID = 0
    private var bridgeRetry = 0
    /// The bridge has already reported a track. Until then, "nothing playing" may just mean MediaRemote is blocked (it
    /// returns empty data).
    private var bridgeProven = false

    private func connectBridge() {
        bridge?.stop()
        bridgeID += 1
        let id = bridgeID
        let b = MediaRemoteBridge { [weak self] event in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                if let self, self.bridgeID == id { self.handle(event) }   // ignore events from a bridge that has already been replaced
            } }
        }
        bridge = b
        b.start()
    }

    /// Delay before retrying the bridge: 1, 2, 4… up to 30 min.
    nonisolated static func bridgeRetryDelay(_ attempt: Int) -> TimeInterval { min(60 * pow(2, Double(min(attempt, 10))), 1800) }

    private func scheduleBridgeRetry() {
        guard MediaRemoteBridge.isAvailable else { return }
        let delay = Self.bridgeRetryDelay(bridgeRetry)
        bridgeRetry += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated {
            if !self.bridgeActive && self.chosen == .system { self.connectBridge() }
        } }
    }

    /// The bridge responded: use it and stop Apple Events.
    private func adoptBridge() {
        guard !bridgeActive else { return }
        bridgeActive = true
        bridgeRetry = 0
        stopFallback()
        artworkKey = nil   // reread artwork through the bridge
    }

    private func startFallback() {
        guard !fallbackOn else { return }
        fallbackOn = true
        bridgeActive = false
        poll()
    }

    private func stopFallback() {
        fallbackOn = false
        timer?.invalidate(); timer = nil
    }

    /// With Spotify and Music closed, the fallback has no timer: launching either app wakes it up.
    private func observePlayers() {
        let center = NSWorkspace.shared.notificationCenter
        appObservers = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                guard id == Source.spotify.rawValue || id == Source.music.rawValue else { return }
                MainActor.assumeIsolated { self?.poll() }
            }
        }
    }

    /// Delay before querying players again; `nil` = only when one launches.
    nonisolated static func fallbackDelay(running: Bool, playing: Bool) -> TimeInterval? {
        running ? (playing ? 1 : 5) : nil
    }

    private func schedulePoll(after delay: TimeInterval?) {
        timer?.invalidate(); timer = nil
        guard let delay else { return }
        let t = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        t.tolerance = delay / 5
        timer = t
    }

    // MARK: MediaRemote

    private func handle(_ event: MediaRemoteBridge.Event) {
        switch event {
        case .failed:
            guard bridge != nil else { return }
            bridge?.stop(); bridge = nil
            bridgeActive = false; bridgeProven = false
            startFallback()
            scheduleBridgeRetry()
        case .nothing:
            // Until the bridge is proven to work, Apple Events checks; the first track from the bridge disables it.
            guard bridgeProven else { startFallback(); return }
            adoptBridge()
            clear()
        case .state(let st):
            bridgeProven = true
            adoptBridge()
            apply(st)
        }
    }

    private func clear() {
        if track != nil { track = nil }
        if isPlaying { isPlaying = false }
        if artwork != nil { artwork = nil }
        if source != nil { source = nil }
        artworkKey = nil
        upcoming = []
        actionState = nil
        updateSpectrum()
    }

    private func apply(_ st: MediaRemoteBridge.State) {
        let t = Track(title: st.title, artist: st.artist, album: st.album, duration: st.duration)
        let src = st.bundleID.map(Source.init(rawValue:))
        let key = "\(src?.rawValue ?? "")|\(t.title)|\(t.artist)|\(t.album)"
        let trackChanged = key != artworkKey
        if track != t { track = t; upcoming = [] }
        if isPlaying != st.playing { isPlaying = st.playing }
        if source != src { source = src }
        rate = st.playing && st.rate == 0 ? 1 : st.rate
        position = st.elapsed
        // The timestamp says when `elapsed` was measured; without it, use "now".
        if let ts = st.timestamp, ts > 0, abs(Date().timeIntervalSince1970 - ts) < 3600 {
            positionDate = Date(timeIntervalSince1970: ts)
        } else { positionDate = Date() }

        if trackChanged {
            artworkKey = key
            SpectrumAnalyzer.shared.resume()
            actionState = nil
        }
        switch st.artwork {
        case .unchanged: if artwork == nil { artwork = bridgeArtwork }   // new track from the same album, or returning from "nothing playing"
        case .none: bridgeArtwork = nil; if artwork != nil { artwork = nil }
        case .base64(let b64):
            bridgeArtwork = Data(base64Encoded: b64).flatMap(NSImage.init(data:))
            artwork = bridgeArtwork
        }
        updateSpectrum()
    }

    /// Last artwork sent by the bridge (it only sends it again when it changes).
    private var bridgeArtwork: NSImage?

    /// Listen to audio only while bars are visible: stop if none are shown, if a full-screen app hides the notch, or if
    /// the screen is locked.
    func updateSpectrum() {
        SpectrumAnalyzer.shared.setActive(Self.capturesSpectrum(
            enabled: UserDefaults.standard.bool(forKey: Pref.realtimeSpectrum), playing: isPlaying,
            locked: LockScreenService.shared.isLocked, allowed: NotchManager.current?.canShow(.music) ?? true,
            bars: MusicBarsView.visibleCount))
    }

    nonisolated static func capturesSpectrum(enabled: Bool, playing: Bool, locked: Bool, allowed: Bool, bars: Int) -> Bool {
        enabled && playing && !locked && allowed && bars > 0
    }

    // MARK: Up Next (Apple Music)

    struct Upcoming: Identifiable, Equatable {
        let id: Int
        let title: String
        let artist: String
    }
    @Published private(set) var upcoming: [Upcoming] = []
    /// In shuffle mode, Music does not report what comes next.
    @Published private(set) var upcomingShuffled = false

    /// Read upcoming tracks from the current Apple Music playlist. Other players do not expose the queue.
    func refreshUpcoming() {
        guard source?.isAppleMusic == true, running(.music) else { upcoming = []; upcomingShuffled = false; return }
        let key = artworkKey
        runner.run { [runner] in
            let list = runner.musicUpcoming(limit: 8)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                if self.artworkKey == key { self.upcoming = list ?? []; self.upcomingShuffled = list == nil }
            } }
        }
    }

    private func running(_ s: Source) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: s.rawValue).isEmpty
    }

    private func poll() {
        guard fallbackOn else { return }
        guard !polling else { pollAgain = true; return }
        timer?.invalidate(); timer = nil
        let candidates = chosen.candidates.filter(running)
        guard !candidates.isEmpty else { apply(nil, from: nil); return }
        polling = true
        runner.run { [runner] in
            var results: [(Source, Snapshot)] = []
            for s in candidates {
                if let snap = runner.snapshot(of: s) { results.append((s, snap)) }
            }
            // Prefer the playing app; otherwise, the first with a track (paused).
            let pick = results.first(where: { $0.1.playing }) ?? results.first
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.polling = false
                    let again = self.pollAgain
                    self.pollAgain = false
                    guard self.fallbackOn else { return }
                    // The source changed during the read: the result belongs to another app.
                    guard candidates.allSatisfy(self.chosen.candidates.contains) else { self.poll(); return }
                    self.apply(pick?.1, from: pick?.0)
                    if again { self.poll() }
                    else { self.schedulePoll(after: Self.fallbackDelay(running: true, playing: pick?.1.playing == true)) }
                }
            }
        }
    }

    struct Snapshot: Sendable {
        var playing: Bool
        var title, artist, album: String
        var duration, position: Double
        var artworkURL: String?
    }

    private func apply(_ snap: Snapshot?, from src: Source?) {
        guard let snap, let src else {
            if track != nil { clear() }
            return
        }
        let t = Track(title: snap.title, artist: snap.artist, album: snap.album, duration: snap.duration)
        if track != t { track = t; upcoming = [] }
        if isPlaying != snap.playing { isPlaying = snap.playing }
        if source != src { source = src }
        position = snap.position
        positionDate = Date()
        rate = 1

        let key = "\(src.rawValue)|\(t.title)|\(t.artist)|\(t.album)"
        if key != artworkKey {
            artworkKey = key
            loadArtwork(src: src, url: snap.artworkURL, key: key)
            SpectrumAnalyzer.shared.resume()
            actionState = nil
        }
        updateSpectrum()
    }

    private func loadArtwork(src: Source, url: String?, key: String) {
        switch src {
        case .spotify:
            guard let s = url, let u = URL(string: s) else { artwork = nil; return }
            URLSession.shared.dataTask(with: u) { data, _, _ in
                let img = data.flatMap(NSImage.init(data:))
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    if self.artworkKey == key { self.artwork = img }
                } }
            }.resume()
        default:
            runner.run { [runner] in
                let data = runner.musicArtwork()
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    if self.artworkKey == key { self.artwork = data.flatMap(NSImage.init(data:)) }
                } }
            }
        }
    }

    // MARK: Controls

    func playPause() {
        if bridgeActive { bridge?.send("toggle") } else { command("playpause") }
        // Freeze/resume the position at the current estimated value.
        position = estimatedPosition; positionDate = Date()
        isPlaying.toggle()
        rate = isPlaying ? 1 : 0   // the progress bar resumes immediately, without waiting for the next event
        updateSpectrum()
    }
    func next() { if bridgeActive { bridge?.send("next") } else { command("next track") } }
    func previous() { if bridgeActive { bridge?.send("previous") } else { command("previous track") } }
    func seek(to seconds: Double) {
        if bridgeActive { bridge?.send("seek:\(String(format: "%.2f", seconds))") }
        else { command("set player position to \(String(format: "%.2f", seconds))") }
        position = seconds; positionDate = Date()
    }

    // MARK: Extra player action (shuffle, repeat, like)

    /// `nil`: the player does not support the selected action (or macOS denied Automation), so hide the button.
    @Published private(set) var actionState: PlayerActionState?

    /// Read state only when Automation is already granted: opening the notch never requests permission.
    func refreshAction() {
        let action = Preferences.playerAction
        guard let s = source, action.supports(s), running(s) else { setActionState(nil); return }
        let key = artworkKey
        runner.run { [runner] in
            let state: PlayerActionState?
            switch ScriptRunner.automation(of: s.rawValue) {
            case .granted: state = runner.actionState(action, of: s)
            case .notAsked: state = .unknown
            case .denied: state = nil
            }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                if self.source == s, self.artworkKey == key, Preferences.playerAction == action { self.setActionState(state) }
            } }
        }
    }

    private func setActionState(_ state: PlayerActionState?) {
        if actionState != state { actionState = state }
    }

    /// Clicking requests Automation if it has not been requested yet.
    func performAction() {
        let action = Preferences.playerAction
        guard let s = source, action.supports(s), running(s),
              let script = action.toggleScript(for: s) else { return }
        runner.run { [runner] in
            runner.execute(script)
            let state = runner.actionState(action, of: s)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                if self.source == s { self.setActionState(state) }
            } }
        }
    }

    func openSourceApp() {
        guard let s = source, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: s.rawValue) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    private func command(_ cmd: String) {
        // Only Spotify and Music accept Apple Events here; "tell application Music" with another source would open Music.
        guard let s = source, s == .spotify || s == .music, running(s) else { return }
        runner.run { [runner] in
            runner.execute("tell application \"\(s.appName)\" to \(cmd)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { MainActor.assumeIsolated { self.poll() } }
        }
    }
}

/// Runs AppleScript on a serial queue (NSAppleScript is not thread-safe and blocks).
final class ScriptRunner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Beiral.applescript", qos: .userInitiated)
    private var compiled: [String: NSAppleScript] = [:]

    func run(_ block: @escaping @Sendable () -> Void) { queue.async(execute: block) }

    @discardableResult
    func execute(_ source: String) -> NSAppleEventDescriptor? {
        let script: NSAppleScript
        if let s = compiled[source] { script = s } else {
            guard let s = NSAppleScript(source: source) else { return nil }
            var err: NSDictionary?
            s.compileAndReturnError(&err)
            compiled[source] = s
            script = s
        }
        var err: NSDictionary?
        let r = script.executeAndReturnError(&err)
        return err == nil ? r : nil
    }

    private static let sep = "\u{1F}"

    func snapshot(of s: NowPlayingService.Source) -> NowPlayingService.Snapshot? {
        let extra = s == .spotify ? " & sep & (artwork url of t)" : ""
        let durExpr = s == .spotify ? "((duration of t) / 1000)" : "(duration of t)"
        let src = """
        set sep to (ASCII character 31)
        tell application "\(s.appName)"
            if player state is stopped then return "stopped"
            set t to current track
            return (player state as text) & sep & (name of t) & sep & (artist of t) & sep & (album of t) & sep & \(durExpr) & sep & (player position)\(extra)
        end tell
        """
        guard let out = execute(src)?.stringValue, out != "stopped" else { return nil }
        let p = out.components(separatedBy: Self.sep)
        guard p.count >= 6 else { return nil }
        // Numbers use the system format (decimal comma in pt-BR).
        func num(_ x: String) -> Double { Double(x.replacingOccurrences(of: ",", with: ".")) ?? 0 }
        return .init(playing: p[0] == "playing", title: p[1], artist: p[2], album: p[3],
                     duration: num(p[4]), position: num(p[5]), artworkURL: p.count > 6 ? p[6] : nil)
    }

    /// `nil` = shuffle enabled.
    func musicUpcoming(limit: Int) -> [NowPlayingService.Upcoming]? {
        let src = """
        set sep to (ASCII character 31)
        set rec to (ASCII character 30)
        tell application "Music"
            if player state is stopped then return ""
            if shuffle enabled then return "shuffle"
            set pl to current playlist
            set idx to index of current track
            set n to count of tracks of pl
            set out to ""
            repeat with i from (idx + 1) to (idx + \(limit))
                if i > n then exit repeat
                set t to track i of pl
                set out to out & (name of t) & sep & (artist of t) & rec
            end repeat
            return out
        end tell
        """
        return Self.parseUpcoming(execute(src)?.stringValue ?? "")
    }

    static func parseUpcoming(_ out: String) -> [NowPlayingService.Upcoming]? {
        if out == "shuffle" { return nil }
        return out.components(separatedBy: "\u{1E}").filter { !$0.isEmpty }.enumerated().compactMap { i, row in
            let p = row.components(separatedBy: Self.sep)
            return p.count >= 2 ? .init(id: i, title: p[0], artist: p[1]) : nil
        }
    }

    enum Automation { case granted, notAsked, denied }

    /// Asks macOS whether the app can send Apple Events to `bundleID`, without showing a prompt.
    static func automation(of bundleID: String) -> Automation {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let desc = target.aeDesc else { return .denied }
        switch AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, false) {
        case noErr: return .granted
        case OSStatus(errAEEventWouldRequireUserConsent): return .notAsked
        default: return .denied
        }
    }

    func actionState(_ action: PlayerAction, of s: NowPlayingService.Source) -> PlayerActionState? {
        guard let script = action.stateScript(for: s), let out = execute(script)?.stringValue else { return nil }
        return PlayerActionState(script: out)
    }

    func musicArtwork() -> Data? {
        let d = execute("tell application \"Music\" to get data of artwork 1 of current track")
        return d?.data
    }
}
