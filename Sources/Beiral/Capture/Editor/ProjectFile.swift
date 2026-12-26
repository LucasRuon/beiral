import AppKit
import ImageIO
import UniformTypeIdentifiers

extension UTType {
    static let beiralProject = UTType(exportedAs: "com.lucasruon.beiral.project", conformingTo: .data)
}

enum ProjectError: LocalizedError {
    case unreadable

    var errorDescription: String? { String(localized: "The project is damaged or isn’t an editing project.") }
}

/// Editable project: the original image and objects. Uses the `.printou` format; files remain compatible after
/// saving.
struct EditorProject: Codable {
    /// `.beiral` is the native format (`.beiral`, the old name, also opens); `.printou` is read and rewritten.
    static let extensions = ["beiral", "meunotch", "printou"]

    static func isProject(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    struct Item: Codable {
        var kind: String
        var color: String
        var alpha: Double
        var width: Double
        var start: CGPoint
        var end: CGPoint
        var points: [CGPoint]
        var text: String
        var fontSize: Double
        var number: Int
        var imageData: Data?
    }

    struct Background: Codable {
        var name = ""
        var style: String
        var padding: CGFloat
        var cornerRadius: CGFloat
        var shadow: Bool

        /// The wallpaper is stored as `desktop` in the compatible format.
        init(_ b: EditorBackground) {
            style = b.style == .wallpaper ? "desktop" : b.style.rawValue
            padding = b.padding
            cornerRadius = b.cornerRadius
            shadow = b.shadow
        }

        var editor: EditorBackground {
            // `custom` (a custom image from the compatible format) is not supported: use the wallpaper instead.
            let value: WindowBackground = style == "desktop" || style == "custom" ? .wallpaper : WindowBackground(rawValue: style) ?? .ocean
            return EditorBackground(style: value, padding: padding, cornerRadius: cornerRadius, shadow: shadow)
        }
    }

    var version = 1
    var image: Data // PNG
    var pixelScale: Double
    var items: [Item]
    var crop: CGRect
    var background: Background?
    var outputSize: CGSize?
    var counterStart: Int

    @MainActor
    init?(doc: EditorDocument) {
        guard let png = CaptureOutput.encode(doc.base, format: .png, scale: doc.pixelScale) else { return nil }
        image = png
        pixelScale = doc.pixelScale
        var list: [Item] = []
        for a in doc.annotations {
            var data: Data?
            if let embedded = a.image {
                guard let png = CaptureOutput.encode(embedded, format: .png, scale: 1) else { return nil }
                data = png
            }
            let (hex, alpha) = Self.components(a.color)
            list.append(Item(kind: a.kind.rawValue, color: hex, alpha: alpha, width: a.width, start: a.start, end: a.end,
                             points: a.points, text: a.text, fontSize: a.fontSize, number: a.number, imageData: data))
        }
        items = list
        crop = doc.cropRect
        background = doc.background.map(Background.init)
        outputSize = doc.outputSize
        counterStart = doc.counterStart
    }

    func write(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    static func read(from url: URL) throws -> EditorProject {
        do { return try JSONDecoder().decode(EditorProject.self, from: Data(contentsOf: url)) }
        catch is DecodingError { throw ProjectError.unreadable }
    }

    /// Rebuilds the document. Projects with unknown objects are rejected: saving over them would lose those objects.
    @MainActor
    func makeDocument() throws -> EditorDocument {
        guard version == 1, let base = Self.decode(image), EditorDocument.fits(base.pixelSize) else { throw ProjectError.unreadable }
        let doc = EditorDocument(image: base, pixelScale: pixelScale)
        doc.annotations = try items.map { i in
            guard let kind = AnnotationTool(rawValue: i.kind), let color = Self.color(i.color, alpha: i.alpha) else {
                throw ProjectError.unreadable
            }
            var embedded: CGImage?
            if let data = i.imageData {
                guard let decoded = Self.decode(data) else { throw ProjectError.unreadable }
                embedded = decoded
            }
            return Annotation(kind: kind, color: color, width: i.width, start: i.start, end: i.end, points: i.points,
                              text: i.text, fontSize: i.fontSize, number: i.number, image: embedded)
        }
        let area = crop.intersection(doc.fullRect)
        doc.cropRect = area.isEmpty ? doc.fullRect : area
        doc.background = background?.editor
        doc.outputSize = outputSize.flatMap { EditorDocument.fits($0) ? $0 : nil }
        doc.counterStart = counterStart
        doc.markSaved()
        return doc
    }

    private static func decode(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    static func components(_ color: CGColor) -> (hex: String, alpha: Double) {
        guard let c = NSColor(cgColor: color)?.usingColorSpace(.sRGB) else { return ("#000000", 1) }
        let channel = { (v: CGFloat) in Int((min(1, max(0, v)) * 255).rounded()) }
        return (String(format: "#%02X%02X%02X", channel(c.redComponent), channel(c.greenComponent), channel(c.blueComponent)),
                c.alphaComponent)
    }

    static func color(_ hex: String, alpha: Double) -> CGColor? {
        let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        return CGColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: alpha)
    }
}
