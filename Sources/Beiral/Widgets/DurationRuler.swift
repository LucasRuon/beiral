import AppKit
import SwiftUI

/// Minute ruler: drag, scroll, or click a tick. The selected value stays centered.
struct DurationRuler: NSViewRepresentable {
    @Binding var minutes: Int
    var range: ClosedRange<Int> = 1...180
    var tint: Color = .orange
    /// In Home: vertical trackpad swipes remain the gesture for closing the notch.
    var horizontalOnly = false

    func makeNSView(context: Context) -> DurationRulerView { DurationRulerView() }

    func updateNSView(_ view: DurationRulerView, context: Context) {
        view.range = range
        view.tint = NSColor(tint)
        view.horizontalOnly = horizontalOnly
        view.onChange = { minutes = $0 }
        view.show(minutes)
    }
}

/// Ruler math without UI.
struct RulerMath {
    /// Distance between adjacent minutes.
    static let step: CGFloat = 8
    var range: ClosedRange<Int>
    /// Position in minutes, fractional while dragging.
    private(set) var position: Double

    init(range: ClosedRange<Int>, value: Int) {
        self.range = range
        position = Double(min(max(value, range.lowerBound), range.upperBound))
    }

    var value: Int { Int(position.rounded()) }

    /// Dragging the strip left (negative `dx`) increases the value.
    mutating func drag(by dx: CGFloat) {
        position = min(max(position - Double(dx / Self.step), Double(range.lowerBound)), Double(range.upperBound))
    }

    mutating func settle() { position = Double(value) }

    /// Minute at the point `offset` points from the center.
    func minute(atOffset offset: CGFloat) -> Int {
        min(max(Int((position + Double(offset / Self.step)).rounded()), range.lowerBound), range.upperBound)
    }
}

/// Use AppKit to receive scrolling without turning it into a notch-closing gesture (see `scrollsVertically`).
final class DurationRulerView: NSView {
    var range = 1...180 { didSet { if oldValue != range { math = RulerMath(range: range, value: math.value); needsDisplay = true } } }
    var tint = NSColor.systemOrange
    var onChange: ((Int) -> Void)?
    var horizontalOnly = false
    /// Current swipe axis, determined at the start: jitter in a vertical gesture does not move the ruler.
    private var verticalSwipe: Bool?
    private var math = RulerMath(range: 1...180, value: 5)
    private var last: CGFloat = 0
    private var dragged = false
    /// An active drag holds the notch open even with the pointer outside it.
    private(set) static var isDragging = false

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { Self.isDragging = false }
    }

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func show(_ minutes: Int) {
        guard minutes != math.value else { return }
        math = RulerMath(range: range, value: minutes)
        needsDisplay = true
    }

    private func move(_ change: (inout RulerMath) -> Void) {
        let before = math.value
        change(&math)
        needsDisplay = true
        guard math.value != before else { return }
        onChange?(math.value)
    }

    override func mouseDown(with event: NSEvent) {
        last = convert(event.locationInWindow, from: nil).x
        dragged = false
        Self.isDragging = true
    }

    override func mouseDragged(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        dragged = true
        move { $0.drag(by: x - last) }
        last = x
    }

    override func mouseUp(with event: NSEvent) {
        Self.isDragging = false
        if !dragged {
            let target = math.minute(atOffset: convert(event.locationInWindow, from: nil).x - bounds.midX)
            move { $0 = RulerMath(range: range, value: target) }
        } else {
            move { $0.settle() }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        // Momentum would overshoot.
        guard event.momentumPhase.isEmpty else { return }
        if horizontalOnly, event.hasPreciseScrollingDeltas {
            if event.phase.contains(.began) { verticalSwipe = nil }
            if verticalSwipe == nil, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
                verticalSwipe = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX)
            }
            if verticalSwipe == true { return }
        }
        let dx = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        // Mouse wheel scrolling comes in lines: one notch, one minute.
        move { $0.drag(by: event.hasPreciseScrollingDeltas ? dx : (dx == 0 ? 0 : dx > 0 ? RulerMath.step : -RulerMath.step)) }
        if event.phase == .ended || !event.hasPreciseScrollingDeltas { move { $0.settle() } }
    }

    override func draw(_ dirtyRect: NSRect) {
        let mid = bounds.midX, half = Int(bounds.width / 2 / RulerMath.step) + 1
        let first = max(Int(math.position) - half, range.lowerBound), end = min(Int(math.position) + half + 1, range.upperBound)
        guard first <= end else { return }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
        for m in first...end {
            let x = mid + CGFloat(Double(m) - math.position) * RulerMath.step
            // Fades out softly toward the ends.
            let fade = max(1 - abs(x - mid) / (bounds.width / 2), 0)
            let big = m % 5 == 0
            let height: CGFloat = big ? 16 : 9
            NSColor.white.withAlphaComponent((big ? 0.85 : 0.45) * fade).setFill()
            NSBezierPath(roundedRect: NSRect(x: x - 0.75, y: bounds.maxY - 6 - height, width: 1.5, height: height), xRadius: 0.75, yRadius: 0.75).fill()
            if big {
                let text = NSAttributedString(string: "\(m)", attributes: [.font: font, .foregroundColor: NSColor.white.withAlphaComponent(0.7 * fade)])
                text.draw(at: NSPoint(x: x - text.size().width / 2, y: bounds.maxY - 37))
            }
        }
        tint.setFill()
        NSBezierPath(roundedRect: NSRect(x: mid - 1.25, y: bounds.maxY - 26, width: 2.5, height: 26), xRadius: 1.25, yRadius: 1.25).fill()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { String(localized: "Duration in minutes") }
    override func accessibilityValue() -> Any? { math.value }
    override func accessibilityPerformIncrement() -> Bool { step(1) }
    override func accessibilityPerformDecrement() -> Bool { step(-1) }
    private func step(_ d: Int) -> Bool {
        move { $0 = RulerMath(range: range, value: $0.value + d) }
        return true
    }
}
