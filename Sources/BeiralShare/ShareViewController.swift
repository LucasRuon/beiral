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

        // Texto compartilhado chega como conteúdo do item, não como anexo. Com anexos, costuma ser só o título
        // da página ou uma repetição deles.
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
            pasteboard.releaseGlobally()   // o app não recebeu o aviso: não deixa os dados soltos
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

    /// Beiral.app, três níveis acima de Beiral.app/Contents/PlugIns/BeiralShare.appex.
    private static func containingApp() -> URL? {
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if Bundle(url: app)?.bundleIdentifier == "com.lucasruon.Beiral" { return app }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.lucasruon.Beiral")
    }

    /// Um arquivo ou um link da web: o que o Finder e os navegadores compartilham.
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

    /// Texto puro, ou formatado (RTF, HTML) reduzido às palavras.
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

    /// Imagens, PDF e outros dados sem arquivo, no formato em que vieram.
    private static func dataItem(from provider: NSItemProvider) async -> NSPasteboardItem? {
        // Só formatos concretos; "public.image" sozinho é um NSImage arquivado.
        let types = provider.registeredTypeIdentifiers.compactMap(UTType.init).filter { $0.preferredFilenameExtension != nil }
        let item = NSPasteboardItem()
        // Imagens e PDF primeiro; se uma representação falhar, tenta a próxima.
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
            // Imagem só na memória: um NSImage arquivado, que segue como TIFF (a Bandeja grava PNG).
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

    /// "Foto.jpeg" → "Foto", mas "Relatório v1.2" fica inteiro: só sai uma extensão conhecida.
    static func baseName(_ name: String) -> String {
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty, UTType(filenameExtension: ext)?.isDynamic == false else { return name }
        return (name as NSString).deletingPathExtension
    }
}
