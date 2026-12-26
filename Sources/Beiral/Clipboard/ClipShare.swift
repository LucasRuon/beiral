import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What an item provides for sharing and dragging.
@MainActor
enum ClipShare {
    private static var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Beiral-compartilhar", isDirectory: true) }

    /// Deletes plaintext images created for sharing and dragging: on app launch and quit, deletion, and clearing
    /// history.
    static func purge() { try? FileManager.default.removeItem(at: folder) }

    /// Image filename: the item's name, stripped of characters Finder rejects.
    nonisolated static func imageName(_ item: ClipItem) -> String {
        TrayDrop.fileName(item.title, fallback: String(localized: "Image"))
    }

    /// Image as a PNG file for destinations requiring files. Removed after 10 minutes.
    static func imageFile(_ item: ClipItem) -> URL? {
        guard let data = ClipboardHistory.shared.pngData(item) else { return nil }
        let fm = FileManager.default
        let dir = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard (try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        let file = dir.appendingPathComponent("\(imageName(item)).png")
        guard (try? data.write(to: file)) != nil else { return nil }
        // The recipient will have copied the file long before then.
        DispatchQueue.main.asyncAfter(deadline: .now() + 600) { try? FileManager.default.removeItem(at: dir) }
        return file
    }

    /// Text and links form one block; images and files are sent individually.
    static func objects(_ items: [ClipItem]) -> [NSPasteboardWriting] {
        var out: [NSPasteboardWriting] = []
        let texts = items.filter { $0.kind != .image && $0.kind != .file }
        if texts.count == 1, texts[0].kind == .link,
           let url = URL(string: texts[0].text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            out.append(url as NSURL)
        } else if !texts.isEmpty {
            out.append(texts.map(\.text).joined(separator: "\n") as NSString)
        }
        for item in items {
            switch item.kind {
            case .image: if let file = imageFile(item) { out.append(file as NSURL) }
            case .file: out += item.paths.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) as NSURL }
            case .text, .link, .color: break
            }
        }
        return out
    }

    static func imageProvider(_ item: ClipItem) -> NSItemProvider {
        guard let data = ClipboardHistory.shared.pngData(item) else { return NSItemProvider() }
        let provider = NSItemProvider()
        let name = imageName(item)
        provider.suggestedName = name
        // As a file (dropping in Finder creates "name.png") and as an image.
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { done in
            done(data, nil)
            return nil
        }
        return provider
    }
}

/// macOS sharing picker, anchored to the Clipboard panel.
@MainActor
final class ClipSharePicker: NSObject, NSSharingServicePickerDelegate {
    private var picker: NSSharingServicePicker?
    var isShowing: Bool { picker != nil }
    var chose: () -> Void = {}

    func show(_ items: [Any], in view: NSView) {
        guard !items.isEmpty, let window = view.window else { return }
        let picker = NSSharingServicePicker(items: items)
        picker.delegate = self
        self.picker = picker
        let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        picker.show(relativeTo: NSRect(x: point.x, y: point.y, width: 1, height: 1), of: view, preferredEdge: .minY)
    }

    func close() {
        picker?.close()
        picker = nil
    }

    nonisolated func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        MainActor.assumeIsolated {
            self.picker = nil
            // After the service receives the items, the Clipboard panel moves out of its window's way.
            if service != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.chose() } }
        }
    }
}

/// AppKit drag for multiple items (SwiftUI's `.onDrag` supports only one).
struct ManyDrag: NSViewRepresentable {
    let writers: () -> [NSPasteboardWriting]
    let click: () -> Void

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) { view.writers = writers; view.click = click }

    final class DragView: NSView, NSDraggingSource {
        var writers: () -> [NSPasteboardWriting] = { [] }
        var click: () -> Void = {}
        private var down: NSEvent?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        /// Left button only: right clicks go to the card menu.
        override func hitTest(_ point: NSPoint) -> NSView? {
            switch NSApp.currentEvent?.type {
            case .leftMouseDown, .leftMouseDragged, .leftMouseUp:
                NSApp.currentEvent?.modifierFlags.contains(.control) == true ? nil : super.hitTest(point)
            default: nil
            }
        }
        override func mouseDown(with event: NSEvent) { down = event }
        override func mouseUp(with event: NSEvent) { if down != nil { down = nil; click() } }
        override func mouseDragged(with event: NSEvent) {
            guard let start = down, hypot(event.locationInWindow.x - start.locationInWindow.x,
                                          event.locationInWindow.y - start.locationInWindow.y) > 4 else { return }
            down = nil
            let at = convert(start.locationInWindow, from: nil)
            let items = writers().enumerated().map { i, writer in
                let item = NSDraggingItem(pasteboardWriter: writer)
                let shift = CGFloat(min(i, 4)) * 4
                let icon = (writer as? NSURL).flatMap { $0.isFileURL ? $0.path.map(NSWorkspace.shared.icon(forFile:)) : nil }
                    ?? NSWorkspace.shared.icon(for: writer is NSURL ? .url : .plainText)
                item.setDraggingFrame(NSRect(x: at.x - 24 + shift, y: at.y - 24 - shift, width: 48, height: 48), contents: icon)
                return item
            }
            if !items.isEmpty { beginDraggingSession(with: items, event: start, source: self) }
        }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    }
}
