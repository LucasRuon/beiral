import AppKit
import Combine

/// When music appears in the closed notch: playing or recently paused; hidden if dismissed or if the playing app is
/// frontmost. Also tracks song changes (quick preview).
@MainActor
final class ClosedMusicService: ObservableObject {
    static let shared = ClosedMusicService()

    /// Playing now, or paused for less than the idle timeout.
    @Published private(set) var recent = false
    @Published private(set) var dismissed = false
    /// The playing app is frontmost.
    @Published private(set) var sourceInFront = false
    /// The track just changed.
    @Published private(set) var changed = false

    static let peekDuration: TimeInterval = 3

    private var cancellables = Set<AnyCancellable>()
    private var observer: Any?
    private var idleWork: DispatchWorkItem?
    private var peekWork: DispatchWorkItem?
    private var trackKey: String?
    private var playing = false
    /// Notches with the mouse over a tab: paused music must not disappear from under the cursor.
    private var holders = Set<ObjectIdentifier>()

    var present: Bool { recent && !dismissed && !(sourceInFront && Preferences.hideMusicWhenFront) }

    func start() {
        guard observer == nil else { return }
        let media = NowPlayingService.shared
        media.$isPlaying.sink { [weak self] on in MainActor.assumeIsolated { self?.playbackChanged(on) } }.store(in: &cancellables)
        media.$track.sink { [weak self] t in MainActor.assumeIsolated { self?.trackChanged(t) } }.store(in: &cancellables)
        media.$source.sink { [weak self] s in MainActor.assumeIsolated { self?.checkFront(source: s?.rawValue) } }.store(in: &cancellables)
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkFront(source: NowPlayingService.shared.source?.rawValue) }
        }
    }

    func dismiss() {
        if !dismissed { dismissed = true }
        endPeek()
    }

    func restore() { if dismissed { dismissed = false } }

    func hold(_ who: AnyObject, _ on: Bool) {
        let id = ObjectIdentifier(who)
        if on { holders.insert(id) } else if holders.remove(id) == nil { return }
        if holders.isEmpty { if !playing && recent { scheduleIdle() } }
        else { idleWork?.cancel(); idleWork = nil }
    }

    private func playbackChanged(_ on: Bool) {
        guard on != playing else { return }
        playing = on
        idleWork?.cancel(); idleWork = nil
        if on {
            if !recent { recent = true }
        } else if recent {
            scheduleIdle()
        }
    }

    /// The timeout changed in Settings while music was paused: restart with the new value.
    func timeoutChanged() { if !playing && recent { scheduleIdle() } }

    private func scheduleIdle() {
        idleWork?.cancel(); idleWork = nil
        guard holders.isEmpty else { return }
        let timeout = Preferences.inactivityTimeout
        guard timeout > 0 else { recent = false; return }
        let work = DispatchWorkItem { [weak self] in self?.recent = false }
        idleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
    }

    private func trackChanged(_ t: NowPlayingService.Track?) {
        guard let t else { trackKey = nil; endPeek(); if recent && !playing { recent = false }; return }
        let key = "\(t.title)|\(t.artist)"
        defer { trackKey = key }
        // The first track seen (newly launched app, returning player) is not a track change.
        guard let old = trackKey, old != key else { return }
        if Preferences.autoUnhide { restore() }
        guard Preferences.songPeek, recent else { return }
        changed = true
        peekWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.endPeek() }
        peekWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.peekDuration, execute: work)
    }

    private func endPeek() {
        peekWork?.cancel(); peekWork = nil
        if changed { changed = false }
    }

    private func checkFront(source: String?) {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let new = Self.isFront(source: source, front: front)
        if new != sourceInFront { sourceInFront = new }
    }

    /// MediaRemote sometimes reports the helper process ("app.helper", or Safari's WebKit process).
    nonisolated static func isFront(source: String?, front: String?) -> Bool {
        guard let source, let front else { return false }
        return source == front || source.hasPrefix(front + ".")
            || (source == "com.apple.WebKit.GPU" && front == "com.apple.Safari")
    }
}
