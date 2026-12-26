import AppKit

/// ⌘C twice in succession saves a copy to the Shelf. Checks only the clipboard counter (does not read the keyboard)
/// and reads contents only after the second copy. Disabled by default.
@MainActor
final class TrayDoubleCopy {
    static let shared = TrayDoubleCopy()

    var onDoubleCopy: () -> Void = {
        TrayIntake.add(from: .general, completion: {
            if $0 { NotificationCenter.default.post(name: .beiralShowTray, object: nil) }
        })
    }
    /// Beiral's last clipboard write: not a user ⌘C.
    nonisolated(unsafe) static var ownWrite = -1
    /// The maximum interval between the two copies.
    static let window: TimeInterval = 0.6

    private var timer: Timer?
    private var count = 0
    private var last: TimeInterval = 0
    private var observer: NSObjectProtocol?
    var isRunning: Bool { timer != nil }

    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
        sync()
    }

    func sync(_ d: UserDefaults = .standard) {
        guard AppModule.tray.isOn(d), d.bool(forKey: Pref.trayDoubleCopy) else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        count = NSPasteboard.general.changeCount
        last = 0
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(count: NSPasteboard.general.changeCount) }
        }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func tick(count current: Int, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard current != count else { return }
        count = current
        // App writes (paste, Stack, clean link) do not count or combine with the previous copy.
        if current == Self.ownWrite {
            last = 0
            return
        }
        if now - last <= Self.window {
            last = 0
            onDoubleCopy()
        } else {
            last = now
        }
    }
}

extension NSPasteboard {
    /// `clearContents` for Beiral's writes, so "⌘C twice" does not count them.
    @discardableResult
    func clearForOwnWrite() -> Int {
        let change = clearContents()
        if name == .general { TrayDoubleCopy.ownWrite = change }
        return change
    }
}
