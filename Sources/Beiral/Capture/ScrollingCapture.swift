import AppKit
import SwiftUI

/// Captures the selected area as you (or Beiral) scroll, then stitches the frames together.
@MainActor
final class ScrollingCaptureSession {
    final class Model: ObservableObject {
        @Published var length = 0
        @Published var status = ScrollingCaptureSession.idleStatus
        @Published var autoScrolling = false
        @Published var horizontal = false
        @Published var preview: CGImage?
    }

    nonisolated static let idleStatus = String(localized: "Scroll slowly down or sideways")
    private static let previewBox = CGSize(width: 220, height: 420)

    private(set) static var current: ScrollingCaptureSession?

    private let screen: NSScreen
    /// Points from the top of the screen.
    private let rect: CGRect
    private let sRGB: Bool
    private let deliver: (CGImage, CGFloat) -> Void
    private var source: CaptureSource?
    private var failures = 0
    private var stitcher = DirectionalStitcher()
    private var timer: Timer?
    private var scrolling: Task<Void, Never>?
    /// When scrolling stopped because the mouse moved.
    private var stoppedByMouse = Date.distantPast
    private var busy = false
    private var active = true
    private var border: ScrollBorder?
    private var dim: ScrollDim?
    private var controls: CaptureChromePanel?
    private var previewPanel: CaptureChromePanel?
    private var previewBusy = false
    private var previewDirty = false
    private var previewBoxPixels = CGSize(width: 440, height: 840)
    private let model = Model()
    private var scale: CGFloat = 2

    init(screen: NSScreen, rect: CGRect, sRGB: Bool, deliver: @escaping (CGImage, CGFloat) -> Void) {
        self.screen = screen
        self.rect = rect
        self.sRGB = sRGB
        self.deliver = deliver
    }

    func start() {
        Self.current?.cancel()
        Self.current = self
        let cocoa = screen.cocoaRect(fromTopLeft: rect)
        // Dims and locks the rest of the screen: only the selected area scrolls.
        let dim = ScrollDim(screen: screen, hole: cocoa) { [weak self] in self?.cancel() }
        dim.show()
        // The underlying app keeps keyboard focus (allowing keyboard scrolling); Esc is intercepted as a shortcut
        // meanwhile.
        WorkspaceHotKeys.shared.captureEscape { [weak self] in self?.cancel() }

        self.dim = dim
        border = ScrollBorder(cocoaRect: cocoa)
        border?.orderFrontRegardless()
        controls = makeControls(near: cocoa)
        previewPanel = makePreview(near: cocoa)
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard !busy, !model.autoScrolling else { return }
        Task { await captureOnce() }
    }

    /// Captures the area and attempts to append it to the existing image.
    @discardableResult
    private func captureOnce() async -> ScrollStitcher.AddResult? {
        guard !busy, active else { return nil }
        busy = true
        defer { busy = false }
        let image: CGImage
        do {
            // Built after the panels are onscreen so they are excluded from the snapshot.
            if source == nil { source = try await CaptureSource.current(sRGB: sRGB) }
            guard active, let source else { return nil }
            image = try await source.screen(screen, rect, false)
            failures = 0
        } catch {
            source = nil
            failures += 1
            if active, failures >= 5 {
                CaptureNotice.error(error.localizedDescription)
                // The screen may have disappeared: the stitched image is preserved.
                finish()
            }
            return nil
        }
        scale = CGFloat(image.width) / rect.width
        let (next, result) = await Task.detached(priority: .userInitiated) { [stitcher] in
            var copy = stitcher
            let result = copy.add(image)
            return (copy, result)
        }.value
        guard active else { return nil }
        stitcher = next
        switch result {
        case .lost: model.status = String(localized: "Lost alignment: scroll more slowly.")
        case .full: model.status = String(localized: "Maximum size: click Done.")
        case .appended, .first: model.status = model.autoScrolling ? String(localized: "Scrolling by itself…") : Self.idleStatus
        case .unchanged, .blank: break
        }
        model.length = Int(CGFloat(stitcher.totalLength) / scale)
        model.horizontal = stitcher.direction == .horizontal
        switch result {
        case .first, .appended: refreshPreview()
        default: break
        }
        return result
    }

    // MARK: Preview

    /// To the right of the area, or to the left if it does not fit.
    private func makePreview(near cocoa: CGRect) -> CaptureChromePanel {
        let visible = screen.visibleFrame
        let box = CGSize(width: Self.previewBox.width, height: min(max(cocoa.height, 200), max(200, visible.height - 160)))
        let hosting = NSHostingView(rootView: PreviewView(model: model, box: box).padding(10))
        let size = hosting.fittingSize
        var x = cocoa.maxX + 18
        if x + size.width > visible.maxX - 8 {
            x = cocoa.minX - 18 - size.width
            if x < visible.minX + 8 { x = visible.maxX - size.width - 8 }
        }
        let y = min(max(cocoa.maxY - size.height, visible.minY + 8), visible.maxY - size.height - 8)
        let panel = Self.panel(CGRect(origin: CGPoint(x: x, y: y), size: size))
        panel.ignoresMouseEvents = true
        panel.contentView = hosting
        panel.orderFrontRegardless()
        previewBoxPixels = CGSize(width: box.width * 2, height: box.height * 2)
        return panel
    }

    private func makeControls(near cocoa: CGRect) -> CaptureChromePanel {
        let view = ControlsView(model: model, auto: { [weak self] in self?.toggleAutoScroll() },
                                done: { [weak self] in self?.finish() }, cancel: { [weak self] in self?.cancel() })
        let hosting = FirstMouseHostingView(rootView: view.padding(10))
        let size = hosting.fittingSize
        let visible = screen.visibleFrame
        var origin = CGPoint(x: cocoa.midX - size.width / 2, y: cocoa.minY - size.height - 14)
        if origin.y < visible.minY + 8 { origin.y = cocoa.maxY + 14 }
        if origin.y + size.height > visible.maxY - 8 { origin.y = visible.minY + 24 }
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        let panel = Self.panel(CGRect(origin: origin, size: size))
        panel.isMovableByWindowBackground = true
        panel.contentView = hosting
        panel.orderFrontRegardless()
        return panel
    }

    private static func panel(_ frame: CGRect) -> CaptureChromePanel {
        let panel = CaptureChromePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }

    /// Off the main thread; repeats if another frame arrives in the meantime.
    private func refreshPreview() {
        guard active else { return }
        if previewBusy { previewDirty = true; return }
        previewBusy = true
        previewDirty = false
        let snapshot = stitcher, box = previewBoxPixels
        Task {
            let image = await Task.detached(priority: .utility) { snapshot.preview(fitting: box) }.value
            previewBusy = false
            guard active else { return }
            if let image { model.preview = image }
            if previewDirty { refreshPreview() }
        }
    }

    // MARK: Automatic scrolling

    /// When automatic scrolling gives up: three identical frames mean the page ended; three unaligned frames mean
    /// content cannot be stitched; blank regions get more time.
    struct AutoScrollGate: Equatable {
        enum Step: Equatable { case go, sideways, finish, stopLost }
        private var still = 0, blank = 0, lost = 0
        private(set) var sideways = false

        mutating func next(_ result: ScrollStitcher.AddResult, undecided: Bool) -> Step {
            still = result == .unchanged ? still + 1 : 0
            lost = result == .lost ? lost + 1 : 0
            blank = result == .blank ? blank + 1 : 0
            if lost >= 3 { return .stopLost }
            if result == .full || blank >= 10 { return .finish }
            guard still >= 3 else { return .go }
            // No downward movement since the start: the area may only scroll horizontally.
            guard undecided, !sideways else { return .finish }
            sideways = true
            still = 0
            return .sideways
        }
    }

    private func toggleAutoScroll() {
        if model.autoScrolling {
            stopAutoScroll(Self.idleStatus)
            return
        }
        // Moving the mouse toward "Stop" stops scrolling first; the click must not turn it back on.
        guard Date().timeIntervalSince(stoppedByMouse) > 1 else { return }
        // On the fake screen, the drawing itself "scrolls": nothing is sent to the system.
        guard CaptureSource.isFake || AXIsProcessTrusted() else {
            model.status = String(localized: "To scroll by itself, turn on Beiral in Accessibility.")
            NSWorkspace.shared.open(AppPermission.accessibility.settingsURL)
            return
        }
        model.autoScrolling = true
        model.status = String(localized: "Scrolling by itself…")
        scrolling = Task { await autoScrollLoop() }
    }

    private func stopAutoScroll(_ status: String) {
        scrolling?.cancel()
        scrolling = nil
        model.autoScrolling = false
        model.status = status
    }

    private func autoScrollLoop() async {
        let center = CGPoint(x: screen.cgFrame.minX + rect.midX, y: screen.cgFrame.minY + rect.midY)
        if !CaptureSource.isFake { CGWarpMouseCursorPosition(center) }
        var gate = AutoScrollGate()
        while active, !Task.isCancelled {
            // Mouse moved: the user has taken control again, so scrolling stops.
            if !CaptureSource.isFake, let now = CGEvent(source: nil)?.location, hypot(now.x - center.x, now.y - center.y) > 30 {
                stoppedByMouse = Date()
                stopAutoScroll(String(localized: "Stopped: you moved the mouse."))
                return
            }
            let result = await captureOnce()
            guard active, !Task.isCancelled else { return }
            guard let result else {
                try? await Task.sleep(for: .milliseconds(200))
                continue
            }
            switch gate.next(result, undecided: stitcher.direction == .undecided) {
            case .finish: return finish()
            case .stopLost: return stopAutoScroll(String(localized: "Stopped: lost alignment. Finish or scroll yourself."))
            case .go, .sideways: break
            }
            if !CaptureSource.isFake {
                let horizontal = gate.sideways || stitcher.direction == .horizontal
                let step = Int32(max(40, (horizontal ? rect.width : rect.height) * 0.45))
                if let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                       wheel1: horizontal ? 0 : -step, wheel2: horizontal ? -step : 0, wheel3: 0) {
                    event.location = center
                    event.post(tap: .cghidEventTap)
                }
            }
            try? await Task.sleep(for: .milliseconds(380))
        }
    }

    // MARK: Finish

    func finish() {
        guard active else { return }
        stop()
        // Assembling a large image takes time: runs off the main thread.
        let stitcher = stitcher, scale = scale, deliver = deliver
        Task {
            guard let image = await Task.detached(priority: .userInitiated, operation: { stitcher.render() }).value else {
                return CaptureNotice.error(String(localized: "Nothing was captured."))
            }
            deliver(image, scale)
        }
    }

    func cancel() { stop() }

    private func stop() {
        active = false
        scrolling?.cancel()
        scrolling = nil
        WorkspaceHotKeys.shared.captureEscape(nil)
        model.autoScrolling = false
        timer?.invalidate()
        timer = nil
        border?.orderOut(nil)
        controls?.orderOut(nil)
        previewPanel?.orderOut(nil)
        dim?.orderOut()
        border = nil
        controls = nil
        previewPanel = nil
        dim = nil
        if Self.current === self { Self.current = nil }
    }

    private struct PreviewView: View {
        @ObservedObject var model: Model
        let box: CGSize

        var body: some View {
            VStack(spacing: 8) {
                Text("Preview").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                ZStack {
                    if let image = model.preview {
                        Image(decorative: image, scale: 2)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(width: box.width, height: box.height, alignment: model.horizontal ? .center : .top)
            }
            .padding(12)
            .glassEffect(.regular, in: .rect(cornerRadius: 16))
        }
    }

    private struct ControlsView: View {
        @ObservedObject var model: Model
        let auto: () -> Void
        let done: () -> Void
        let cancel: () -> Void

        var body: some View {
            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.status).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                        Text(model.horizontal ? "\(model.length) pt wide" : "\(model.length) pt tall")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .frame(width: 260, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)

                    // Drawn by hand: the system glass style looks faded in a panel that is not the active window.
                    button(model.autoScrolling ? String(localized: "Stop") : String(localized: "Auto Scroll"), auto)
                        .help("Scrolls to the end of the page (requires Accessibility)")
                    button(String(localized: "Cancel"), cancel)
                    button(String(localized: "Done"), tint: .blue, done)
                }
            }
        }

        private func button(_ title: String, tint: Color? = nil, _ action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Text(title).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint == nil ? Color.primary : .white)
                    .padding(.horizontal, 14).frame(height: 32)
                    .background(tint ?? .clear, in: Capsule())
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}

/// Dashed outline of the area; does not receive clicks.
private final class ScrollBorder: CaptureChromePanel {
    init(cocoaRect: CGRect) {
        let frame = cocoaRect.insetBy(dx: -4, dy: -4)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .statusBar
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = Dashes(frame: CGRect(origin: .zero, size: frame.size))
    }

    private final class Dashes: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(rect: bounds.insetBy(dx: 2, dy: 2))
            path.lineWidth = 2
            NSColor.white.withAlphaComponent(0.9).setStroke()
            path.stroke()
            path.setLineDash([6, 4], count: 2, phase: 0)
            NSColor.systemBlue.setStroke()
            path.stroke()
        }
    }
}

/// Four dark strips around the area, which remains free to receive scrolling. Esc cancels.
@MainActor
private final class ScrollDim {
    private var strips: [Strip] = []

    init(screen: NSScreen, hole: CGRect, onEscape: @escaping () -> Void) {
        let f = screen.frame
        let h = hole.insetBy(dx: -3, dy: -3).intersection(f)
        for r in [
            CGRect(x: f.minX, y: h.maxY, width: f.width, height: f.maxY - h.maxY),
            CGRect(x: f.minX, y: f.minY, width: f.width, height: h.minY - f.minY),
            CGRect(x: f.minX, y: h.minY, width: h.minX - f.minX, height: h.height),
            CGRect(x: h.maxX, y: h.minY, width: f.maxX - h.maxX, height: h.height),
        ] where r.width > 0 && r.height > 0 {
            let strip = Strip(contentRect: r, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            strip.setFrame(r, display: false)
            strip.isOpaque = false
            strip.backgroundColor = NSColor.black.withAlphaComponent(0.45)
            strip.hasShadow = false
            strip.level = NSWindow.Level(rawValue: 20) // above apps, below the menu bar and controls
            strip.isReleasedWhenClosed = false
            strip.hidesOnDeactivate = false
            strip.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            strip.onEscape = onEscape
            strip.contentView = Swallow()
            strips.append(strip)
        }
    }

    /// Does not take keyboard focus: it stays with the app being scrolled.
    func show() { strips.forEach { $0.orderFrontRegardless() } }

    func orderOut() { strips.forEach { $0.orderOut(nil) } }

    private final class Strip: CaptureChromePanel {
        var onEscape: (() -> Void)?
        override func cancelOperation(_ sender: Any?) { onEscape?() }
    }

    /// Swallows clicks and scrolling outside the area.
    private final class Swallow: NSView {
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { NSSound.beep() }
        override func rightMouseDown(with event: NSEvent) {}
        override func scrollWheel(with event: NSEvent) {}
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { window?.cancelOperation(nil) } else { super.keyDown(with: event) }
        }
    }
}
