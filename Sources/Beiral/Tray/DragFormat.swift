import AppKit
import UniformTypeIdentifiers

/// Formato extra oferecido junto de uma imagem arrastada para fora; quem recebe escolhe. Portado do Ledge.
enum DragFormat: String, CaseIterable, Identifiable {
    case none, png, jpeg
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: String(localized: "File only")
        case .png: "PNG"
        case .jpeg: "JPEG"
        }
    }

    static var saved: DragFormat {
        DragFormat(rawValue: UserDefaults.standard.string(forKey: Pref.trayDragFormat) ?? "") ?? .none
    }

    var pasteboardType: NSPasteboard.PasteboardType {
        self == .jpeg ? NSPasteboard.PasteboardType(UTType.jpeg.identifier) : .png
    }

    /// Só imagem que ainda não está no formato pedido.
    func applies(to url: URL) -> Bool {
        guard self != .none, let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) else { return false }
        return !type.conforms(to: self == .png ? .png : .jpeg)
    }

    /// O que um item da Bandeja entrega ao ser arrastado.
    func writer(for content: TrayContent) -> NSPasteboardWriting {
        guard case .file(let url) = content, applies(to: url) else { return content.writer }
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        let provider = DragFormatProvider(url: url, format: self)
        item.setDataProvider(provider, forTypes: [pasteboardType])
        // O item não segura o provedor sozinho.
        objc_setAssociatedObject(item, &providerKey, provider, .OBJC_ASSOCIATION_RETAIN)
        return item
    }

    /// Converte só quando o destino pede, em tamanho cheio e com a orientação da foto aplicada.
    func convert(_ url: URL) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let side = max(props?[kCGImagePropertyPixelWidth] as? Int ?? 0, props?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(side, 1),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let rep = NSBitmapImageRep(cgImage: image)
        return self == .jpeg ? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
                             : rep.representation(using: .png, properties: [:])
    }
}

private final class DragFormatProvider: NSObject, NSPasteboardItemDataProvider {
    let url: URL
    let format: DragFormat

    init(url: URL, format: DragFormat) {
        self.url = url
        self.format = format
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if let data = format.convert(url) { item.setData(data, forType: type) }
    }
}

private nonisolated(unsafe) var providerKey: UInt8 = 0
