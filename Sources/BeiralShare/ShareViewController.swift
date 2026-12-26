import AppKit
import UniformTypeIdentifiers

/// "Share > Beiral": hands what was shared to the Shelf and closes. Everything (files, links, text and data without a
/// file) goes through a privately named pasteboard, and a `beiral://share` tells the app.
/// The names must match the ones in `TrayShare`, in the app. Ported from Ledge.
@objc(BeiralShareViewController)
final class ShareViewController: NSViewController {
    static let pasteboardPrefix = "com.lucasruon.beiral.share."
    static let nameType = NSPasteboard.PasteboardType("com.lucasruon.beiral.name")

    private let label = NSTextField(labelWithString: String(localized: "Adding to Shelf…"))

    override func loadView() {
        let icon = NSImageView(image: NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 22, weight: .medium)
        label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        let stack = NSStackView(views: [icon, label])
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        view = stack
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        Task { @MainActor in await self.share() }
    }

    private func share() async {
        let inputs = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = inputs.flatMap { $0.attachments ?? [] }
        var items: [NSPasteboardItem] = []
        var unreadable = 0
        for provider in providers {
            if let url = await Self.url(from: provider) {
                let item = NSPasteboardItem()
                if url.isFileURL {
                    item.setString(url.absoluteString, forType: .fileURL)
                } else {
                    item.setString(url.absoluteString, forType: .URL)
                    item.setString(url.absoluteString, forType: .string)
                }
                items.append(item)
            } else if let item = await Self.dataItem(from: provider) {
                items.append(item)
            } else if let text = await Self.text(from: provider) {
                let item = NSPasteboardItem()
                item.setString(text, forType: .string)
                items.append(item)
            } else {
                unreadable += 1
            }
        }

        // Shared text arrives as item content, not an attachment. With attachments, it is usually just the page title or a
        // duplicate of them.
        if items.isEmpty {
            for input in inputs {
                guard let text = input.attributedContentText?.string,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let item = NSPasteboardItem()
                item.setString(text, forType: .string)
                items.append(item)
            }
        }

        guard !items.isEmpty, let app = Self.containingApp() else { return finish(failed: true) }
        let id = UUID()
        let pasteboard = NSPasteboard(name: .init(Self.pasteboardPrefix + id.uuidString))
        pasteboard.clearContents()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        guard pasteboard.writeObjects(items), let command = URL(string: "beiral://share?id=\(id.uuidString)"),
              (try? await NSWorkspace.shared.open([command], withApplicationAt: app, configuration: configuration)) != nil else {
            pasteboard.releaseGlobally()   // the app did not receive the notification: do not leave the data unclaimed
            return finish(failed: true)
        }
        if unreadable > 0 {
            label.stringValue = String(localized: "Some items couldn’t be added.")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.finish(failed: false) }
        } else {
            finish(failed: false)
        }
    }

    private func finish(failed: Bool) {
        guard failed else {
            extensionContext?.completeRequest(returningItems: nil)
            return
        }
        label.stringValue = String(localized: "Beiral couldn’t receive this.")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
        }
    }

    /// Beiral.app, three levels above Beiral.app/Contents/PlugIns/BeiralShare.appex.
    private static func containingApp() -> URL? {
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if Bundle(url: app)?.bundleIdentifier == "com.lucasruon.Beiral" { return app }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.lucasruon.Beiral")
    }

    /// A file or web link: what Finder and browsers share.
    private static func url(from provider: NSItemProvider) async -> URL? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                || provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
              provider.canLoadObject(ofClass: NSURL.self) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                continuation.resume(returning: (object as? NSURL) as URL?)
            }
        }
    }

    /// Plain text, or formatted text (RTF, HTML) reduced to words.
    private static func text(from provider: NSItemProvider) async -> String? {
        if provider.canLoadObject(ofClass: NSString.self) {
            return await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                    continuation.resume(returning: (object as? NSString) as String?)
                }
            }
        }
        let styled = provider.registeredTypeIdentifiers.compactMap(UTType.init)
            .first { $0.conforms(to: .rtf) || $0.conforms(to: .flatRTFD) || $0.conforms(to: .html) }
        guard let styled else { return nil }
        let data: Data? = await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(for: styled) { data, _ in continuation.resume(returning: data) }
        }
        guard let data else { return nil }
        return (try? NSAttributedString(data: data, options: [:], documentAttributes: nil))?.string
    }

    /// Images, PDF, and other data without a file, in their original format.
    private static func dataItem(from provider: NSItemProvider) async -> NSPasteboardItem? {
        // Concrete formats only; "public.image" alone is an archived NSImage.
        let types = provider.registeredTypeIdentifiers.compactMap(UTType.init).filter { $0.preferredFilenameExtension != nil }
        let item = NSPasteboardItem()
        // Images and PDF first; if one representation fails, tries the next.
        let candidates = types.filter { $0.conforms(to: .image) || $0.conforms(to: .pdf) }
            + types.filter { $0.conforms(to: .data) && !$0.conforms(to: .text) && !$0.conforms(to: .image) && !$0.conforms(to: .pdf) }
        var loaded: (Data, UTType)?
        for type in candidates {
            let data: Data? = await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(for: type) { data, _ in continuation.resume(returning: data) }
            }
            if let data, !data.isEmpty { loaded = (data, type); break }
        }
        if let (data, type) = loaded {
            item.setData(data, forType: .init(type.identifier))
        } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            // In-memory image: an archived NSImage, forwarded as TIFF (the Shelf saves PNG).
            let archive: Data? = await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(for: .image) { data, _ in continuation.resume(returning: data) }
            }
            guard let archive,
                  let image = (try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSImage.self, from: archive))
                    ?? NSImage(data: archive),
                  let tiff = image.tiffRepresentation else { return nil }
            item.setData(tiff, forType: .tiff)
        } else {
            return nil
        }
        if let name = provider.suggestedName, !name.isEmpty {
            item.setString(Self.baseName(name), forType: nameType)
        }
        return item
    }

    /// "Foto.jpeg" → "Foto", but "Relatorio v1.2" stays whole: only known extensions are removed.
    static func baseName(_ name: String) -> String {
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty, UTType(filenameExtension: ext)?.isDynamic == false else { return name }
        return (name as NSString).deletingPathExtension
    }
}
