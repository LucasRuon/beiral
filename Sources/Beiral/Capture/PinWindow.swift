import AppKit
import SwiftUI

/// An image pinned above other windows: drag to move, scroll or pinch to resize, double-click or Esc to close, and
/// right-click for more actions.
@MainActor
final class PinWindow: NSPanel {
    /// Lets the Capture area and menu bar menu show what is available.
    @MainActor final class Board: ObservableObject {
        @Published fileprivate(set) var count = 0
        @Published fileprivate(set) var locked = false
        @Published fileprivate(set) var hidden = false
    }

    static let board = Board()
    private static var open: [PinWindow] = []

    let item: CaptureItem
    private let baseSize: CGSize
    private(set) var zoom: CGFloat = 1
    /// Locked: clicks pass through to the content below, and the image hides when the pointer hovers over it.
    private(set) var locked = false
    private var monitors: [Any] = []
    private var opacity: CGFloat = 1

    static func show(_ item: CaptureItem) {
        // A new image also reveals hidden images so they are not forgotten.
        setHidden(false)
        let pin = PinWindow(item: item)
        open.append(pin)
        refresh()
        // No `makeKey`: keyboard focus comes only with a click, so pinning does not take it from the active app.
        pin.orderFrontRegardless()
    }

    static func toggleAll() {
        guard !open.isEmpty else { return CaptureNotice.info(String(localized: "There’s no pinned image.")) }
        setHidden(!board.hidden)
    }

    private static func setHidden(_ hidden: Bool) {
        board.hidden = hidden
        for pin in open { if hidden { pin.orderOut(nil) } else { pin.orderFrontRegardless() } }
    }

    static func closeAll() { open.forEach { $0.closePin() } }
    static func unlockAll() { open.forEach { $0.setLocked(false) } }

    private static func refresh() {
        board.count = open.count
        board.locked = open.contains { $0.locked }
        if open.isEmpty { board.hidden = false }
    }

    /// Fits within 60% of the screen without upscaling; tiny images remain easy to grab.
    nonisolated static func fittedSize(pixels: CGSize, scale: CGFloat, in visible: CGSize) -> CGSize {
        let size = CGSize(width: pixels.width / scale, height: pixels.height / scale)
        let fit = min(1, visible.width * 0.6 / size.width, visible.height * 0.6 / size.height)
        return CGSize(width: max(24, size.width * fit), height: max(24, size.height * fit))
    }

    private init(item: CaptureItem) {
        self.item = item
        let visible = NSScreen.underMouse()?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = Self.fittedSize(pixels: CGSize(width: item.image.width, height: item.image.height), scale: item.scale, in: visible.size)
        baseSize = size
        // Cascaded so the second image does not hide the first.
        let step = CGFloat(Self.open.count % 8) * 24
        let origin = CGPoint(x: visible.midX - size.width / 2 + step, y: visible.midY - size.height / 2 - step)
        super.init(contentRect: CGRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        title = String(localized: "Pinned image")
        contentView = PinView(pin: self)
    }

    override var canBecomeKey: Bool { true }

    func closePin() {
        if locked { setLocked(false) }
        orderOut(nil)
        contentView = nil // releases the image
        Self.open.removeAll { $0 === self }
        Self.refresh()
    }

    func setLocked(_ on: Bool) {
        guard on != locked else { return }
        locked = on
        ignoresMouseEvents = on
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if on {
            let fade: @MainActor () -> Void = { [weak self] in
                guard let self else { return }
                let target: CGFloat = frame.contains(NSEvent.mouseLocation) ? 0.08 : opacity
                guard abs(alphaValue - target) > 0.01 else { return }
                NSAnimationContext.runAnimationGroup { $0.duration = 0.15; self.animator().alphaValue = target }
            }
            // The global monitor does not see Beiral's own events: the local monitor covers when it is in front.
            if let m = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { _ in
                MainActor.assumeIsolated { fade() }
            }) { monitors.append(m) }
            if let m = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { event in
                MainActor.assumeIsolated { fade() }
                return event
            }) { monitors.append(m) }
            CaptureNotice.info(String(localized: "Image locked. To unlock it, use the Capture area."))
        } else {
            alphaValue = opacity
        }
        Self.refresh()
    }

    func setOpacity(_ value: CGFloat) {
        opacity = min(1, max(0.1, value))
        alphaValue = opacity
    }

    func zoom(by delta: CGFloat) { setZoom(zoom * (1 + delta)) }

    /// Grows and shrinks around the center.
    func setZoom(_ value: CGFloat) {
        zoom = min(4, max(0.15, value))
        let size = CGSize(width: baseSize.width * zoom, height: baseSize.height * zoom)
        setFrame(CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height),
                 display: true)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { closePin() } else { super.keyDown(with: event) }
    }

    func copyImage() {
        CaptureOutput.copy(item.image, scale: item.scale, fileURL: item.isSaved ? item.fileURL : nil, to: ClipboardHistory.defaultPasteboard)
        CaptureNotice.info(String(localized: "copied.feminine", defaultValue: "Copied"))
    }

    func save() {
        if item.isSaved { return NSWorkspace.shared.activateFileViewerSelecting([item.fileURL]) }
        if item.saveToFolder() { CaptureNotice.info(String(localized: "Saved in \(item.fileURL.deletingLastPathComponent().lastPathComponent)")) }
    }

    func annotate() {
        EditorWindowController.open(item)
        closePin()
    }

    private final class PinView: NSView {
        private unowned let pin: PinWindow

        init(pin: PinWindow) {
            self.pin = pin
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 8
            layer?.masksToBounds = true
            layer?.contents = pin.item.image
            layer?.contentsGravity = .resizeAspect
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityLabel(String(localized: "Pinned image: \(pin.item.fileURL.lastPathComponent)"))
        }

        required init?(coder: NSCoder) { fatalError() }

        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { return pin.closePin() }
            pin.makeKey()
            pin.makeFirstResponder(self)
            pin.performDrag(with: event)
        }

        override func scrollWheel(with event: NSEvent) {
            pin.zoom(by: event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? 200 : 20))
        }

        override func magnify(with event: NSEvent) { pin.zoom(by: event.magnification) }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = NSMenu()
            menu.addItem(ClosureMenuItem(String(localized: "Copy")) { [weak pin] in pin?.copyImage() })
            menu.addItem(ClosureMenuItem(pin.item.isSaved ? String(localized: "Show in Finder") : String(localized: "Save")) { [weak pin] in pin?.save() })
            menu.addItem(ClosureMenuItem(String(localized: "Annotate")) { [weak pin] in pin?.annotate() })
            menu.addItem(.separator())
            let sub = NSMenu()
            for v in [100, 75, 50, 25] {
                let item = ClosureMenuItem("\(v)%") { [weak pin] in pin?.setOpacity(CGFloat(v) / 100) }
                item.state = Int((pin.opacity * 100).rounded()) == v ? .on : .off
                sub.addItem(item)
            }
            menu.addItem(withTitle: String(localized: "Opacity"), action: nil, keyEquivalent: "").submenu = sub
            menu.addItem(ClosureMenuItem(String(localized: "Original Size")) { [weak pin] in pin?.setZoom(1) })
            menu.addItem(ClosureMenuItem(String(localized: "Lock (clicks pass through)")) { [weak pin] in pin?.setLocked(true) })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(String(localized: "Close")) { [weak pin] in pin?.closePin() })
            return menu
        }
    }
}
