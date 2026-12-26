import AppKit
import SwiftUI

/// "Now Playing" bars. Follow the real spectrum when enabled and receiving data; otherwise, use a simulated
/// animation. These are Core Animation layers: the simulation runs in the window server without waking the app or
/// laying out the notch window on every frame; the real spectrum only updates the layers.
struct MusicBars: View {
    let isPlaying: Bool
    /// Bars, waves, or a circle (the GIF is drawn by `GIFView`).
    var style: MusicVisual = .bars
    var color: NSColor = .white
    /// Settings preview: simulated animation only, without starting audio capture.
    var sample = false
    @AppStorage(Pref.realtimeSpectrum) private var spectrum = false

    var body: some View { Bars(isPlaying: isPlaying, followsSpectrum: spectrum && !sample, style: style, color: color, sample: sample) }

    private struct Bars: NSViewRepresentable {
        let isPlaying: Bool
        let followsSpectrum: Bool
        let style: MusicVisual
        let color: NSColor
        let sample: Bool
        func makeNSView(context: Context) -> MusicBarsView {
            let view = MusicBarsView()
            view.isSample = sample
            return view
        }
        func updateNSView(_ view: MusicBarsView, context: Context) {
            view.update(isPlaying: isPlaying, followsSpectrum: followsSpectrum, style: style, color: color)
        }
        static func dismantleNSView(_ view: MusicBarsView, coordinator: ()) { view.dismantle() }
    }
}

final class MusicBarsView: NSView {
    static let count = 4
    private static let animationKey = "bars"
    /// Bars currently in a window: audio capture stops when there are none.
    private(set) static var visibleCount = 0

    private let bars = (0..<MusicBarsView.count).map { _ in CALayer() }
    private var isPlaying = false
    private var followsSpectrum = false
    /// Does not count as visible for audio capture.
    var isSample = false
    /// The last frame came from real audio.
    private var drivenBySpectrum = false
    private var style = MusicVisual.bars
    private var color = NSColor.white
    /// Waves: two lines; circle: the core and ring.
    private let waves = (0..<2).map { _ in CAShapeLayer() }
    private let dot = CALayer()
    private let ring = CALayer()
    private var timer: Timer?
    private var counted = false {
        didSet {
            guard counted != oldValue else { return }
            Self.visibleCount += counted ? 1 : -1
            NowPlayingService.shared.updateSpectrum()
        }
    }

    var isSimulating: Bool { moving.first?.animation(forKey: Self.animationKey) != nil }
    /// The layers that move in the current style.
    private var moving: [CALayer] {
        switch style {
        case .waves: waves
        case .circle: [dot, ring]
        default: bars
        }
    }
    var hasTimer: Bool { timer != nil }
    var barHeights: [CGFloat] { bars.map(\.bounds.height) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for bar in bars { layer?.addSublayer(bar) }
        for wave in waves { layer?.addSublayer(wave) }
        layer?.addSublayer(ring)
        layer?.addSublayer(dot)
        paint()
    }

    required init?(coder: NSCoder) { nil }

    // Clicks pass through to SwiftUI (clicking the bars pauses music).
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(isPlaying: Bool, followsSpectrum: Bool, style: MusicVisual = .bars, color: NSColor = .white) {
        if color != self.color { self.color = color; paint() }
        guard isPlaying != self.isPlaying || followsSpectrum != self.followsSpectrum || style != self.style else { return }
        self.isPlaying = isPlaying
        self.followsSpectrum = followsSpectrum
        self.style = style
        restart()
    }

    private func paint() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in bars { bar.backgroundColor = color.cgColor }
        for (i, wave) in waves.enumerated() {
            wave.strokeColor = color.withAlphaComponent(i == 0 ? 1 : 0.5).cgColor
            wave.fillColor = nil
            wave.lineWidth = 1.6
            wave.lineCap = .round
        }
        dot.backgroundColor = color.cgColor
        ring.borderColor = color.withAlphaComponent(0.45).cgColor
        ring.borderWidth = 1.5
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        restart()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        counted = window != nil && !isSample
        restart()
    }

    func dismantle() {
        stopTimer()
        counted = false
    }

    func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func restart() {
        stopTimer()
        let width = bounds.width / (CGFloat(Self.count) + CGFloat(Self.count - 1) / 3)   // gap = width / 12
        let gap = bounds.width / CGFloat(Self.count * 3)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            bar.removeAnimation(forKey: Self.animationKey)
            bar.cornerRadius = width / 2
            bar.position = CGPoint(x: CGFloat(i) * (width + gap) + width / 2, y: bounds.midY)
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: height(0.2))
            bar.isHidden = style != .bars
        }
        // The wave moves sideways: anything beyond the width is clipped.
        layer?.masksToBounds = style == .waves
        for (i, wave) in waves.enumerated() {
            wave.removeAnimation(forKey: Self.animationKey)
            // Scaled layer: `frame` would be divided by the scale. Bounds size and position are unaffected.
            wave.bounds = CGRect(origin: .zero, size: bounds.size)
            wave.position = CGPoint(x: bounds.midX, y: bounds.midY)
            wave.path = wavePath(phase: CGFloat(i) * .pi)
            wave.transform = CATransform3DMakeScale(1, 0.25, 1)
            wave.isHidden = style != .waves
        }
        let side = min(bounds.width, bounds.height)
        for (circle, size) in [(dot, side * 0.6), (ring, side)] {
            circle.removeAnimation(forKey: Self.animationKey)
            circle.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            circle.cornerRadius = size / 2
            circle.position = CGPoint(x: bounds.midX, y: bounds.midY)
            circle.transform = CATransform3DMakeScale(0.75, 0.75, 1)
            circle.isHidden = style != .circle
        }
        CATransaction.commit()
        guard isPlaying, window != nil, bounds.height > 0 else { return }
        simulate()
        guard followsSpectrum else { return }
        watchSpectrum(every: 1)
    }

    /// Check once per second without incoming capture data; otherwise, 20 frames per second.
    private func watchSpectrum(every interval: TimeInterval) {
        if timer?.timeInterval == interval { return }
        stopTimer()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.followSpectrum() }
        }
        t.tolerance = interval / 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func height(_ level: Double) -> CGFloat { max(2, bounds.height * level) }

    /// A sine wave with three periods, allowing one period of scrolling without exposing the end.
    private func wavePath(phase: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let period = max(bounds.width, 1), middle = bounds.height / 2, amplitude = max(bounds.height / 2 - 1, 0)
        let steps = 60
        for s in 0...steps {
            let x = CGFloat(s) / CGFloat(steps) * period * 3 - period
            let point = CGPoint(x: x, y: middle + sin(x / period * 2 * .pi + phase) * amplitude)
            if s == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }

    private func loop(_ keyPath: String, _ values: [CGFloat], duration: CFTimeInterval) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = values
        animation.duration = duration
        animation.repeatCount = .infinity
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 20)
        animation.isRemovedOnCompletion = false
        return animation
    }

    /// The wave moves on its own even when following the spectrum: audio only changes its height.
    private func scroll() {
        for (i, wave) in waves.enumerated() {
            wave.add(loop("transform.translation.x", [0, bounds.width], duration: 0.9 + Double(i) * 0.5), forKey: Self.animationKey)
        }
    }

    /// Each bar rises and falls like |sine|, with its own rate and phase.
    private func simulate() {
        drivenBySpectrum = false
        switch style {
        case .waves:
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for wave in waves { wave.transform = CATransform3DMakeScale(1, 0.8, 1) }
            CATransaction.commit()
            return scroll()
        case .circle:
            dot.add(loop("transform.scale", [0.6, 1.1, 0.75, 1, 0.6], duration: 1.1), forKey: Self.animationKey)
            ring.add(loop("transform.scale", [0.7, 0.85, 1, 0.8, 0.7], duration: 1.1), forKey: Self.animationKey)
            return
        default: break
        }
        for (i, bar) in bars.enumerated() {
            let period = Double.pi / (3.1 + Double(i) * 1.7)
            let samples = 12
            let animation = CAKeyframeAnimation(keyPath: "bounds.size.height")
            animation.values = (0...samples).map { s in
                height(0.3 + 0.7 * abs(sin(.pi * Double(s) / Double(samples) + Double(i))))
            }
            animation.duration = period
            animation.repeatCount = .infinity
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 20)
            animation.isRemovedOnCompletion = false
            bar.add(animation, forKey: Self.animationKey)
        }
    }

    private func followSpectrum() {
        // No data (capture stopped or permission missing): keep the simulated animation.
        guard SpectrumAnalyzer.shared.isLive else {
            // Waves keep scrolling in spectrum mode: without this, they would retain the height of the last sound.
            if drivenBySpectrum || !isSimulating { simulate() }
            watchSpectrum(every: 1)
            return
        }
        watchSpectrum(every: 1 / 20)
        drivenBySpectrum = true
        let levels = SpectrumAnalyzer.shared.levels(count: Self.count)
        let mean = levels.reduce(0, +) / Double(max(levels.count, 1))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch style {
        case .waves:
            if waves[0].animation(forKey: Self.animationKey) == nil { scroll() }
            for wave in waves { wave.setValue(0.2 + 0.8 * mean, forKeyPath: "transform.scale.y") }
        case .circle:
            for circle in [dot, ring] {
                circle.removeAnimation(forKey: Self.animationKey)
                circle.transform = CATransform3DMakeScale(0.55 + 0.55 * mean, 0.55 + 0.55 * mean, 1)
            }
        default:
            for (i, bar) in bars.enumerated() {
                bar.removeAnimation(forKey: Self.animationKey)
                bar.bounds.size.height = height(0.15 + 0.85 * levels[i])
            }
        }
        CATransaction.commit()
    }
}
