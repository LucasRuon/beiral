import AppKit
import SwiftUI

/// O que se mexe ao lado do notch fechado enquanto a música toca.
enum MusicVisual: String, CaseIterable, Identifiable {
    case bars, waves, circle, gif
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bars: String(localized: "Spectrogram")
        case .waves: String(localized: "Waves")
        case .circle: String(localized: "Vibrant Circle")
        case .gif: "GIF"
        }
    }

    /// Tamanho na aba do notch fechado, para um notch desta altura.
    func size(notchHeight h: CGFloat) -> CGSize {
        switch self {
        case .bars: CGSize(width: 16, height: h * 0.42)
        case .waves: CGSize(width: 22, height: h * 0.45)
        case .circle: CGSize(width: h * 0.5, height: h * 0.5)
        case .gif: CGSize(width: min(h - 8, 26), height: min(h - 8, 26))
        }
    }
}

/// A cor da capa, clareada para aparecer sobre o preto.
@MainActor
enum ArtworkColor {
    private static var last: (image: NSImage, color: NSColor)?

    static func of(_ image: NSImage?) -> NSColor {
        guard let image else { return .white }
        if let last, last.image === image { return last.color }
        let color = average(image).map(brightened) ?? .white
        last = (image, color)
        return color
    }

    /// A imagem inteira reduzida a um ponto.
    nonisolated static func average(_ image: NSImage) -> NSColor? {
        var rect = NSRect(origin: .zero, size: image.size)
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return NSColor(srgbRed: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
    }

    /// Capa escura não some: o brilho tem um mínimo. Capa cinza continua branca.
    nonisolated static func brightened(_ color: NSColor) -> NSColor {
        guard let c = color.usingColorSpace(.sRGB) else { return .white }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        guard s > 0.12 else { return .white }
        return NSColor(colorSpace: .sRGB, hue: h, saturation: min(s, 0.75), brightness: max(b, 0.9), alpha: 1)
    }
}

/// O GIF escolhido por você, copiado para a pasta do Beiral (o original pode sair do lugar).
enum CustomGIF {
    static let maxBytes = 8 * 1024 * 1024
    /// Na pasta do app, fora da bandeja (senão apareceria como um arquivo guardado).
    static var url: URL { TrayStore.supportDirectory.deletingLastPathComponent().appendingPathComponent("visualizacao.gif") }

    enum Failure: LocalizedError {
        case notGIF, tooBig
        var errorDescription: String? {
            switch self {
            case .notGIF: String(localized: "The file isn’t a GIF.")
            case .tooBig: String(localized: "The GIF is over 8 MB. Choose a smaller one.")
            }
        }
    }

    static func install(_ source: URL, at destination: URL = url) throws {
        let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= maxBytes else { throw Failure.tooBig }
        let data = try Data(contentsOf: source)
        guard data.starts(with: Array("GIF8".utf8)), NSImage(data: data) != nil else { throw Failure.notGIF }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destination, options: .atomic)
    }
}

/// O GIF na memória, lido uma vez: o notch fechado é redesenhado muitas vezes por segundo.
@MainActor
final class GIFStore: ObservableObject {
    static let shared = GIFStore()
    @Published private(set) var image = NSImage(contentsOf: CustomGIF.url)
    /// Depois de escolher ou remover o arquivo.
    func reload() { image = NSImage(contentsOf: CustomGIF.url) }
}

/// GIF que anda só enquanto a música toca.
struct GIFView: NSViewRepresentable {
    let image: NSImage
    let isPlaying: Bool

    func makeNSView(context: Context) -> NSImageView {
        let view = PassthroughImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        view.setContentCompressionResistancePriority(.init(1), for: .vertical)
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        if view.image !== image { view.image = image }
        view.animates = isPlaying
    }

    /// Cliques seguem para o SwiftUI (tocar na visualização pausa a música).
    private final class PassthroughImageView: NSImageView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
