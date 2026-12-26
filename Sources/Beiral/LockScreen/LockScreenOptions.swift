import CoreGraphics
import Foundation

/// Full-screen artwork layout.
enum LockLayout: String, CaseIterable, Identifiable {
    case centered, coverLyrics
    var id: String { rawValue }
    var title: String { self == .centered ? String(localized: "Centered") : String(localized: "Artwork and lyrics side by side") }
}

enum LockLyricsSize: String, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var title: String {
        switch self {
        case .small: String(localized: "Small")
        case .medium: String(localized: "Medium")
        case .large: String(localized: "Large")
        }
    }
    var points: CGFloat {
        switch self {
        case .small: 13
        case .medium: 17
        case .large: 22
        }
    }
}

/// When to prevent the display from sleeping automatically while the Mac is locked.
enum LockAwakeMode: String, CaseIterable, Identifiable {
    case never, playing, locked
    var id: String { rawValue }
    var title: String {
        switch self {
        case .never: String(localized: "Never")
        case .playing: String(localized: "While music plays")
        case .locked: String(localized: "With the Mac locked")
        }
    }

    func wants(enabled: Bool, locked: Bool, playing: Bool, asleep: Bool, inactive: Bool) -> Bool {
        guard enabled, locked, !asleep, !inactive else { return false }
        switch self {
        case .never: return false
        case .playing: return playing
        case .locked: return true
        }
    }
}

/// Small status row widgets, in display order.
enum LockStatus: String, CaseIterable, Identifiable {
    case event, timer, aiUsage, audioBattery, macBattery, weather, sun, air
    var id: String { rawValue }
    var title: String {
        switch self {
        case .event: String(localized: "Next event")
        case .timer: String(localized: "Timer")
        case .aiUsage: String(localized: "AI usage")
        case .audioBattery: String(localized: "Headphones battery")
        case .macBattery: String(localized: "Mac battery")
        case .weather: String(localized: "Weather")
        case .sun: String(localized: "Sunrise and sunset")
        case .air: String(localized: "Air quality")
        }
    }
    var key: String { "lockStatus." + rawValue }
    var onByDefault: Bool {
        switch self {
        case .event, .timer, .audioBattery, .macBattery, .weather: true
        case .aiUsage, .sun, .air: false
        }
    }
    /// Only read recently fetched data: stale forecasts are hidden.
    static let weatherMaxAge: TimeInterval = 6 * 3600
    var needsWeather: Bool { self == .weather || self == .sun || self == .air }
}

/// Window positions over the lock screen. AppKit coordinates (origin at the bottom).
enum LockLayoutMath {
    /// Distance from the screen bottom to the cards, as a fraction of height. The minimum clears the password field.
    static let positions: ClosedRange<Double> = 0.14...0.40
    static let defaultPosition = 0.22
    /// Cards never extend above this height: the clock is above it.
    static let ceiling: CGFloat = 0.82
    static let narrow: CGFloat = 360
    static let wide: CGFloat = 780

    static func cards(in screen: CGRect, position: Double, wide isWide: Bool) -> CGRect {
        let p = CGFloat(min(max(position, positions.lowerBound), positions.upperBound))
        let width = min(isWide ? wide : narrow, screen.width)
        let y = screen.minY + (screen.height * p).rounded()
        return CGRect(x: screen.midX - width / 2, y: y, width: width,
                      height: (screen.minY + screen.height * ceiling - y).rounded())
    }

    static let edgeSize = CGSize(width: 56, height: 240)

    static func edge(in screen: CGRect, left: Bool) -> CGRect {
        CGRect(x: left ? screen.minX + 16 : screen.maxX - 16 - edgeSize.width, y: (screen.midY - edgeSize.height / 2).rounded(),
               width: edgeSize.width, height: edgeSize.height)
    }

    /// Artwork side length in full-screen mode.
    static func cover(screenHeight: CGFloat) -> CGFloat { min(max((screenHeight * 0.26).rounded(), 160), 320) }
}

/// Built-in macOS sounds (nothing bundled with the app).
enum SystemSounds {
    static let directory = URL(fileURLWithPath: "/System/Library/Sounds", isDirectory: true)

    static func names(in directory: URL = directory) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { ($0 as NSString).pathExtension == "aiff" }
            .map { ($0 as NSString).deletingPathExtension }
            .sorted()
    }

    /// What to play on lock or unlock: nothing if sound is disabled or "None" is selected.
    static func wanted(_ name: String, enabled: Bool) -> String? { enabled && !name.isEmpty ? name : nil }
}
