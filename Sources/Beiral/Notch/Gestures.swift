import AppKit

/// Two-finger swipe in the direction the fingers moved (independent of natural scrolling).
enum Swipe: Equatable { case up, down, left, right }

/// Accumulates a gesture's scroll events and fires once, on the dominant axis.
struct SwipeRecognizer {
    static let threshold: CGFloat = 50
    /// Pause separating gestures when events have no phase.
    static let pause: TimeInterval = 0.25

    private var x: CGFloat = 0, y: CGFloat = 0
    private var fired = false
    private var last: TimeInterval = 0

    /// `inverted`: natural scrolling enabled (`NSEvent.isDirectionInvertedFromDevice`).
    mutating func feed(dx: CGFloat, dy: CGFloat, inverted: Bool, began: Bool, ended: Bool, momentum: Bool, at time: TimeInterval) -> Swipe? {
        // Ignore momentum: the gesture has already fired or been abandoned when the fingers lift.
        guard !momentum else { return nil }
        if began || time - last > Self.pause { x = 0; y = 0; fired = false }
        last = time
        x += inverted ? dx : -dx
        y += inverted ? dy : -dy
        defer { if ended { x = 0; y = 0; fired = false } }
        guard !fired, max(abs(x), abs(y)) >= Self.threshold else { return nil }
        fired = true
        // Positive `y` = fingers down; positive `x` = fingers right.
        return abs(x) > abs(y) ? (x > 0 ? .right : .left) : (y > 0 ? .down : .up)
    }
}

/// What a swipe does, depending on the notch state.
enum SwipeAction: Equatable {
    case open, close, dismiss, restore, next, previous, dismissMessage

    struct Context {
        var isOpen: Bool
        var vertical = true
        var horizontal = true
        var invert = false
        /// A dismissed item is waiting to return.
        var hasDismissed = false
        /// A message is in the closed notch: a horizontal swipe dismisses it instead of changing tracks.
        var message = false
    }

    static func resolve(_ swipe: Swipe, _ c: Context) -> SwipeAction? {
        switch swipe {
        case .up, .down:
            guard c.vertical else { return nil }
            // With zero delay, the notch is already open under the mouse when the finger moves down: still restore the item.
            if c.isOpen { return swipe == .up ? .close : (c.hasDismissed ? .restore : nil) }
            if swipe == .up { return .dismiss }
            return c.hasDismissed ? .restore : .open
        case .left, .right:
            // When open, the player itself handles track changes, only while the mouse is over it.
            guard !c.isOpen else { return nil }
            if c.message { return .dismissMessage }
            guard c.horizontal else { return nil }
            return track(swipe, invert: c.invert)
        }
    }

    /// Fingers moving left advance, as if pushing the current track out; the option reverses the directions.
    static func track(_ swipe: Swipe, invert: Bool) -> SwipeAction? {
        guard swipe == .left || swipe == .right else { return nil }
        return (swipe == .left) != invert ? .next : .previous
    }
}

/// Mouse position in the closed notch: center (the cutout) or a side tab, which shows information without opening.
enum ClosedZone: Equatable {
    case leading, trailing, center, card

    /// `notch` is the cutout width; `strip` is the top strip's height (the card is below it).
    static func at(_ p: CGPoint, midX: CGFloat, top: CGFloat, notch: CGFloat, strip: CGFloat) -> ClosedZone {
        if p.y < top - strip { return .card }
        if p.x < midX - notch / 2 { return .leading }
        if p.x > midX + notch / 2 { return .trailing }
        return .center
    }
}
