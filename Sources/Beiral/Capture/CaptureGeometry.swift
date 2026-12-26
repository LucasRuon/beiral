import AppKit
import SwiftUI

/// Conversões entre as coordenadas do Cocoa (origem embaixo), do Quartz (origem no alto da tela principal) e
/// os pixels da captura. Portado do Printou.
extension NSScreen {
    static var primaryHeight: CGFloat { screens.first?.frame.height ?? 0 }

    /// Retângulo da tela nas coordenadas globais do Quartz.
    var cgFrame: CGRect {
        CGRect(x: frame.minX, y: NSScreen.primaryHeight - frame.maxY, width: frame.width, height: frame.height)
    }

    static func underMouse() -> NSScreen? {
        let p = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(p, $0.frame, false) } ?? main ?? screens.first
    }

    static func with(displayID: CGDirectDisplayID) -> NSScreen? {
        screens.first { $0.displayID == displayID }
    }

    /// Pontos a partir do alto da tela → coordenadas globais do Cocoa.
    func cocoaRect(fromTopLeft r: CGRect) -> CGRect {
        CGRect(x: frame.minX + r.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height)
    }
}

extension CGRect {
    init(p1: CGPoint, p2: CGPoint) {
        self.init(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p1.x - p2.x), height: abs(p1.y - p2.y))
    }

    func scaled(_ s: CGFloat) -> CGRect {
        CGRect(x: minX * s, y: minY * s, width: width * s, height: height * s)
    }
}

extension CGImage {
    var pixelSize: CGSize { CGSize(width: width, height: height) }
}

/// Contexto RGBA com a origem no alto, como as coordenadas da captura.
func makeTopLeftContext(width: Int, height: Int) -> CGContext? {
    guard width > 0, height > 0, let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: 1, y: -1)
    return ctx
}

func drawImageTopLeft(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
    ctx.saveGState()
    ctx.translateBy(x: rect.minX, y: rect.maxY)
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
    ctx.restoreGState()
}

/// Janela própria que fica de fora das capturas (seletor, contagem, miniaturas).
class CaptureChromePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var worksWhenModal: Bool {
        get { true }
        set {}
    }
}

/// Botões respondem ao primeiro clique, sem ativar a janela antes.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}

/// Enfeite por cima do seletor: não intercepta o mouse.
final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
