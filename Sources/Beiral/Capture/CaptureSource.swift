import AppKit
import ScreenCaptureKit

/// De onde vêm as fotos de uma captura: o ScreenCaptureKit ou, só com `BEIRAL_DEBUG` e `BEIRAL_FAKE_SCREEN`,
/// desenhos de mentira, para testar o fluxo na tela sem a permissão de Gravação de Tela e sem fotografar nada.
@MainActor
struct CaptureSource {
    /// Uma foto de cada tela.
    var all: ([NSScreen]) async throws -> [ScreenSnapshot]
    /// Uma tela ou um trecho dela, em pontos a partir do alto.
    var screen: (NSScreen, _ rect: CGRect?, _ cursor: Bool) async throws -> CGImage
    var windows: () -> [WindowInfo]
    var window: (CGWindowID, _ shadow: Bool) async throws -> (CGImage, CGFloat)

    nonisolated static var isFake: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["BEIRAL_DEBUG"] != nil && env["BEIRAL_FAKE_SCREEN"] != nil
    }

    static func current(sRGB: Bool) async throws -> CaptureSource {
        if isFake { return fake }
        let content = try await ScreenCapture.content()
        let chrome = ScreenCapture.ownChrome()
        return CaptureSource(
            all: { try await ScreenCapture.snapshotAll(screens: $0, content: content, excluding: chrome, sRGB: sRGB) },
            screen: { try await ScreenCapture.snapshot(screen: $0, content: content, excluding: chrome, sourceRect: $1,
                                                       showsCursor: $2, sRGB: sRGB) },
            windows: { ScreenCapture.onScreenWindows(in: content, excluding: chrome) },
            window: { id, shadow in
                // A janela pode ter fechado durante a seleção: relê a lista.
                try await ScreenCapture.windowImage(id: id, content: ScreenCapture.content(), shadow: shadow, sRGB: sRGB)
            })
    }

    private static var fakeScroll = 0

    /// Uma faixa de uma página de mentira, com linhas numeradas, começando `offset` pontos abaixo do alto.
    static func page(_ size: CGSize, offset: Int) -> CGImage {
        let w = max(2, Int(size.width * 2)), h = max(2, Int(size.height * 2))
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 0.97, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let line = 56, top = offset * 2
        for n in (top / line)...((top + h) / line) {
            let width = 6 + (n * 37) % 23
            let text = String(localized: "\(n + 1). Fake line ") + String(repeating: "▇", count: width)
            text.draw(at: CGPoint(x: 24, y: h - (n * line - top) - line), withAttributes: [
                .font: NSFont.systemFont(ofSize: 30, weight: n % 7 == 0 ? .heavy : .regular), .foregroundColor: NSColor.black,
            ])
        }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()!
    }

    static let fake = CaptureSource(
        all: { screens in screens.map { ScreenSnapshot(screen: $0, image: drawing($0.frame.size, label: String(localized: "Fake screen"))) } },
        screen: { screen, rect, _ in
            // Um trecho pedido repetidas vezes (a captura com rolagem) vai descendo por uma página de mentira.
            guard let rect, ScrollingCaptureSession.current != nil else {
                return drawing(rect?.size ?? screen.frame.size, label: String(localized: "Fake region"))
            }
            fakeScroll += 1
            return page(rect.size, offset: min(fakeScroll, 30) * Int(rect.height / 3))
        },
        windows: {
            [WindowInfo(id: 1, frame: CGRect(x: 200, y: 200, width: 700, height: 450), ownerName: String(localized: "Fake window"),
                        title: String(localized: "Test"), isPanel: false)]
        },
        window: { _, _ in (drawing(CGSize(width: 700, height: 450), label: String(localized: "Fake window")), 2) })

    /// Um degradê com o nome e o tamanho em pontos, em 2x.
    static func drawing(_ size: CGSize, label: String) -> CGImage {
        let w = max(2, Int(size.width * 2)), h = max(2, Int(size.height * 2))
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let colors = [CGColor(srgbRed: 0.1, green: 0.5, blue: 0.45, alpha: 1), CGColor(srgbRed: 0.2, green: 0.3, blue: 0.85, alpha: 1)]
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: w, y: h), options: [])
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let text = NSAttributedString(string: "\(label)\n\(Int(size.width)) × \(Int(size.height))", attributes: [
            .font: NSFont.systemFont(ofSize: CGFloat(max(12, min(w, h) / 12)), weight: .bold), .foregroundColor: NSColor.white,
        ])
        text.draw(at: CGPoint(x: CGFloat(w) / 12, y: CGFloat(h) / 2 - text.size().height / 2))
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()!
    }
}
