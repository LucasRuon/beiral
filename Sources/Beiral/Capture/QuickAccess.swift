import AppKit
import Quartz
import SwiftUI
import UniformTypeIdentifiers

/// Thumbnails in the corner after each capture.
@MainActor
final class QuickAccess {
    static let shared = QuickAccess()

    private(set) var cards: [Card] = []
    private let margin: CGFloat = 20
    private let spacing: CGFloat = 12
    private var d: UserDefaults { .standard }
    private var side: QuickAccessSide { QuickAccessSide(rawValue: d.string(forKey: Pref.captureQASide) ?? "") ?? .left }

    func show(_ item: CaptureItem) {
        if let existing = cards.first(where: { $0.item.fileURL == item.fileURL }) {
            existing.panel.orderFrontRegardless()
            return
        }
        let card = Card(item: item, owner: self)
        cards.insert(card, at: 0)
        layout(newCard: card)
    }

    func close(_ card: Card) {
        card.timer?.invalidate()
        cards.removeAll { $0 === card }
        let panel = card.panel
        let dx: CGFloat = side == .left ? -40 : 40
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 0
            panel.animator().setFrame(panel.frame.offsetBy(dx: dx, dy: 0), display: true)
        }, completionHandler: {
            panel.orderOut(nil)
            // Without this, the card is never released (panel → content → card), retaining the full image too.
            panel.contentView = nil
        })
        layout(newCard: nil)
    }

    /// Stacks from bottom to top; items that do not fit on screen are removed.
    nonisolated static func frames(sizes: [CGSize], in screen: CGRect, left: Bool, margin: CGFloat = 20, spacing: CGFloat = 12) -> [CGRect?] {
        var y = screen.minY + margin
        return sizes.map { size in
            let rect = CGRect(x: left ? screen.minX + margin : screen.maxX - margin - size.width, y: y, width: size.width, height: size.height)
            y += size.height + spacing
            return rect.maxY > screen.maxY ? nil : rect
        }
    }

    private func layout(newCard: Card?) {
        guard let screen = NSScreen.underMouse()?.visibleFrame else { return }
        let left = side == .left
        var overflow: [Card] = []
        for (card, target) in zip(cards, Self.frames(sizes: cards.map(\.size), in: screen, left: left, margin: margin, spacing: spacing)) {
            guard let target else { overflow.append(card); continue }
            if card === newCard {
                card.panel.setFrame(target.offsetBy(dx: left ? -target.width - margin : target.width + margin, dy: 0), display: false)
                card.panel.orderFrontRegardless()
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                card.panel.animator().setFrame(target, display: true)
            }
        }
        overflow.forEach(close)
    }

    // MARK: Card

    @MainActor
    final class Card {
        let item: CaptureItem
        let panel: CaptureChromePanel
        let size: CGSize
        var timer: Timer?
        private var hovering = false
        private weak var owner: QuickAccess?
        private var d: UserDefaults { .standard }

        init(item: CaptureItem, owner: QuickAccess) {
            self.item = item
            self.owner = owner
            let aspect = CGFloat(item.image.width) / CGFloat(max(1, item.image.height))
            let factor = CGFloat(min(1.6, max(0.6, UserDefaults.standard.double(forKey: Pref.captureQASize))))
            let maxW: CGFloat = 240 * factor, maxH: CGFloat = 170 * factor
            let image: CGSize = aspect > maxW / maxH
                ? CGSize(width: maxW, height: max(70, maxW / aspect))
                : CGSize(width: max(130, maxH * aspect), height: maxH)
            size = CGSize(width: image.width + 12, height: image.height + 12) // glass frame
            panel = CaptureChromePanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false // the glass already has a shadow
            panel.level = .floating
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = FirstMouseHostingView(rootView: CardView(item: item, size: size, card: self))
            restartTimer()
        }

        func setHovering(_ h: Bool) {
            hovering = h
            restartTimer()
        }

        private func restartTimer() {
            timer?.invalidate()
            let timeout = QuickAccessTimeout(rawValue: d.string(forKey: Pref.captureQATimeout) ?? "") ?? .never
            guard timeout != .never, !hovering else { return }
            timer = Timer.scheduledTimer(withTimeInterval: max(2, d.double(forKey: Pref.captureQASeconds)), repeats: false) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    if timeout == .save, !self.item.isSaved, !self.saveToFolder() { return }
                    self.close()
                }
            }
        }

        // MARK: Actions

        func close() { owner?.close(self) }

        func copy() {
            if item.kind != .image {
                CaptureOutput.copyFile(item.fileURL, to: ClipboardHistory.defaultPasteboard)
                CaptureNotice.info(String(localized: "copied.feminine", defaultValue: "Copied"))
                return close()
            }
            let file = item.isSaved && d.bool(forKey: Pref.captureCopyFile) ? item.fileURL : nil
            CaptureOutput.copy(item.image, scale: item.scale, fileURL: file, to: ClipboardHistory.defaultPasteboard)
            CaptureNotice.info(String(localized: "copied.feminine", defaultValue: "Copied"))
            close()
        }

        func save() {
            if item.isSaved { reveal() } else if saveToFolder() {
                CaptureNotice.info(String(localized: "Saved in \(item.fileURL.deletingLastPathComponent().lastPathComponent)"))
            }
        }

        /// Moves the temporary file to the captures folder. `false` on failure (the file stays where it was).
        @discardableResult
        func saveToFolder() -> Bool { item.saveToFolder() }

        func saveAs() {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = item.fileURL.lastPathComponent
            panel.directoryURL = CaptureFolders.save()
            NSApp.activate(ignoringOtherApps: true)
            guard panel.runModal() == .OK, let destination = panel.url, destination != item.fileURL else { return }
            // A user file opened by Beiral is copied; a capture is moved.
            if item.isExternal {
                do {
                    let data = try Data(contentsOf: item.fileURL)
                    try data.write(to: destination, options: .atomic)
                } catch { CaptureNotice.error(String(localized: "Couldn’t save: \(error.localizedDescription)")) }
            } else {
                item.move(to: destination)
            }
        }

        func addToTray() {
            TrayStore.shared.add([item.fileURL]) { copied in
                if copied > 0 { CaptureNotice.info(String(localized: "In the Shelf")) } else { CaptureNotice.error(String(localized: "Couldn’t put it in the Shelf.")) }
            }
        }

        func open(with app: URL? = nil) {
            if let app {
                NSWorkspace.shared.open([item.fileURL], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            } else {
                NSWorkspace.shared.open(item.fileURL)
            }
        }

        /// Opens in the image or video editor. GIF has no editor.
        func annotate() {
            switch item.kind {
            case .image: EditorWindowController.open(item)
            case .video:
                // The temporary file could be deleted while the editor is open: move it to the folder first.
                guard item.isExternal || saveToFolder() else { return }
                VideoEditorWindowController.open(item.fileURL, scale: item.scale)
            case .gif: return
            }
            close()
        }

        func reveal() { NSWorkspace.shared.activateFileViewerSelecting([item.fileURL]) }

        /// Becomes an image pinned on screen; removes the thumbnail.
        func pin() {
            guard item.kind == .image else { return }
            PinWindow.show(item)
            close()
        }

        func trash() {
            guard !item.isExternal else { return }
            do {
                try FileManager.default.trashItem(at: item.fileURL, resultingItemURL: nil)
                CaptureRecents.remove(item.fileURL)
                close()
            } catch { CaptureNotice.error(String(localized: "Couldn’t move to the Trash: \(error.localizedDescription)")) }
        }

        /// After dragging out, the thumbnail is removed (⌥ keeps it).
        func dragEnded(copied: Bool) {
            guard copied, d.bool(forKey: Pref.captureQACloseAfterDrag), !NSEvent.modifierFlags.contains(.option) else { return }
            close()
        }
    }

    struct CardView: View {
        @ObservedObject var item: CaptureItem
        let size: CGSize
        let card: Card
        @State private var hovering = false

        private var imageSize: CGSize { CGSize(width: size.width - 12, height: size.height - 12) }

        var body: some View {
            ZStack {
                DragThumbnail(item: item, card: card)
                    .accessibilityLabel("\(item.kind == .image ? String(localized: "Capture") : String(localized: "Recording")) \(item.fileURL.lastPathComponent)")
                if item.kind != .image, !hovering {
                    Image(systemName: item.kind == .gif ? "photo.stack.fill" : "play.circle.fill")
                        .font(.system(size: 30)).foregroundStyle(.white).shadow(radius: 4).allowsHitTesting(false)
                }
                if hovering {
                    Color.black.opacity(0.35).allowsHitTesting(false)
                    VStack(spacing: 8) {
                        Button("Copy") { card.copy() }.buttonStyle(.glass)
                        Button(item.isSaved ? "Show in Finder" : "Save") { card.save() }.buttonStyle(.glass)
                    }
                    VStack {
                        HStack {
                            CircleIcon(symbol: "xmark", help: String(localized: "Close")) { card.close() }
                            Spacer()
                            if AppModule.tray.isOn() { CircleIcon(symbol: "tray.and.arrow.down", help: String(localized: "Add to Shelf")) { card.addToTray() } }
                        }
                        Spacer()
                        HStack {
                            if item.kind != .gif {
                                CircleIcon(symbol: "pencil", help: item.kind == .image ? String(localized: "Annotate") : String(localized: "Edit Video")) { card.annotate() }
                            }
                            Spacer()
                            if item.kind == .image {
                                CircleIcon(symbol: "pin", help: String(localized: "Pin to Screen")) { card.pin() }
                            }
                        }
                    }
                    .padding(8)
                }
            }
            .frame(width: imageSize.width, height: imageSize.height)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
            .padding(6)
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
            .onHover { h in
                withAnimation(.easeOut(duration: 0.15)) { hovering = h }
                card.setHovering(h)
            }
        }
    }

    struct CircleIcon: View {
        let symbol: String
        let help: String
        let action: () -> Void
        var body: some View {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 26, height: 26)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .help(help)
            .accessibilityLabel(help)
        }
    }
}

/// Dragging transfers the file; double-click opens it; Space (after a click) shows it in Quick Look.
private struct DragThumbnail: NSViewRepresentable {
    @ObservedObject var item: CaptureItem
    let card: QuickAccess.Card

    func makeNSView(context: Context) -> DragView { DragView(card: card) }

    func updateNSView(_ view: DragView, context: Context) { view.layer?.contents = card.item.image }

    final class DragView: NSView, NSDraggingSource, QLPreviewPanelDataSource {
        let card: QuickAccess.Card
        private var downEvent: NSEvent?

        init(card: QuickAccess.Card) {
            self.card = card
            super.init(frame: .zero)
            wantsLayer = true
            layer?.contentsGravity = .resizeAspectFill
            layer?.masksToBounds = true
        }

        required init?(coder: NSCoder) { fatalError() }

        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 49: toggleQuickLook()
            case 53: MainActor.assumeIsolated { card.close() }
            default: super.keyDown(with: event)
            }
        }

        private func toggleQuickLook() {
            guard let panel = QLPreviewPanel.shared() else { return }
            if QLPreviewPanel.sharedPreviewPanelExists(), panel.isVisible { panel.orderOut(nil) } else { panel.makeKeyAndOrderFront(nil) }
        }

        override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
        override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = self; panel.reloadData() }
        override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = nil }
        nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { 1 }
        func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
            MainActor.assumeIsolated { card.item.fileURL as NSURL }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            QuickAccessMenu.make(card, quickLook: { [weak self] in self?.toggleQuickLook() })
        }

        override func mouseDown(with event: NSEvent) {
            downEvent = event
            // The thumbnail gains keyboard focus only on click: hovering must not take it from the active app.
            window?.makeKey()
            window?.makeFirstResponder(self)
            if event.clickCount == 2 { MainActor.assumeIsolated { card.open() } }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let down = downEvent else { return }
            guard hypot(event.locationInWindow.x - down.locationInWindow.x, event.locationInWindow.y - down.locationInWindow.y) > 3 else { return }
            downEvent = nil
            MainActor.assumeIsolated {
                let drag = NSDraggingItem(pasteboardWriter: card.item.fileURL as NSURL)
                drag.setDraggingFrame(bounds, contents: NSImage(cgImage: card.item.image, size: bounds.size))
                beginDraggingSession(with: [drag], event: down, source: self)
            }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            // Copy only: moving would take the file away.
            context == .outsideApplication ? [.copy] : []
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            let copied = !operation.isEmpty
            MainActor.assumeIsolated { card.dragEnded(copied: copied) }
        }
    }
}

/// The thumbnail's right-click menu.
@MainActor
enum QuickAccessMenu {
    static func make(_ card: QuickAccess.Card, quickLook: @escaping () -> Void) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, to target: NSMenu? = nil, _ action: @escaping () -> Void) {
            (target ?? menu).addItem(ClosureMenuItem(title, handler: action))
        }
        add(String(localized: "Preview (click and Space)"), quickLook)
        add(String(localized: "Open")) { card.open() }
        let openWith = NSMenu()
        for app in NSWorkspace.shared.urlsForApplications(toOpen: card.item.fileURL).prefix(15) where app != Bundle.main.bundleURL {
            add(FileManager.default.displayName(atPath: app.path), to: openWith) { card.open(with: app) }
        }
        if openWith.numberOfItems > 0 {
            let item = menu.addItem(withTitle: String(localized: "Open With"), action: nil, keyEquivalent: "")
            item.submenu = openWith
        }
        menu.addItem(.separator())
        if card.item.kind != .gif { add(card.item.kind == .image ? String(localized: "Annotate") : String(localized: "Edit Video")) { card.annotate() } }
        add(String(localized: "Copy")) { card.copy() }
        if card.item.kind == .image { add(String(localized: "Pin to Screen")) { card.pin() } }
        if card.item.kind == .image { add(String(localized: "Copy Text (OCR and QR)")) { CaptureCoordinator.shared.readText(card.item.image) } }
        if !card.item.isSaved { add(String(localized: "Save")) { card.save() } }
        add(String(localized: "Save As…")) { card.saveAs() }
        if AppModule.tray.isOn() { add(String(localized: "Add to Shelf")) { card.addToTray() } }
        add(String(localized: "Show in Finder")) { card.reveal() }
        menu.addItem(.separator())
        if !card.item.isExternal { add(String(localized: "Move to Trash")) { card.trash() } }
        add(String(localized: "Close")) { card.close() }
        return menu
    }
}

/// A menu item with its action attached.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
}
