import SwiftUI

/// Onde fica o menu de áreas e como ele é desenhado. Só `notch` fica dentro do notch (no cabeçalho); os outros
/// flutuam logo abaixo dele.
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
    /// Faixa abaixo do notch ocupada pelo menu (folga incluída).
    static let floatingHeight: CGFloat = 44
}

/// Velocidade de abrir e fechar.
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

/// O que uma tela sem notch mostra quando não há nada no notch fechado.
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

/// Onde o notch continua à vista com um app em tela cheia.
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
    /// `true` quando um app em tela cheia deve tirar o notch da frente nessa tela.
    func hides(screenHasNotch: Bool) -> Bool {
        switch self {
        case .all: false
        case .notch: !screenHasNotch
        case .never: true
        }
    }
}

/// Um ajuste numérico da aparência: chave, faixa e padrão. O valor gravado fora da faixa é puxado para dentro.
struct Tunable {
    let key: String
    let range: ClosedRange<Double>
    let standard: Double

    func value(_ d: UserDefaults = .standard) -> Double {
        let v = d.object(forKey: key) as? Double ?? standard
        return min(max(v, range.lowerBound), range.upperBound)
    }

    /// Quanto o vidro deixa passar (0 = preto como no Clássico).
    static let glassLevel = Tunable(key: "glassLevel", range: 0...1, standard: 0.65)
    /// Largura das áreas sem medida própria. É o mínimo do Nook enquanto ele acompanha a fileira.
    static let openWidth = Tunable(key: "openWidth", range: 640...1100, standard: 640)
    /// Largura do Tray em células do Nook, independente da fileira (10, como no original).
    static let trayWidth = Tunable(key: "trayWidthCells", range: 8...20, standard: 10)
    static let openHeight = Tunable(key: "openHeight", range: 220...340, standard: 232)
    /// Cada lado do notch fechado no Inline (onde ficam capa, título e artista).
    static let closedInlineSide = Tunable(key: "closedInlineSide", range: 110...300, standard: 170)
    /// O que somar a cada lado no Compacto: de fábrica já é o menor em que o conteúdo cabe.
    static let closedCompactExtra = Tunable(key: "closedCompactExtra", range: 0...80, standard: 0)
    /// Somados ao tamanho medido do recorte.
    static let notchWidth = Tunable(key: "notchWidthDelta", range: -20...160, standard: 0)
    static let notchHeight = Tunable(key: "notchHeightDelta", range: -4...24, standard: 0)
    static let handleWidth = Tunable(key: "handleWidth", range: 80...300, standard: 184)
    static let handleHeight = Tunable(key: "handleHeight", range: 4...20, standard: 8)
    /// 12 é o padrão do original; a margem na tela é este valor mais 10 pontos dos lados (4 embaixo).
    static let contentMargin = Tunable(key: "contentMargin", range: 0...28, standard: 12)

    /// Largura do Nook escolhida à mão. Sem nada gravado ele acompanha a fileira, por isso não entra em `all`.
    static let nookWidth = Tunable(key: Pref.nookWidth, range: 640...1600, standard: 640)

    /// O valor gravado, dentro da faixa; `nil` quando não há.
    func chosen(_ d: UserDefaults = .standard) -> Double? { d.object(forKey: key) is NSNumber ? value(d) : nil }

    static let all = [glassLevel, openWidth, trayWidth, openHeight, closedInlineSide, closedCompactExtra, notchWidth, notchHeight, handleWidth, handleHeight, contentMargin]
}
