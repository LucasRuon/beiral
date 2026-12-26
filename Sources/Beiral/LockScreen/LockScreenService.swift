import AppKit
import SwiftUI

/// Track session locking: request music and widgets over the lock screen (`LockScreenOverlay`); on unlock, show the
/// padlock opening in the notch and play a sound.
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
        if Self.sessionIsLocked == true { didLock(sound: false) }   // the app launched while already locked
    }

    /// The system's session status; `nil` when it provides none.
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

    /// Built-in macOS sound selected in Settings (nothing bundled with the app).
    private static func play(_ name: String) {
        SystemSounds.wanted(name, enabled: Preferences.unlockSound).flatMap { NSSound(named: $0) }?.play()
    }
}
