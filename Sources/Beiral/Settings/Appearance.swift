import SwiftUI

/// Area menu placement and appearance. Only `notch` sits inside the notch (in the header); the others float
/// directly below it.
enum MenuStyle: String, CaseIterable, Identifiable {
    case compact, icons, notch, dots
    var id: String { rawValue }
    var title: String {
        switch self {
        case .compact: String(localized: "Compact")
        case .icons: String(localized: "Icons")
        case .notch: String(localized: "In the notch")
        case .dots: String(localized: "Dots")
        }
    }
    var floats: Bool { self != .notch }
    /// Strip below the notch occupied by the menu (including spacing).
    static let floatingHeight: CGFloat = 44
}

/// Opening and closing speed.
enum AnimationSpeed: String, CaseIterable, Identifiable {
    case normal, slow, slowest
    var id: String { rawValue }
    var title: String {
        switch self {
        case .normal: String(localized: "Default")
        case .slow: String(localized: "Slower")
        case .slowest: String(localized: "Slowest")
        }
    }
    var factor: Double {
        switch self {
        case .normal: 1
        case .slow: 1.7
        case .slowest: 2.6
        }
    }
}

/// What a display without a notch shows when the closed notch is empty.
enum EmptyNotch: String, CaseIterable, Identifiable {
    case handle, full, hidden
    var id: String { rawValue }
    var title: String {
        switch self {
        case .handle: String(localized: "Handle")
        case .full: String(localized: "Full notch")
        case .hidden: String(localized: "Nothing")
        }
    }
}

/// Where the notch stays visible with a full-screen app.
enum FullscreenMode: String, CaseIterable, Identifiable {
    case all, notch, never
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: String(localized: "All displays")
        case .notch: String(localized: "Displays with a notch")
        case .never: String(localized: "Never")
        }
    }
    var caption: String {
        switch self {
        case .all: String(localized: "The notch stays over full-screen apps.")
        case .notch: String(localized: "It stays on displays with a camera cutout and disappears on the others.")
        case .never: String(localized: "It disappears when an app is in full screen.")
        }
    }
    /// `true` when a full-screen app should hide the notch on this display.
    func hides(screenHasNotch: Bool) -> Bool {
        switch self {
        case .all: false
        case .notch: !screenHasNotch
        case .never: true
        }
    }
}

/// A numeric appearance setting: key, range, and default. Clamp stored values to the range.
struct Tunable {
    let key: String
    let range: ClosedRange<Double>
    let standard: Double

    func value(_ d: UserDefaults = .standard) -> Double {
        let v = d.object(forKey: key) as? Double ?? standard
        return min(max(v, range.lowerBound), range.upperBound)
    }

    /// How much shows through the glass (0 = black, as in Classic).
    static let glassLevel = Tunable(key: "glassLevel", range: 0...1, standard: 0.65)
    /// Width of areas without their own dimensions. Also the minimum for Home while it follows the row.
    static let openWidth = Tunable(key: "openWidth", range: 640...1100, standard: 640)
    /// Shelf width in Home cells, independent of the row (10).
    static let trayWidth = Tunable(key: "trayWidthCells", range: 8...20, standard: 10)
    static let openHeight = Tunable(key: "openHeight", range: 220...340, standard: 232)
    /// Each side of the closed notch in Inline (artwork, title, and artist).
    static let closedInlineSide = Tunable(key: "closedInlineSide", range: 110...300, standard: 170)
    /// Extra width on each side in Compact: the default is already the smallest that fits the content.
    static let closedCompactExtra = Tunable(key: "closedCompactExtra", range: 0...80, standard: 0)
    /// Added to the measured cutout size.
    static let notchWidth = Tunable(key: "notchWidthDelta", range: -20...160, standard: 0)
    static let notchHeight = Tunable(key: "notchHeightDelta", range: -4...24, standard: 0)
    static let handleWidth = Tunable(key: "handleWidth", range: 80...300, standard: 184)
    static let handleHeight = Tunable(key: "handleHeight", range: 4...20, standard: 8)
    /// 12 is the default; screen padding adds 10 points on each side (4 below) to this value.
    static let contentMargin = Tunable(key: "contentMargin", range: 0...28, standard: 12)

    /// Manually selected Home width. With no stored value, it follows the row, so it is excluded from `all`.
    static let nookWidth = Tunable(key: Pref.nookWidth, range: 640...1600, standard: 640)

    /// The stored value, clamped to the range; `nil` if absent.
    func chosen(_ d: UserDefaults = .standard) -> Double? { d.object(forKey: key) is NSNumber ? value(d) : nil }

    static let all = [glassLevel, openWidth, trayWidth, openHeight, closedInlineSide, closedCompactExtra, notchWidth, notchHeight, handleWidth, handleHeight, contentMargin]
}
