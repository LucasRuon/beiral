import AppKit
import Combine

/// A moldura em volta da imagem: degradê ou papel de parede, margem, cantos e sombra.
struct EditorBackground: Equatable {
    var style: WindowBackground = .ocean
    var padding: CGFloat = 48 // pontos
    var cornerRadius: CGFloat = 12 // pontos
    var shadow = true
}

/// O que está sendo editado: a imagem, os objetos, o corte, o fundo e o desfazer. Portado do Printou.
@MainActor
final class EditorDocument: ObservableObject {
    /// Limites para não pedir um contexto que o Mac não aguenta.
    nonisolated static let maxSide: CGFloat = 30_000
    nonisolated static let maxPixels: CGFloat = 100_000_000

    private(set) var base: CGImage
    let pixelScale: CGFloat

    @Published var annotations: [Annotation] = []
    @Published var cropRect: CGRect
    @Published var selectedID: UUID? { didSet { if selectedID != oldValue { styleCheckpointID = nil } } }
    @Published var tool: AnnotationTool = .arrow { didSet { if tool != .select { selectedID = nil } } }
    // Cada controle muda só a própria propriedade do objeto selecionado.
    @Published var color: CGColor = NSColor.systemRed.cgColor { didSet { applyStyle { $0.color = color } } }
    @Published var lineWidth: CGFloat = 4 {
        didSet {
            applyStyle {
                $0.width = pixelWidth
                if $0.kind == .text { $0.fontSize = fontSize }
            }
        }
    }
    @Published var background: EditorBackground?
    /// Redimensionamento como proporção do tamanho natural: assim juntar uma imagem ou cortar não distorce.
    @Published private var outputScale: CGSize?
    /// Tamanho do arquivo exportado; `nil` é o natural.
    var outputSize: CGSize? {
        get { outputScale.map { CGSize(width: (naturalSize.width * $0.width).rounded(), height: (naturalSize.height * $0.height).rounded()) } }
        set { outputScale = newValue.map { CGSize(width: $0.width / naturalSize.width, height: $0.height / naturalSize.height) } }
    }
    /// Durante um arrasto, borrão e pixelado usam o último cálculo; o novo sai ao soltar.
    var holdsEffects = false
    @Published var counterStart = 1
    /// Zoom sobre o tamanho real (1 = 100%); `nil` ajusta à janela.
    @Published var zoom: CGFloat?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    private var undoStack: [State] = []
    private var redoStack: [State] = []
    private var styleCheckpointID: UUID?
    private var effectsCache: (key: [String], effects: EditorEffects)?
    private var wallpaperCache: (screen: CGDirectDisplayID?, image: CGImage?)?

    private var savedContent: State
    private var savedBackground: EditorBackground?
    private var savedOutputScale: CGSize?

    private struct State {
        var annotations: [Annotation]
        var cropRect: CGRect
        var base: CGImage
    }

    init(image: CGImage, pixelScale: CGFloat) {
        base = image
        self.pixelScale = max(1, pixelScale)
        cropRect = CGRect(origin: .zero, size: image.pixelSize)
        savedContent = State(annotations: [], cropRect: CGRect(origin: .zero, size: image.pixelSize), base: image)
    }

    var isDirty: Bool {
        base !== savedContent.base || cropRect != savedContent.cropRect ||
        !annotations.elementsEqual(savedContent.annotations, by: { $0.hasSameContent(as: $1) }) ||
        background != savedBackground || outputScale != savedOutputScale
    }

    /// Guarda o estado aberto ou salvo, sem mexer no desfazer.
    func markSaved() {
        savedContent = State(annotations: annotations, cropRect: cropRect, base: base)
        savedBackground = background
        savedOutputScale = outputScale
    }

    var fullRect: CGRect { CGRect(origin: .zero, size: base.pixelSize) }
    var pixelWidth: CGFloat { lineWidth * pixelScale }
    var fontSize: CGFloat { (12 + lineWidth * 3) * pixelScale }
    var isCropped: Bool { cropRect != fullRect }
    var paddingPx: CGFloat { (background?.padding ?? 0) * pixelScale }

    var nextCounter: Int {
        let numbers = annotations.filter { $0.kind == .counter }.map(\.number)
        return numbers.max().map { $0 + 1 } ?? counterStart
    }

    /// O tamanho do arquivo com o corte e a margem do fundo, em pixels.
    var naturalSize: CGSize {
        let p = paddingPx
        return CGSize(width: cropRect.width + 2 * p, height: cropRect.height + 2 * p)
    }

    nonisolated static func fits(_ size: CGSize) -> Bool {
        size.width >= 1 && size.height >= 1 && size.width <= maxSide && size.height <= maxSide &&
        size.width * size.height <= maxPixels
    }

    /// Voltar ao tamanho natural limpa o redimensionamento. `false` quando o pedido é grande demais.
    @discardableResult
    func resizeOutput(to size: CGSize) -> Bool {
        let s = CGSize(width: size.width.rounded(), height: size.height.rounded())
        guard s.width >= 1, s.height >= 1 else { return false }
        if s == naturalSize { outputSize = nil; return true }
        guard Self.fits(s) else { return false }
        outputSize = s
        return true
    }

    func toggleBackground() {
        background = background == nil ? EditorBackground() : nil
    }

    func wallpaper(for screen: NSScreen?) -> CGImage? {
        guard background?.style == .wallpaper, let screen = screen ?? NSScreen.main else { return nil }
        let id = screen.displayID
        if let cache = wallpaperCache, cache.screen == id { return cache.image }
        let image = WindowBackdrop.wallpaper(for: screen)
        wallpaperCache = (id, image)
        return image
    }

    // MARK: Várias imagens

    /// Põe a imagem à direita e aumenta a tela. `false` quando o resultado seria grande demais.
    @discardableResult
    func insertImage(_ image: CGImage, scale: CGFloat) -> Bool {
        let factor = pixelScale / max(1, scale) // mesma densidade
        let size = CGSize(width: (CGFloat(image.width) * factor).rounded(), height: (CGFloat(image.height) * factor).rounded())
        let gap = 24 * pixelScale
        let rect = CGRect(x: fullRect.maxX + gap, y: 0, width: size.width, height: size.height)
        let canvas = fullRect.union(rect.insetBy(dx: -gap, dy: 0)).integral
        guard Self.fits(canvas.size) else { return false }
        checkpoint()
        guard expandCanvas(toInclude: rect.insetBy(dx: -gap, dy: 0)) else { return false }
        annotations.append(Annotation(kind: .image, color: CGColor(gray: 0, alpha: 1), width: 0,
                                      start: rect.origin, end: CGPoint(x: rect.maxX, y: rect.maxY), image: image))
        // Cortada antes: a imagem nova precisa aparecer.
        cropRect = fullRect
        tool = .select
        selectedID = annotations.last?.id
        return true
    }

    /// Aumenta a tela transparente até conter `rect`; o conteúdo anda quando ela cresce para cima ou para a esquerda.
    @discardableResult
    func expandCanvas(toInclude rect: CGRect) -> Bool {
        let union = fullRect.union(rect).integral
        guard union != fullRect else { return true }
        guard Self.fits(union.size) else { return false }
        let dx = -union.minX, dy = -union.minY
        guard let ctx = makeTopLeftContext(width: Int(union.width), height: Int(union.height)) else { return false }
        drawImageTopLeft(base, in: CGRect(x: dx, y: dy, width: CGFloat(base.width), height: CGFloat(base.height)), ctx: ctx)
        guard let newBase = ctx.makeImage() else { return false }
        let wasFull = !isCropped
        base = newBase
        effectsCache = nil
        let shift = CGPoint(x: dx, y: dy)
        for i in annotations.indices { annotations[i].offset(by: shift) }
        cropRect = wasFull ? fullRect : cropRect.offsetBy(dx: dx, dy: dy)
        return true
    }

    // MARK: Efeitos

    var needsEffects: Bool { annotations.contains { $0.kind == .pixelate || $0.kind == .blur } }

    /// Calculados sobre a imagem com as acrescentadas: borrar uma delas tem de esconder o que está nela.
    var effects: EditorEffects {
        let images = annotations.filter { $0.kind == .image }
        let key = images.map { "\($0.id) \($0.start) \($0.end)" }
        if let effectsCache, holdsEffects || effectsCache.key == key { return effectsCache.effects }
        var source = base
        if !images.isEmpty, let ctx = makeTopLeftContext(width: base.width, height: base.height) {
            drawImageTopLeft(base, in: fullRect, ctx: ctx)
            for image in images { AnnotationRenderer.drawShape(image, in: ctx) }
            source = ctx.makeImage() ?? base
        }
        let effects = EditorEffects(base: source, pixelScale: pixelScale)
        effectsCache = (key, effects)
        return effects
    }

    // MARK: Desfazer

    func index(of id: UUID?) -> Int? {
        guard let id else { return nil }
        return annotations.firstIndex { $0.id == id }
    }

    /// Quanto o desfazer pode reter em telas antigas: cada expansão cria um bitmap do tamanho da tela.
    nonisolated static let maxUndoBytes = 600_000_000

    func checkpoint() {
        undoStack.append(State(annotations: annotations, cropRect: cropRect, base: base))
        if undoStack.count > 200 { undoStack.removeFirst() }
        while undoStack.count > 1, retainedUndoBytes > Self.maxUndoBytes { undoStack.removeFirst() }
        styleCheckpointID = nil
        redoStack.removeAll()
        changed()
    }

    private var retainedUndoBytes: Int {
        var seen: Set<ObjectIdentifier> = [ObjectIdentifier(base)]
        return undoStack.reduce(0) { total, s in
            seen.insert(ObjectIdentifier(s.base)).inserted ? total + s.base.bytesPerRow * s.base.height : total
        }
    }

    func undo() {
        guard let s = undoStack.popLast() else { return }
        redoStack.append(State(annotations: annotations, cropRect: cropRect, base: base))
        restore(s)
    }

    func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(State(annotations: annotations, cropRect: cropRect, base: base))
        restore(s)
    }

    private func restore(_ s: State) {
        if s.base !== base { base = s.base; effectsCache = nil }
        annotations = s.annotations
        cropRect = s.cropRect
        styleCheckpointID = nil
        if index(of: selectedID) == nil { selectedID = nil }
        changed()
    }

    private func changed() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    // MARK: Edição

    func add(_ a: Annotation) {
        checkpoint()
        annotations.append(a)
        expandIfNeeded()
    }

    /// Se o ajuste pedir, a tela cresce para caber o que passou da borda. Vem depois do `checkpoint` da ação.
    func expandIfNeeded(enabled: Bool = UserDefaults.standard.bool(forKey: Pref.captureExpandCanvas)) {
        guard enabled, !isCropped else { return }
        let margin = 16 * pixelScale
        let all = annotations.filter { $0.kind != .pixelate && $0.kind != .blur && $0.kind != .spotlight }
            .map { $0.bounds.insetBy(dx: -margin, dy: -margin) }
        guard var union = all.first else { return }
        for r in all.dropFirst() { union = union.union(r) }
        guard !fullRect.contains(union) else { return }
        expandCanvas(toInclude: union)
    }

    func duplicateSelected() {
        guard let i = index(of: selectedID) else { return }
        var copy = annotations[i]
        copy.id = UUID()
        copy.offset(by: CGPoint(x: 20 * pixelScale, y: 20 * pixelScale))
        if copy.kind == .counter { copy.number = nextCounter }
        checkpoint()
        annotations.append(copy)
        selectedID = copy.id
        expandIfNeeded()
    }

    func deleteSelected() {
        guard let i = index(of: selectedID) else { return }
        checkpoint()
        annotations.remove(at: i)
        selectedID = nil
    }

    func resetCrop() {
        guard isCropped else { return }
        checkpoint()
        cropRect = fullRect
    }

    private func applyStyle(_ change: (inout Annotation) -> Void) {
        guard let i = index(of: selectedID), annotations[i].kind != .image else { return }
        if styleCheckpointID != selectedID {
            checkpoint()
            styleCheckpointID = selectedID
        }
        change(&annotations[i])
    }

    // MARK: Exportar

    func render() -> CGImage? {
        holdsEffects = false // exportar no meio de um arrasto usa o efeito atual
        guard let ctx = makeTopLeftContext(width: base.width, height: base.height) else { return nil }
        AnnotationRenderer.draw(base: base, annotations: annotations, effects: needsEffects ? effects : nil, in: ctx)
        guard let full = ctx.makeImage() else { return nil }
        var image = full
        if isCropped {
            guard let cropped = full.cropping(to: cropRect.integral) else { return nil }
            image = cropped
        }
        if let background {
            guard let framed = Self.framed(image, background: background, pixelScale: pixelScale,
                                           wallpaper: wallpaper(for: nil)) else { return nil }
            image = framed
        }
        if let size = outputSize, Int(size.width) != image.width || Int(size.height) != image.height {
            guard Self.fits(size) else { return nil }
            guard let ctx = makeTopLeftContext(width: max(1, Int(size.width)), height: max(1, Int(size.height))) else { return nil }
            ctx.interpolationQuality = .high
            drawImageTopLeft(image, in: CGRect(origin: .zero, size: size), ctx: ctx)
            guard let resized = ctx.makeImage() else { return nil }
            image = resized
        }
        return image
    }

    static func framed(_ image: CGImage, background: EditorBackground, pixelScale: CGFloat, wallpaper: CGImage?) -> CGImage? {
        let pad = Int(background.padding * pixelScale)
        let w = image.width + 2 * pad, h = image.height + 2 * pad
        guard let ctx = makeTopLeftContext(width: w, height: h) else { return nil }
        WindowBackdrop.fill(background.style, rect: CGRect(x: 0, y: 0, width: w, height: h), wallpaper: wallpaper, in: ctx)
        let rect = CGRect(x: pad, y: pad, width: image.width, height: image.height)
        let radius = min(background.cornerRadius * pixelScale, rect.width / 2, rect.height / 2)
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.saveGState()
        // A sombra sai da própria imagem: onde ela é transparente (o vão entre duas) aparece o fundo.
        if background.shadow {
            ctx.setShadow(offset: CGSize(width: 0, height: 10 * pixelScale), blur: 30 * pixelScale, color: CGColor(gray: 0, alpha: 0.45))
        }
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.addPath(path)
        ctx.clip()
        drawImageTopLeft(image, in: rect, ctx: ctx)
        ctx.endTransparencyLayer()
        ctx.restoreGState()
        return ctx.makeImage()
    }
}
