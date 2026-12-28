import AppKit
import Combine

/// The frame around the image: gradient or wallpaper, margin, corners, and shadow.
struct EditorBackground: Equatable {
    var style: WindowBackground = .ocean
    var padding: CGFloat = 48 // points
    var cornerRadius: CGFloat = 12 // points
    var shadow = true
}

/// The editing state: image, objects, crop, background, and undo history.
@MainActor
final class EditorDocument: ObservableObject {
    /// Limits avoid requesting a context too large for the Mac to handle.
    nonisolated static let maxSide: CGFloat = 30_000
    nonisolated static let maxPixels: CGFloat = 100_000_000

    private(set) var base: CGImage
    let pixelScale: CGFloat

    @Published var annotations: [Annotation] = []
    @Published var cropRect: CGRect
    @Published var selectedID: UUID? { didSet { if selectedID != oldValue { styleCheckpointID = nil } } }
    @Published var tool: AnnotationTool = .arrow { didSet { if tool != .select { selectedID = nil } } }
    // Each control changes only its own property on the selected object.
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
    /// Resize as a proportion of the natural size, so adding an image or cropping does not distort it.
    @Published private var outputScale: CGSize?
    /// Exported file size; `nil` means natural size.
    var outputSize: CGSize? {
        get { outputScale.map { CGSize(width: (naturalSize.width * $0.width).rounded(), height: (naturalSize.height * $0.height).rounded()) } }
        set { outputScale = newValue.map { CGSize(width: $0.width / naturalSize.width, height: $0.height / naturalSize.height) } }
    }
    /// During a drag, blur and pixelation use the last computed result; recompute on release.
    var holdsEffects = false
    @Published var counterStart = 1
    /// Zoom relative to actual size (1 = 100%); `nil` fits the window.
    @Published var zoom: CGFloat?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    private var undoStack: [State] = []
    private var redoStack: [State] = []
    private var styleCheckpointID: UUID?
    private var effectsCache: (key: [String], effects: EditorEffects)?
    private var wallpaperCache: (screen: CGDirectDisplayID?, image: CGImage?)?

    private var saved: Contents

    /// What saving writes: two equal contents are the same image.
    struct Contents: Equatable {
        fileprivate var base: CGImage
        fileprivate var annotations: [Annotation] = []
        fileprivate var cropRect: CGRect
        fileprivate var background: EditorBackground?
        fileprivate var outputScale: CGSize?

        static func == (a: Contents, b: Contents) -> Bool {
            a.base === b.base && a.cropRect == b.cropRect &&
            a.annotations.elementsEqual(b.annotations, by: { $0.hasSameContent(as: $1) }) &&
            a.background == b.background && a.outputScale == b.outputScale
        }
    }

    private struct State {
        var annotations: [Annotation]
        var cropRect: CGRect
        var base: CGImage
    }

    init(image: CGImage, pixelScale: CGFloat) {
        base = image
        self.pixelScale = max(1, pixelScale)
        cropRect = CGRect(origin: .zero, size: image.pixelSize)
        saved = Contents(base: image, cropRect: CGRect(origin: .zero, size: image.pixelSize))
    }

    var contents: Contents {
        Contents(base: base, annotations: annotations, cropRect: cropRect, background: background, outputScale: outputScale)
    }
    var isDirty: Bool { contents != saved }

    /// Stores the opened or saved state without changing undo history.
    func markSaved() { saved = contents }

    var fullRect: CGRect { CGRect(origin: .zero, size: base.pixelSize) }
    var pixelWidth: CGFloat { lineWidth * pixelScale }
    var fontSize: CGFloat { (12 + lineWidth * 3) * pixelScale }
    var isCropped: Bool { cropRect != fullRect }
    var paddingPx: CGFloat { (background?.padding ?? 0) * pixelScale }

    var nextCounter: Int {
        let numbers = annotations.filter { $0.kind == .counter }.map(\.number)
        return numbers.max().map { $0 + 1 } ?? counterStart
    }

    /// File dimensions with the crop and background margin, in pixels.
    var naturalSize: CGSize {
        let p = paddingPx
        return CGSize(width: cropRect.width + 2 * p, height: cropRect.height + 2 * p)
    }

    nonisolated static func fits(_ size: CGSize) -> Bool {
        size.width >= 1 && size.height >= 1 && size.width <= maxSide && size.height <= maxSide &&
        size.width * size.height <= maxPixels
    }

    /// Returning to natural size clears resizing. `false` if the requested size is too large.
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

    // MARK: Multiple images

    /// Places the image to the right and expands the canvas. `false` if the result would be too large.
    @discardableResult
    func insertImage(_ image: CGImage, scale: CGFloat) -> Bool {
        let factor = pixelScale / max(1, scale) // same density
        let size = CGSize(width: (CGFloat(image.width) * factor).rounded(), height: (CGFloat(image.height) * factor).rounded())
        let gap = 24 * pixelScale
        let rect = CGRect(x: fullRect.maxX + gap, y: 0, width: size.width, height: size.height)
        let canvas = fullRect.union(rect.insetBy(dx: -gap, dy: 0)).integral
        guard Self.fits(canvas.size) else { return false }
        checkpoint()
        guard expandCanvas(toInclude: rect.insetBy(dx: -gap, dy: 0)) else { return false }
        annotations.append(Annotation(kind: .image, color: CGColor(gray: 0, alpha: 1), width: 0,
                                      start: rect.origin, end: CGPoint(x: rect.maxX, y: rect.maxY), image: image))
        // Previously cropped: the new image must be visible.
        cropRect = fullRect
        tool = .select
        selectedID = annotations.last?.id
        return true
    }

    /// Expands the transparent canvas to contain `rect`; content shifts when it grows upward or to the left.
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

    // MARK: Effects

    var needsEffects: Bool { annotations.contains { $0.kind == .pixelate || $0.kind == .blur } }

    /// Computed from the image including added images: blurring an added image must hide its contents.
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

    // MARK: Undo

    func index(of id: UUID?) -> Int? {
        guard let id else { return nil }
        return annotations.firstIndex { $0.id == id }
    }

    /// How much undo can retain in old canvases: each expansion creates a bitmap the size of the canvas.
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

    // MARK: Editing

    func add(_ a: Annotation) {
        checkpoint()
        annotations.append(a)
        expandIfNeeded()
    }

    /// If enabled in settings, expands the canvas to fit content beyond its edge. Runs after the action's `checkpoint`.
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

    // MARK: Export

    func render() -> CGImage? {
        holdsEffects = false // exporting during a drag uses the current effect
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
        // The shadow comes from the image itself: transparent areas (the gap between two images) show the background.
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
