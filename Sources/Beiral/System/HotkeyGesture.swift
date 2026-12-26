import Foundation

/// Toque, toque duplo e toque longo de um atalho global. Portado do Ledge.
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
        guard downAt == nil else { return }   // repetição da tecla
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

    /// O atalho foi solto do sistema (mudou ou desligou): nada fica pendente.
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
