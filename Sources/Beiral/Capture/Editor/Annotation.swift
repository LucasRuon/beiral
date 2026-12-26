import AppKit
import CoreImage

enum AnnotationTool: String, CaseIterable, Identifiable {
    case select, arrow, line, rectangle, filledRectangle, ellipse, pen, highlighter, text, counter, pixelate, blur, spotlight, crop, image

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .rectangle: "rectangle"
        case .filledRectangle: "rectangle.fill"
        case .ellipse: "circle"
        case .pen: "scribble"
        case .highlighter: "highlighter"
        case .text: "textformat"
        case .counter: "1.circle"
        case .pixelate: "checkerboard.rectangle"
        case .blur: "drop.halffull"
        case .spotlight: "flashlight.on.fill"
        case .crop: "crop"
        case .image: "photo"
        }
    }

    var name: String {
        switch self {
        case .select: String(localized: "Select and Move")
        case .arrow: String(localized: "Arrow")
        case .line: String(localized: "Line")
        case .rectangle: String(localized: "Rectangle")
        case .filledRectangle: String(localized: "Filled Rectangle")
        case .ellipse: String(localized: "Ellipse")
        case .pen: String(localized: "Pen")
        case .highlighter: String(localized: "Highlighter")
        case .text: String(localized: "Text")
        case .counter: String(localized: "Counter")
        case .pixelate: String(localized: "Pixelate")
        case .blur: String(localized: "Blur")
        case .spotlight: String(localized: "Spotlight")
        case .crop: String(localized: "Crop")
        case .image: String(localized: "Image")
        }
    }

    var title: String { "\(name) (\(String(shortcut).uppercased()))" }

    /// Letra de cada ferramenta.
    var shortcut: Character {
        switch self {
        case .select: "v"
        case .arrow: "a"
        case .line: "l"
        case .rectangle: "r"
        case .filledRectangle: "f"
        case .ellipse: "e"
        case .pen: "d"
        case .highlighter: "m"
        case .text: "t"
        case .counter: "c"
        case .pixelate: "p"
        case .blur: "u"
        case .spotlight: "h"
        case .crop: "k"
        case .image: "\u{0}" // entra com ⌘I, ⇧⌘I, ⌘V ou arrastando
        }
    }

    /// Tools that create an object by dragging.
    var isDragShape: Bool {
        switch self {
        case .arrow, .line, .rectangle, .filledRectangle, .ellipse, .pen, .highlighter, .pixelate, .blur, .spotlight: true
        default: false
        }
    }
}

/// Um objeto desenhado sobre a imagem, em pixels a partir do alto à esquerda. Portado do Printou.
struct Annotation: Identifiable {
    var id = UUID()
    var kind: AnnotationTool
    var color: CGColor
    var width: CGFloat
    var start: CGPoint
    var end: CGPoint
    var points: [CGPoint] = []
    var text = ""
    var fontSize: CGFloat = 0
    var number = 0
    /// Imagem embutida: é assim que várias capturas dividem a mesma tela.
    var image: CGImage?

    /// Mesmo desenho, sem olhar a identidade do objeto.
    func hasSameContent(as other: Annotation) -> Bool {
        kind == other.kind && color == other.color && width == other.width &&
        start == other.start && end == other.end && points == other.points &&
        text == other.text && fontSize == other.fontSize && number == other.number &&
        image === other.image
    }

    var rect: CGRect { CGRect(p1: start, p2: end) }

    var counterDiameter: CGFloat { max(26, width * 6) }

    var font: NSFont { NSFont.systemFont(ofSize: fontSize, weight: .bold) }

    var textSize: CGSize {
        NSAttributedString(string: text.isEmpty ? " " : text, attributes: [.font: font]).size()
    }

    var bounds: CGRect {
        switch kind {
        case .pen, .highlighter:
            guard let first = points.first else { return .zero }
            var r = CGRect(origin: first, size: .zero)
            for p in points { r = r.union(CGRect(origin: p, size: .zero)) }
            return r.insetBy(dx: -width * 2, dy: -width * 2)
        case .text:
            return CGRect(origin: start, size: textSize)
        case .counter:
            let d = counterDiameter
            return CGRect(x: start.x - d / 2, y: start.y - d / 2, width: d, height: d)
        case .arrow, .line:
            return rect.insetBy(dx: -width * 3, dy: -width * 3)
        default:
            return rect.insetBy(dx: -width / 2, dy: -width / 2)
        }
    }

    func hitTest(_ p: CGPoint, tolerance: CGFloat) -> Bool {
        switch kind {
        case .arrow, .line:
            return distance(from: p, toSegment: start, end) < tolerance + width
        case .pen, .highlighter:
            return zip(points, points.dropFirst()).contains { distance(from: p, toSegment: $0, $1) < tolerance + width * 2 }
        case .rectangle, .ellipse:
            let outer = rect.insetBy(dx: -tolerance - width, dy: -tolerance - width)
            let inner = rect.insetBy(dx: tolerance + width, dy: tolerance + width)
            return outer.contains(p) && !(inner.width > 0 && inner.height > 0 && inner.contains(p))
        default:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        }
    }

    mutating func offset(by d: CGPoint) {
        start = start + d
        end = end + d
        points = points.map { $0 + d }
    }
}

func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
    let dx = b.x - a.x, dy = b.y - a.y
    let len2 = dx * dx + dy * dy
    guard len2 > 0 else { return p.distance(to: a) }
    let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
    return p.distance(to: CGPoint(x: a.x + t * dx, y: a.y + t * dy))
}

/// A imagem (com as acrescentadas) já pixelada e borrada; cada objeto só mostra o seu recorte.
/// Cada filtro só é calculado quando um objeto o usa.
final class EditorEffects {
    private static let context = CIContext()
    private let source: CIImage
    private let pixelScale: CGFloat

    init(base: CGImage, pixelScale: CGFloat) {
        source = CIImage(cgImage: base)
        self.pixelScale = pixelScale
    }

    private(set) lazy var pixelated: CGImage? = filtered("CIPixellate", [kCIInputScaleKey: 12 * pixelScale,
                                                                         kCIInputCenterKey: CIVector(x: 0, y: 0)])
    private(set) lazy var blurred: CGImage? = filtered("CIGaussianBlur", [kCIInputRadiusKey: 10 * pixelScale])

    private func filtered(_ name: String, _ parameters: [String: Any]) -> CGImage? {
        let output = source.clampedToExtent().applyingFilter(name, parameters: parameters).cropped(to: source.extent)
        return Self.context.createCGImage(output, from: source.extent)
    }
}

/// Como os objetos são desenhados (Ajustes > Captura).
struct AnnotationStyle {
    var shadows = true

    static var current: AnnotationStyle {
        AnnotationStyle(shadows: UserDefaults.standard.object(forKey: Pref.captureObjectShadow) as? Bool ?? true)
    }
}

enum AnnotationRenderer {
    /// Desenha a imagem e os objetos num contexto com a origem no alto.
    static func draw(base: CGImage, annotations: [Annotation], effects: EditorEffects?, in ctx: CGContext,
                     hiddenID: UUID? = nil, style: AnnotationStyle = .current) {
        let full = CGRect(origin: .zero, size: base.pixelSize)
        // Numa camada à parte, o efeito pode substituir os pixels sem furar o que está atrás.
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        drawImageTopLeft(base, in: full, ctx: ctx)

        // Imagens embutidas vêm antes dos efeitos: borrar e pixelar valem também sobre elas.
        for a in annotations where a.kind == .image { drawShape(a, in: ctx, style: style) }

        for a in annotations where a.kind == .pixelate || a.kind == .blur {
            guard let img = a.kind == .pixelate ? effects?.pixelated : effects?.blurred else { continue }
            ctx.saveGState()
            ctx.clip(to: a.rect)
            // Substitui em vez de sobrepor: nas bordas transparentes o original não pode aparecer por baixo.
            ctx.setBlendMode(.copy)
            drawImageTopLeft(img, in: full, ctx: ctx)
            ctx.restoreGState()
        }
        ctx.endTransparencyLayer()

        let spots = annotations.filter { $0.kind == .spotlight && $0.rect.width > 1 }
        if !spots.isEmpty {
            // Uma camada: assim dois holofotes sobrepostos não se escurecem um ao outro.
            ctx.saveGState()
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.55))
            ctx.fill(full)
            ctx.setBlendMode(.clear)
            for s in spots {
                ctx.addPath(CGPath(roundedRect: s.rect, cornerWidth: min(8, s.rect.width / 2),
                                   cornerHeight: min(8, s.rect.height / 2), transform: nil))
                ctx.fillPath()
            }
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }

        for a in annotations where a.id != hiddenID && a.kind != .image {
            drawShape(a, in: ctx, style: style)
        }
    }

    static func drawShape(_ a: Annotation, in ctx: CGContext, style: AnnotationStyle = .current) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(a.color)
        ctx.setFillColor(a.color)
        ctx.setLineWidth(a.width)
        let shadow: CGColor? = style.shadows ? CGColor(gray: 0, alpha: 0.35) : nil

        switch a.kind {
        case .arrow:
            ctx.setShadow(offset: CGSize(width: 0, height: a.width * 0.3), blur: a.width * 1.2, color: shadow)
            if let path = arrowPath(from: a.start, to: a.end, width: a.width) {
                ctx.addPath(path)
                ctx.fillPath()
            }
        case .line:
            ctx.setShadow(offset: CGSize(width: 0, height: a.width * 0.3), blur: a.width, color: shadow)
            ctx.move(to: a.start)
            ctx.addLine(to: a.end)
            ctx.strokePath()
        case .rectangle:
            ctx.setShadow(offset: CGSize(width: 0, height: a.width * 0.3), blur: a.width, color: shadow)
            let r = a.rect
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(a.width, r.width / 2), cornerHeight: min(a.width, r.height / 2), transform: nil))
            ctx.strokePath()
        case .filledRectangle:
            let r = a.rect
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(a.width, r.width / 2), cornerHeight: min(a.width, r.height / 2), transform: nil))
            ctx.fillPath()
        case .ellipse:
            ctx.setShadow(offset: CGSize(width: 0, height: a.width * 0.3), blur: a.width, color: shadow)
            ctx.strokeEllipse(in: a.rect)
        case .pen:
            strokePoints(a.points, in: ctx)
        case .highlighter:
            ctx.setBlendMode(.multiply)
            ctx.setStrokeColor(a.color.copy(alpha: 0.4) ?? a.color)
            ctx.setLineWidth(a.width * 4)
            ctx.setLineCap(.square)
            strokePoints(a.points, in: ctx)
        case .text:
            drawText(a, in: ctx, style: style)
        case .counter:
            let d = a.counterDiameter
            let r = CGRect(x: a.start.x - d / 2, y: a.start.y - d / 2, width: d, height: d)
            ctx.setShadow(offset: CGSize(width: 0, height: d * 0.04), blur: d * 0.15, color: shadow)
            ctx.fillEllipse(in: r)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
            ctx.setLineWidth(max(2, d * 0.06))
            ctx.strokeEllipse(in: r.insetBy(dx: d * 0.03, dy: d * 0.03))
            let str = NSAttributedString(string: "\(a.number)", attributes: [
                .font: NSFont.systemFont(ofSize: d * 0.52, weight: .bold),
                .foregroundColor: NSColor.white,
            ])
            let size = str.size()
            withNSContext(ctx) { str.draw(at: CGPoint(x: a.start.x - size.width / 2, y: a.start.y - size.height / 2)) }
        case .image:
            if let img = a.image {
                ctx.setShadow(offset: CGSize(width: 0, height: 4), blur: 16, color: shadow)
                drawImageTopLeft(img, in: a.rect, ctx: ctx)
            }
        case .pixelate, .blur, .spotlight, .select, .crop:
            break
        }
    }

    static func drawText(_ a: Annotation, in ctx: CGContext, style: AnnotationStyle = .current) {
        let shadow = NSShadow()
        shadow.shadowColor = style.shadows ? NSColor.black.withAlphaComponent(0.45) : .clear
        shadow.shadowBlurRadius = a.fontSize * 0.12
        shadow.shadowOffset = CGSize(width: 0, height: -a.fontSize * 0.04)
        let str = NSAttributedString(string: a.text, attributes: [
            .font: a.font,
            .foregroundColor: NSColor(cgColor: a.color) ?? .red,
            .shadow: shadow,
        ])
        withNSContext(ctx) { str.draw(at: a.start) }
    }

    static func withNSContext(_ ctx: CGContext, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        body()
        NSGraphicsContext.restoreGraphicsState()
    }

    static func strokePoints(_ points: [CGPoint], in ctx: CGContext) {
        guard let first = points.first else { return }
        ctx.move(to: first)
        if points.count == 1 {
            ctx.addLine(to: first + CGPoint(x: 0.1, y: 0))
        } else {
            // Curva suave pelos pontos médios.
            for i in 1..<points.count {
                let mid = CGPoint(x: (points[i - 1].x + points[i].x) / 2, y: (points[i - 1].y + points[i].y) / 2)
                ctx.addQuadCurve(to: mid, control: points[i - 1])
            }
            ctx.addLine(to: points[points.count - 1])
        }
        ctx.strokePath()
    }

    /// Seta com haste que afina e ponta triangular.
    static func arrowPath(from s: CGPoint, to e: CGPoint, width w: CGFloat) -> CGPath? {
        let dx = e.x - s.x, dy = e.y - s.y
        let len = hypot(dx, dy)
        guard len > 2 else { return nil }
        let u = CGPoint(x: dx / len, y: dy / len)
        let n = CGPoint(x: -u.y, y: u.x)
        let headLen = min(len * 0.7, max(w * 4.5, 16))
        let headHalf = headLen * 0.55
        let shaftHalf = w * 0.55
        let tailHalf = w * 0.2
        let base = e - u * headLen
        let path = CGMutablePath()
        path.addLines(between: [
            s + n * tailHalf,
            base + n * shaftHalf,
            base + n * headHalf,
            e,
            base - n * headHalf,
            base - n * shaftHalf,
            s - n * tailHalf,
        ])
        path.closeSubpath()
        return path
    }
}

extension CGPoint {
    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: CGPoint, s: CGFloat) -> CGPoint { CGPoint(x: a.x * s, y: a.y * s) }
    func distance(to p: CGPoint) -> CGFloat { hypot(x - p.x, y - p.y) }
}
