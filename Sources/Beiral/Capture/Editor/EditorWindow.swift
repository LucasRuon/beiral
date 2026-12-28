import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The editing window for a capture or project.
@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    private static var open: [EditorWindowController] = []

    let doc: EditorDocument
    let item: CaptureItem
    private let canvas: CanvasView
    /// Set when editing a project: "Save" rewrites the project.
    private(set) var projectURL: URL?

    static var openCount: Int { open.count }
    /// The contents of each document with unsaved changes.
    static var unsaved: [ObjectIdentifier: EditorDocument.Contents] {
        open.forEach { $0.canvas.commitPending() }
        return Dictionary(uniqueKeysWithValues: open.filter(\.doc.isDirty).map { (ObjectIdentifier($0.doc), $0.doc.contents) })
    }

    static func open(_ item: CaptureItem) {
        let path = item.fileURL.standardizedFileURL
        if let existing = open.first(where: { $0.projectURL == nil && $0.item.fileURL.standardizedFileURL == path }) {
            return existing.present()
        }
        show(EditorWindowController(doc: EditorDocument(image: item.image, pixelScale: item.scale), item: item, projectURL: nil))
    }

    static func openProject(_ url: URL) {
        let path = url.standardizedFileURL
        if let existing = open.first(where: { $0.projectURL?.standardizedFileURL == path }) { return existing.present() }
        do {
            let doc = try EditorProject.read(from: url).makeDocument()
            let item = CaptureItem(image: doc.base, fileURL: url, scale: doc.pixelScale, isSaved: true, isExternal: true)
            show(EditorWindowController(doc: doc, item: item, projectURL: url))
        } catch {
            CaptureNotice.error(String(localized: "Couldn’t open the project: \(error.localizedDescription)"))
        }
    }

    private static func show(_ controller: EditorWindowController) {
        open.append(controller)
        controller.present()
    }

    private func present() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private init(doc: EditorDocument, item: CaptureItem, projectURL: URL?) {
        self.doc = doc
        self.item = item
        self.projectURL = projectURL
        canvas = CanvasView(doc: doc)

        let visible = (NSScreen.underMouse() ?? NSScreen.screens[0]).visibleFrame
        let points = CGSize(width: CGFloat(doc.base.width) / doc.pixelScale, height: CGFloat(doc.base.height) / doc.pixelScale)
        let size = CGSize(width: min(max(points.width, 1020), visible.width * 0.92),
                          height: min(max(points.height + 108, 520), visible.height * 0.92))
        let window = EditorWindow(contentRect: CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                                                      width: size.width, height: size.height),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
        window.title = item.fileURL.lastPathComponent
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = CGSize(width: 1020, height: 480)
        window.backgroundColor = NSColor(calibratedWhite: 0.1, alpha: 1)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        window.shortcut = { [weak self] key, shift in self?.handle(key, shift: shift) ?? false }

        let actions = EditorActions(
            copy: { [weak self] in self?.copyImage() },
            save: { [weak self] in self?.saveDocument() },
            saveAs: { [weak self] in self?.saveDocumentAs() },
            done: { [weak self] in self?.done() },
            exportFile: { [weak self] in self?.exportTempFile() },
            fit: { [weak self] in self?.doc.zoom = nil; self?.canvas.resetPan() },
            addFile: { [weak self] in self?.addImageFromFile() },
            addCapture: { [weak self] in self?.addNewCapture() },
            paste: { [weak self] in self?.canvas.paste(nil) }
        )
        let topBar = NSHostingView(rootView: EditorTopBar(doc: doc, actions: actions))
        let bottomBar = NSHostingView(rootView: EditorBottomBar(doc: doc, actions: actions))
        for bar in [topBar as NSView, bottomBar] { bar.translatesAutoresizingMaskIntoConstraints = false }
        topBar.sizingOptions = [.intrinsicContentSize]
        bottomBar.sizingOptions = [.intrinsicContentSize]
        topBar.safeAreaRegions = [] // aligns with the window buttons
        bottomBar.safeAreaRegions = []
        canvas.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        for v in [canvas, topBar, bottomBar] as [NSView] { container.addSubview(v) }
        NSLayoutConstraint.activate([
            canvas.topAnchor.constraint(equalTo: container.topAnchor),
            canvas.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            topBar.topAnchor.constraint(equalTo: container.topAnchor, constant: 2),
            topBar.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 76),
            topBar.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -6),
            bottomBar.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -2),
            bottomBar.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
            bottomBar.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -6),
        ])
        window.contentView = container
        canvas.onCopy = { [weak self] in self?.copyImage() }
        window.makeFirstResponder(canvas)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Actions

    private func handle(_ key: String, shift: Bool) -> Bool {
        // While typing text, ⌘Z, ⌘C, and ⌘V belong to the text field.
        if window?.firstResponder === canvas {
            switch (key, shift) {
            case ("z", false): doc.undo(); return true
            case ("z", true): doc.redo(); return true
            case ("c", false): copyImage(); return true
            case ("v", false): canvas.paste(nil); return true
            default: break
            }
        }
        switch (key, shift) {
        case ("s", false): saveDocument()
        case ("s", true): saveDocumentAs()
        case ("i", false): addImageFromFile()
        case ("i", true): addNewCapture()
        case ("d", false): canvas.commitText(); doc.duplicateSelected()
        case ("p", false): printImage()
        case ("w", false): window?.performClose(nil)
        case ("\r", false): done()
        default: return false
        }
        return true
    }

    private func rendered() -> CGImage? {
        canvas.commitText()
        guard let image = doc.render() else {
            CaptureNotice.error(String(localized: "Couldn’t build the image."))
            return nil
        }
        return image
    }

    func copyImage() {
        guard let image = rendered() else { return }
        CaptureOutput.copy(image, scale: doc.pixelScale, fileURL: nil, to: ClipboardHistory.defaultPasteboard)
        CaptureNotice.info(String(localized: "copied.feminine", defaultValue: "Copied"))
    }

    /// Writes the project, or the image to the `EditorSave` destination. `false` on failure.
    @discardableResult
    func saveDocument() -> Bool {
        canvas.commitText()
        if let projectURL { return writeProject(to: projectURL) }
        // With no changes to an image already on disk, there is nothing to rewrite (or recompress).
        if !doc.isDirty, item.isSaved { return true }
        guard let image = rendered() else { return false }
        let preferred = CaptureFormat(rawValue: UserDefaults.standard.string(forKey: Pref.captureFormat) ?? "") ?? .png
        let target = EditorSave.destination(for: item.fileURL, isSaved: item.isSaved, isExternal: item.isExternal,
                                            folder: CaptureFolders.save(), preferred: preferred)
        return write(image, to: target.url, format: target.format)
    }

    private func write(_ image: CGImage, to url: URL, format: CaptureFormat) -> Bool {
        do {
            guard let data = CaptureOutput.encode(image, format: format, scale: doc.pixelScale) else { throw CaptureError.encodingFailed }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            CaptureNotice.error(String(localized: "Couldn’t save: \(error.localizedDescription)"))
            return false
        }
        let old = item.fileURL
        // The temporary file has already moved to the folder: it is no longer needed.
        if !item.isSaved, !item.isExternal, old != url {
            try? FileManager.default.removeItem(at: old)
            CaptureRecents.remove(old)
        }
        item.image = image
        item.fileURL = url
        item.isSaved = true
        item.isExternal = false
        projectURL = nil
        CaptureRecents.add(url)
        CaptureCoordinator.shared.recentsChanged()
        doc.markSaved()
        window?.title = url.lastPathComponent
        CaptureNotice.info(String(localized: "Saved in \(url.deletingLastPathComponent().lastPathComponent)"))
        return true
    }

    private func writeProject(to url: URL) -> Bool {
        do {
            guard let project = EditorProject(doc: doc) else { throw CaptureError.encodingFailed }
            try project.write(to: url)
        } catch {
            CaptureNotice.error(String(localized: "Couldn’t save the project: \(error.localizedDescription)"))
            return false
        }
        projectURL = url
        doc.markSaved()
        window?.title = url.lastPathComponent
        CaptureNotice.info(String(localized: "Project saved: you can edit it later"))
        return true
    }

    func saveDocumentAs() {
        canvas.commitText()
        guard let window, window.attachedSheet == nil else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .beiralProject]
        panel.allowsOtherFileTypes = false
        panel.nameFieldStringValue = item.fileURL.deletingPathExtension().lastPathComponent
        panel.directoryURL = CaptureFolders.save()
        panel.message = String(localized: "The project format keeps annotations editable and stores the whole original image, including what was cropped, blurred or pixelated.")
        panel.showsContentTypes = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            if EditorProject.isProject(url) {
                _ = self.writeProject(to: url)
            } else if let image = self.rendered() {
                _ = self.write(image, to: url, format: EditorSave.format(for: url) ?? .png)
            }
        }
    }

    /// A temporary file of the edited image for dragging and sharing.
    func exportTempFile() -> URL? {
        guard let image = rendered() else { return nil }
        do {
            let name = item.fileURL.deletingPathExtension().lastPathComponent
            return try CaptureOutput.write(image, scale: doc.pixelScale, format: .png, name: name, retinaSuffix: false,
                                           in: CaptureFolders.temporary)
        } catch {
            CaptureNotice.error(error.localizedDescription)
            return nil
        }
    }

    private func printImage() {
        guard let image = rendered(), let window else { return }
        let size = CGSize(width: CGFloat(image.width) / doc.pixelScale, height: CGFloat(image.height) / doc.pixelScale)
        let view = NSImageView(image: NSImage(cgImage: image, size: size))
        view.frame = CGRect(origin: .zero, size: size)
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.horizontalPagination = .fit
        info.verticalPagination = .fit
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        NSPrintOperation(view: view, printInfo: info).runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// ⌘I: image files beside the existing image.
    private func addImageFromFile() {
        guard let window, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            for url in panel.urls {
                guard let (image, scale) = CaptureOutput.read(CGImageSourceCreateWithURL(url as CFURL, nil)) else {
                    CaptureNotice.error(String(localized: "Couldn’t open \(url.lastPathComponent)."))
                    continue
                }
                self?.insert(image, scale: scale)
            }
        }
    }

    /// ⇧⌘I: a new capture is added to this canvas.
    private func addNewCapture() {
        canvas.commitText()
        window?.orderOut(nil)
        CaptureCoordinator.shared.captureForEditor { [weak self] shot in
            guard let self else { return }
            present()
            if let (image, scale) = shot { insert(image, scale: scale) }
        }
    }

    private func insert(_ image: CGImage, scale: CGFloat) {
        if !doc.insertImage(image, scale: scale) { CaptureNotice.error(String(localized: "Image too large to add to this one.")) }
    }

    /// Saves, copies, and closes.
    func done() {
        guard saveDocument(), let image = rendered() else { return }
        CaptureOutput.copy(image, scale: doc.pixelScale, fileURL: nil, to: ClipboardHistory.defaultPasteboard)
        CaptureNotice.info(String(localized: "Saved and copied"))
        let showCard = projectURL == nil && UserDefaults.standard.bool(forKey: Pref.captureQuickAccess)
        window?.close()
        if showCard { QuickAccess.shared.show(item) }
    }

    // MARK: Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        canvas.commitText()
        guard doc.isDirty else { return true }
        guard sender.attachedSheet == nil else { return false }
        let alert = NSAlert()
        alert.messageText = String(localized: "Save changes?")
        alert.informativeText = String(localized: "Without saving, the annotations are lost.")
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: String(localized: "Discard"))
        alert.window.preventsApplicationTerminationWhenModal = false
        alert.beginSheetModal(for: sender) { [weak self] response in
            switch response {
            case .alertFirstButtonReturn: if self?.saveDocument() == true { sender.close() }
            case .alertThirdButtonReturn: sender.close()
            default: break
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        // A capture that exists only in the temporary folder: restore the thumbnail so it does not disappear without
        // notice.
        if projectURL == nil, !item.isSaved, !item.isExternal { QuickAccess.shared.show(item) }
        // Releases the image and undo history along with the window.
        window?.contentView = nil
        Self.open.removeAll { $0 === self }
    }
}

/// A menu bar app has no File menu: ⌘S, ⌘I, and other shortcuts are handled in the window.
private final class EditorWindow: NSWindow {
    var shortcut: ((String, Bool) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags == .command || flags == [.command, .shift], attachedSheet == nil,
           let key = event.charactersIgnoringModifiers?.lowercased(), shortcut?(key, flags.contains(.shift)) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
