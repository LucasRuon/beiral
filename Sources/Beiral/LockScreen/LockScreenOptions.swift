import CoreGraphics
import Foundation

/// Arranjo da capa em tela cheia.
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

/// Quando impedir a tela de apagar sozinha com o Mac bloqueado.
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

/// Os widgets pequenos da linha de status, na ordem em que aparecem.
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
    /// Lê só o que já foi buscado há pouco: previsão velha não aparece.
    static let weatherMaxAge: TimeInterval = 6 * 3600
    var needsWeather: Bool { self == .weather || self == .sun || self == .air }
}

/// Onde ficam as janelas sobre o bloqueio. Coordenadas do AppKit (origem embaixo).
enum LockLayoutMath {
    /// Distância do pé da tela aos cartões, em fração da altura. O mínimo deixa o campo da senha livre.
    static let positions: ClosedRange<Double> = 0.14...0.40
    static let defaultPosition = 0.22
    /// Os cartões nunca passam desta altura: acima fica o relógio.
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

    /// Lado da capa em tela cheia.
    static func cover(screenHeight: CGFloat) -> CGFloat { min(max((screenHeight * 0.26).rounded(), 160), 320) }
}

/// Sons do próprio macOS (nada vem no app).
enum SystemSounds {
    static let directory = URL(fileURLWithPath: "/System/Library/Sounds", isDirectory: true)

    static func names(in directory: URL = directory) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { ($0 as NSString).pathExtension == "aiff" }
            .map { ($0 as NSString).deletingPathExtension }
            .sorted()
    }

    /// O que tocar ao bloquear ou desbloquear: nada com o som desligado ou com "Nenhum".
    static func wanted(_ name: String, enabled: Bool) -> String? { enabled && !name.isEmpty ? name : nil }
}
