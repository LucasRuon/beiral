import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Marca a alça de arrasto do próprio editor, para a imagem não voltar para dentro dele.
@MainActor protocol EditorDragSource: NSView {}

enum EditorImages {
    private static let fileOptions: [NSPasteboard.ReadingOptionKey: Any] = [
        .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier],
    ]

    static func hasImage(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: fileOptions) ||
        pasteboard.availableType(from: [.png, .tiff]) != nil
    }

    /// Os arquivos de imagem; sem arquivo, a imagem que veio nos dados.
    static func read(_ pasteboard: NSPasteboard) -> [(CGImage, CGFloat)] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: fileOptions) as? [URL] ?? []
        if !urls.isEmpty {
            return urls.compactMap { CaptureOutput.read(CGImageSourceCreateWithURL($0 as CFURL, nil)) }
        }
        guard let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff),
              let image = CaptureOutput.read(CGImageSourceCreateWithData(data as CFData, nil)) else { return [] }
        return [image]
    }
}

/// Onde "Salvar" grava a imagem editada.
enum EditorSave {
    static func format(for url: URL) -> CaptureFormat? {
        switch url.pathExtension.lowercased() {
        case "png": .png
        case "jpg", "jpeg": .jpeg
        case "heic": .heic
        default: nil
        }
    }

    /// Uma captura salva é regravada no lugar. Um arquivo seu, aberto pelo Beiral, nunca é sobrescrito: a edição
    /// vira um arquivo novo na pasta de capturas, como a captura que ainda não foi salva.
    static func destination(for url: URL, isSaved: Bool, isExternal: Bool, folder: URL,
                            preferred: CaptureFormat) -> (url: URL, format: CaptureFormat, replaces: Bool) {
        if isSaved, !isExternal, let format = format(for: url) { return (url, format, true) }
        let own = isExternal ? nil : format(for: url)
        let format = own ?? preferred
        let name = url.deletingPathExtension().lastPathComponent + (isExternal ? String(localized: " (edited)") : "")
        return (TrayStore.freeURL(for: "\(name).\(format.fileExtension)", in: folder), format, false)
    }
}
