import AppKit
import SwiftUI

/// Medidas do notch físico (ou de um notch simulado em telas sem notch).
struct NotchGeometry {
    let screen: NSScreen
    let hasNotch: Bool
    /// Tamanho do recorte da câmera, em pontos.
    private(set) var notchSize: CGSize
    /// Ilha flutuante com cantos redondos (câmera em ilha, ou escolhida nos Ajustes), solta da borda.
    let isIsland: Bool
    var topGap: CGFloat { isIsland ? 6 : 0 }
    /// Pontos de tela por ponto desenhado. Os tamanhos do notch são os de desenho; `rect(for:)` leva para a tela.
    let scale: CGFloat

    /// Altura do painel aberto (conteúdo + cabeçalho na altura do notch). A largura acompanha a fileira do Nook.
    static var openHeight: CGFloat { Tunable.openHeight.value() }
    /// Até onde o notch aberto pode crescer nesta tela.
    var maxOpenWidth: CGFloat { (screen.frame.width - 48) / scale }
    var maxOpenHeight: CGFloat { screen.frame.height / scale - 120 }

    /// Numa resolução ajustada ("Mais espaço") tudo encolhe; este fator devolve o tamanho físico. Só a tela
    /// interna, e entre 75% e 125%, como no original.
    static func displayScale(currentWidth: CGFloat, defaultWidth: CGFloat?, isBuiltIn: Bool) -> CGFloat {
        guard isBuiltIn, let defaultWidth, defaultWidth > 0, currentWidth > 0 else { return 1 }
        return min(max(currentWidth / defaultWidth, 0.75), 1.25)
    }

    /// O fator desta tela, ou 1 com a opção desligada.
    static func scale(of screen: NSScreen) -> CGFloat {
        // Numa tela externa nem se consultam os modos.
        guard Preferences.matchResolution, let id = screen.displayID, CGDisplayIsBuiltin(id) != 0 else { return 1 }
        return displayScale(currentWidth: screen.frame.width, defaultWidth: DefaultDisplayMode.width(id), isBuiltIn: true)
    }

    /// A janela cobre o maior estado, a tela inteira de lado a lado; o que fica fora da forma é transparente e não recebe cliques.
    var windowSize: CGSize {
        CGSize(width: max(screen.frame.width, (NookLayout.minNotchWidth + 80) * scale),
               // Folga fixa para a maior altura e o menu flutuante: mudar o tamanho nos Ajustes não recria a janela.
               height: (max(Tunable.openHeight.range.upperBound, CalendarLayout.maxHeight)
                   + MenuStyle.floatingHeight + 40) * scale)
    }

    init(screen: NSScreen) {
        self.screen = screen
        let top = screen.safeAreaInsets.top
        let scale = Self.scale(of: screen)
        self.scale = scale
        let hardwareIsland = top > 0 && (screen.auxiliaryTopLeftArea == nil || screen.auxiliaryTopRightArea == nil)
        switch Preferences.islandMode {
        case .auto: isIsland = hardwareIsland
        case .always: isIsland = true
        case .never: isIsland = false
        }
        if hardwareIsland {
            // Ilha da câmera: não há recorte largo; usa o tamanho aproximado da ilha.
            hasNotch = true
            notchSize = CGSize(width: 126 / scale, height: max(top, 34) / scale)
        } else if top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            hasNotch = true
            notchSize = CGSize(width: (screen.frame.width - left.width - right.width) / scale, height: top / scale)
        } else {
            hasNotch = false
            let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
            notchSize = CGSize(width: 190, height: max(menuBar, 24) / scale)
        }
        notchSize = Self.corrected(notchSize, width: Tunable.notchWidth.value(), height: Tunable.notchHeight.value())
    }

    static func corrected(_ size: CGSize, width: Double, height: Double) -> CGSize {
        CGSize(width: size.width + width, height: size.height + height)
    }

    /// O notch fechado sem nada dentro: nas telas sem recorte pode ser só uma alça.
    var idleSize: CGSize {
        guard !hasNotch, Preferences.emptyNotch != .full else { return notchSize }
        return CGSize(width: Tunable.handleWidth.value(), height: Tunable.handleHeight.value())
    }

    /// Mesmo desenho (só a posição na mesa pode ter mudado): não precisa recriar a janela.
    func sameShape(as other: NotchGeometry) -> Bool {
        hasNotch == other.hasNotch && isIsland == other.isIsland && notchSize == other.notchSize
            && screen.frame.size == other.screen.frame.size && scale == other.scale
    }

    var windowFrame: NSRect {
        let f = screen.frame
        return NSRect(x: f.midX - windowSize.width / 2, y: f.maxY - windowSize.height,
                      width: windowSize.width, height: windowSize.height)
    }

    /// A folga do topo na tela.
    var screenTopGap: CGFloat { topGap * scale }

    /// Retângulo (coordenadas de tela) de uma forma de tamanho `size` (de desenho) colada no topo, centralizada.
    func rect(for size: CGSize) -> NSRect {
        Self.rect(for: size, screen: screen.frame, topGap: topGap, scale: scale)
    }

    static func rect(for size: CGSize, screen f: NSRect, topGap: CGFloat, scale: CGFloat) -> NSRect {
        let w = size.width * scale, h = size.height * scale
        return NSRect(x: f.midX - w / 2, y: f.maxY - topGap * scale - h, width: w, height: h)
    }
}

/// A largura "padrão" de uma tela (o modo que o macOS marca como o dela). Consultar os modos é caro e a
/// resposta não muda, então fica guardada.
enum DefaultDisplayMode {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [CGDirectDisplayID: CGFloat] = [:]

    static func width(_ id: CGDirectDisplayID) -> CGFloat? {
        lock.lock(); defer { lock.unlock() }
        // 0 = já consultada e sem modo padrão.
        if let w = cache[id] { return w > 0 ? w : nil }
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
        // kDisplayModeDefaultFlag.
        let width = modes.first(where: { $0.ioFlags & 0x4 != 0 }).map { CGFloat($0.width) }
        cache[id] = width ?? 0
        return width
    }
}

/// Desenha em pontos de desenho e amplia para os da janela. Tem de ser `scaleEffect`: com os limites do AppKit
/// trocados, o SwiftUI desenha certo e entrega o clique no lugar errado.
struct NotchScaled: ViewModifier {
    let scale: CGFloat
    func body(content: Content) -> some View {
        GeometryReader { g in
            content
                .frame(width: g.size.width / scale, height: g.size.height / scale)
                .scaleEffect(scale, anchor: .top)
                .frame(width: g.size.width, height: g.size.height, alignment: .top)
        }
    }
}
