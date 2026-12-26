import AppKit
import Combine

/// Quando a música fica no notch fechado: tocando, ou pausada há pouco; some se você a dispensou
/// ou se o app que toca está na frente. Também marca a troca de faixa (visualização rápida).
@MainActor
final class ClosedMusicService: ObservableObject {
    static let shared = ClosedMusicService()

    /// Tocando agora, ou pausada há menos que o tempo de inatividade.
    @Published private(set) var recent = false
    @Published private(set) var dismissed = false
    /// O app que está tocando é o da frente.
    @Published private(set) var sourceInFront = false
    /// A faixa acabou de mudar.
    @Published private(set) var changed = false

    static let peekDuration: TimeInterval = 3

    private var cancellables = Set<AnyCancellable>()
    private var observer: Any?
    private var idleWork: DispatchWorkItem?
    private var peekWork: DispatchWorkItem?
    private var trackKey: String?
    private var playing = false
    /// Notches com o mouse numa aba: a música pausada não some debaixo do cursor.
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

    /// O prazo mudou nos Ajustes com a música já pausada: recomeça com o novo.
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
        // A primeira faixa vista (app recém-aberto, player que voltou) não é troca.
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

    /// O MediaRemote às vezes informa o processo auxiliar ("app.helper", ou o do WebKit no Safari).
    nonisolated static func isFront(source: String?, front: String?) -> Bool {
        guard let source, let front else { return false }
        return source == front || source.hasPrefix(front + ".")
            || (source == "com.apple.WebKit.GPU" && front == "com.apple.Safari")
    }
}
