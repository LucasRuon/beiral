import Foundation

/// Tap, double-tap, and long press for a global shortcut.
@MainActor
final class HotkeyGesture {
    var onTap: (() -> Void)?
    var onDoubleTap: (() -> Void)?
    var onLongPress: (() -> Void)?
    var longPressDuration: TimeInterval = 0.5
    var doubleTapWindow: TimeInterval = 0.35

    private var downAt: TimeInterval?
    private var lastTapAt: TimeInterval = -.infinity
    private var consumed = false
    private var timer: Timer?

    func press(at time: TimeInterval) {
        guard downAt == nil else { return }   // key repeat
        downAt = time
        consumed = false
        timer?.invalidate()
        let timer = Timer(timeInterval: longPressDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fireLongPress() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func release(at time: TimeInterval) {
        timer?.invalidate()
        timer = nil
        guard let down = downAt else { return }
        downAt = nil
        if consumed { return }
        if time - down >= longPressDuration {
            fireLongPress()
        } else if time - lastTapAt <= doubleTapWindow {
            lastTapAt = -.infinity
            onDoubleTap?()
        } else {
            lastTapAt = time
            onTap?()
        }
    }

    /// The shortcut was unregistered from the system (changed or disabled): leave nothing pending.
    func cancel() {
        timer?.invalidate()
        timer = nil
        downAt = nil
        lastTapAt = -.infinity
    }

    private func fireLongPress() {
        guard !consumed else { return }
        consumed = true
        lastTapAt = -.infinity
        onLongPress?()
    }
}
