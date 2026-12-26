import AppKit
import SwiftUI

/// Acompanha o bloqueio da sessão: pede a música e os widgets sobre a tela de bloqueio (`LockScreenOverlay`)
/// e, ao desbloquear, mostra o cadeado abrindo no notch e toca um som.
@MainActor
final class LockScreenService {
    static let shared = LockScreenService()
    private(set) var isLocked = false
    private var started = false

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        let c = DistributedNotificationCenter.default()
        c.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didLock() }
        }
        c.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didUnlock() }
        }
        LockScreenOverlay.shared.start()
        if Self.sessionIsLocked == true { didLock(sound: false) }   // o app abriu já bloqueado
    }

    /// O que o sistema diz sobre a sessão; `nil` quando ele não diz nada.
    static var sessionIsLocked: Bool? {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool
    }

    func didLock(sound: Bool = true) {
        guard !isLocked else { return }
        isLocked = true
        if sound { Self.play(Preferences.lockSoundName) }
        NowPlayingService.shared.updateSpectrum()
        LockScreenOverlay.shared.update()
    }

    func didUnlock() {
        guard isLocked else { return }
        isLocked = false
        LockScreenOverlay.shared.update()
        NowPlayingService.shared.updateSpectrum()
        Self.play(Preferences.unlockSoundName)
        if Preferences.unlockAnimation {
            LiveActivityService.shared.post(
                LiveActivity(id: "unlock", kind: .unlock, symbol: "lock.open.fill", tint: .white,
                             title: String(localized: "Unlocked"), detail: String(localized: "open.state", defaultValue: "Open"), progress: nil, priority: 70),
                duration: 2.2)
        }
    }

    /// Som do próprio macOS, escolhido nos Ajustes (nada embutido no app).
    private static func play(_ name: String) {
        SystemSounds.wanted(name, enabled: Preferences.unlockSound).flatMap { NSSound(named: $0) }?.play()
    }
}
