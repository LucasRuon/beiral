import AppKit
import SwiftUI

/// What animates beside the closed notch while music plays.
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

    /// Size in the closed notch tab, for a notch of this height.
    func size(notchHeight h: CGFloat) -> CGSize {
        switch self {
        case .bars: CGSize(width: 16, height: h * 0.42)
        case .waves: CGSize(width: 22, height: h * 0.45)
        case .circle: CGSize(width: h * 0.5, height: h * 0.5)
        case .gif: CGSize(width: min(h - 8, 26), height: min(h - 8, 26))
        }
    }
}

/// Artwork color, brightened to stand out against black.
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

    /// The entire image reduced to a single point.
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

    /// Dark artwork stays visible: brightness has a minimum. Gray artwork stays white.
    nonisolated static func brightened(_ color: NSColor) -> NSColor {
        guard let c = color.usingColorSpace(.sRGB) else { return .white }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        guard s > 0.12 else { return .white }
        return NSColor(colorSpace: .sRGB, hue: h, saturation: min(s, 0.75), brightness: max(b, 0.9), alpha: 1)
    }
}

/// The user-selected GIF, copied to Beiral's folder (the original may move).
enum CustomGIF {
    static let maxBytes = 8 * 1024 * 1024
    /// In the app folder, outside the Shelf (otherwise it would appear as a stored file).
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

/// The GIF in memory, read once: the closed notch is redrawn many times per second.
@MainActor
final class GIFStore: ObservableObject {
    static let shared = GIFStore()
    @Published private(set) var image = NSImage(contentsOf: CustomGIF.url)
    /// After selecting or removing the file.
    func reload() { image = NSImage(contentsOf: CustomGIF.url) }
}

/// GIF that animates only while music plays.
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

    /// Clicks pass through to SwiftUI (clicking the visualization pauses music).
    private final class PassthroughImageView: NSImageView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
