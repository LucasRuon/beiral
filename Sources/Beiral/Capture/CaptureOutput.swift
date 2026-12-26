import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Uma captura feita (ou uma imagem aberta para o acesso rápido).
@MainActor
final class CaptureItem: ObservableObject, Identifiable {
    let id = UUID()
    /// Muda quando o editor regrava a captura.
    @Published var image: CGImage
    /// Pixels por ponto.
    let scale: CGFloat
    @Published var fileURL: URL
    /// Já está na pasta de capturas (ou onde você salvou).
    @Published var isSaved: Bool
    /// Arquivo seu, aberto pelo Beiral: não é movido nem vai para a Lixeira.
    var isExternal: Bool
    let kind: Kind

    /// Numa gravação, `image` é só um quadro para a miniatura.
    enum Kind: Equatable {
        case image, video, gif

        init(_ url: URL) {
            let type = UTType(filenameExtension: url.pathExtension)
            self = type?.conforms(to: .gif) == true ? .gif : type?.conforms(to: .audiovisualContent) == true ? .video : .image
        }
    }

    /// Para uma gravação sem quadro legível.
    static let blank = CaptureSource.drawing(CGSize(width: 160, height: 100), label: String(localized: "Recording"))

    init(image: CGImage, fileURL: URL, scale: CGFloat, isSaved: Bool, isExternal: Bool = false, kind: Kind = .image) {
        self.kind = kind
        self.image = image
        self.fileURL = fileURL
        self.scale = scale
        self.isSaved = isSaved
        self.isExternal = isExternal
    }

    /// Leva a temporária para a pasta de capturas. `false` quando não deu (o arquivo fica onde estava).
    @discardableResult
    func saveToFolder() -> Bool {
        guard !isSaved else { return true }
        let folder = CaptureFolders.save()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            CaptureNotice.error(String(localized: "Couldn’t save: \(error.localizedDescription)"))
            return false
        }
        let destination = TrayStore.freeURL(for: fileURL.lastPathComponent, in: folder)
        // A temporária pode ter sido apagada (limpeza, histórico) com a imagem ainda na tela: grava de novo.
        if kind == .image, !FileManager.default.fileExists(atPath: fileURL.path),
           let data = CaptureOutput.encode(image, format: EditorSave.format(for: fileURL) ?? .png, scale: scale),
           (try? data.write(to: destination, options: .atomic)) != nil {
            fileURL = destination
            isSaved = true
            CaptureRecents.add(destination)
            return true
        }
        return move(to: destination)
    }

    @discardableResult
    func move(to destination: URL) -> Bool {
        do {
            let old = fileURL
            // Vale também para substituir um arquivo em outro volume.
            try ClipBackup.move(old, to: destination)
            fileURL = destination
            isSaved = true
            CaptureRecents.replace(old, with: destination)
            return true
        } catch {
            CaptureNotice.error(String(localized: "Couldn’t save: \(error.localizedDescription)"))
            return false
        }
    }
}

/// Nomes, formatos e gravação. Portado do Printou.
enum CaptureOutput {
    /// Factory names of captures and recordings, in the interface language. A pattern you saved stays as it is.
    static func defaultPattern(_ language: AppLanguage = .current) -> String {
        language == .portuguese ? "Captura {data} às {hora}" : "Capture {date} at {time}"
    }

    static func recordingPattern(_ language: AppLanguage = .current) -> String {
        language == .portuguese ? "Gravação {data} às {hora}" : "Recording {date} at {time}"
    }

    /// Replaces {date}/{data}, {time}/{hora} and {app}; what a file name cannot hold is removed.
    /// `fallback` (the capture pattern by default) names the file when nothing is left.
    static func baseName(pattern: String, date: Date = Date(), app: String, language: AppLanguage = .current,
                         fallback: String? = nil) -> String {
        let day = DateFormatter(), time = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        time.locale = day.locale
        day.dateFormat = "yyyy-MM-dd"
        time.dateFormat = "HH.mm.ss"
        func expand(_ text: String) -> String {
            var text = text
            for (placeholder, value) in [("{date}", day.string(from: date)), ("{data}", day.string(from: date)),
                                         ("{time}", time.string(from: date)), ("{hora}", time.string(from: date)),
                                         ("{app}", app)] {
                text = text.replacingOccurrences(of: placeholder, with: value)
            }
            return sanitized(text)
        }
        let name = expand(pattern)
        return name.isEmpty ? expand(fallback ?? defaultPattern(language)) : name
    }

    /// Sem barras nem dois-pontos, e sem ponto no começo (o arquivo sumiria no Finder).
    static func sanitized(_ name: String) -> String {
        var s = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix(".") { s.removeFirst() }
        return String(s.prefix(200))
    }

    static func encode(_ image: CGImage, format: CaptureFormat, scale: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, format.type.identifier as CFString, 1, nil) else { return nil }
        var props: [CFString: Any] = [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale]
        if format != .png {
            props[kCGImageDestinationLossyCompressionQuality] = 0.9
            props[kCGImageDestinationBackgroundColor] = CGColor(gray: 1, alpha: 1)
        }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// Grava com um nome livre em `folder`.
    @MainActor static func write(_ image: CGImage, scale: CGFloat, format: CaptureFormat, name: String, retinaSuffix: Bool,
                                 in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var name = name
        if retinaSuffix, scale >= 2, !name.hasSuffix("@2x") { name += "@2x" }
        guard let data = encode(image, format: format, scale: scale) else { throw CaptureError.encodingFailed }
        let url = TrayStore.freeURL(for: "\(name).\(format.fileExtension)", in: folder)
        try data.write(to: url, options: [.atomic])
        return url
    }

    /// Reduz uma captura Retina para 1x.
    static func oneX(_ image: CGImage, scale: CGFloat) -> (CGImage, CGFloat) {
        guard scale > 1, let ctx = makeTopLeftContext(width: Int((CGFloat(image.width) / scale).rounded()),
                                                      height: Int((CGFloat(image.height) / scale).rounded())) else { return (image, scale) }
        ctx.interpolationQuality = .high
        drawImageTopLeft(image, in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height), ctx: ctx)
        return ctx.makeImage().map { ($0, 1) } ?? (image, scale)
    }

    /// Contorno fino, para a captura não se confundir com um fundo da mesma cor.
    static func bordered(_ image: CGImage, scale: CGFloat) -> CGImage {
        guard let ctx = makeTopLeftContext(width: image.width, height: image.height) else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        drawImageTopLeft(image, in: rect, ctx: ctx)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.25))
        ctx.setLineWidth(scale)
        ctx.stroke(rect.insetBy(dx: scale / 2, dy: scale / 2))
        return ctx.makeImage() ?? image
    }

    /// A imagem (PNG e TIFF) e, se pedido, o arquivo junto.
    @discardableResult
    static func copy(_ image: CGImage, scale: CGFloat, fileURL: URL?, to pasteboard: NSPasteboard) -> Bool {
        let item = NSPasteboardItem()
        guard let png = encode(image, format: .png, scale: scale) else { return false }
        item.setData(png, forType: .png)
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        if let tiff = rep.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        if let fileURL { item.setString(fileURL.absoluteString, forType: .fileURL) }
        pasteboard.clearForOwnWrite()
        return pasteboard.writeObjects([item])
    }

    /// Uma gravação vai para a área de transferência como arquivo.
    static func copyFile(_ url: URL, to pasteboard: NSPasteboard) {
        pasteboard.clearForOwnWrite()
        pasteboard.writeObjects([url as NSURL])
    }

    /// Uma imagem de arquivo ou de dados, com a densidade dela (72 dpi = 1x).
    static func read(_ source: CGImageSource?) -> (CGImage, CGFloat)? {
        guard let source else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let side = max(props?[kCGImagePropertyPixelWidth] as? Int ?? 0, props?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        // Uma foto vertical de iPhone vem deitada, com a orientação à parte: aplica.
        let turned = (props?[kCGImagePropertyOrientation] as? Int ?? 1) != 1
        let image = turned ? CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary) : CGImageSourceCreateImageAtIndex(source, 0, nil)
        guard let image else { return nil }
        let dpi = props?[kCGImagePropertyDPIWidth] as? Double ?? 72
        return (image, max(1, CGFloat(dpi / 72)))
    }
}

/// Os arquivos de captura, do mais novo para o mais velho: o histórico, "Reabrir a última" e a área Captura.
enum CaptureRecents {
    static let limit = 300

    static func list(_ d: UserDefaults = .standard) -> [URL] {
        (d.stringArray(forKey: Pref.captureRecent) ?? []).filter { FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    static func add(_ url: URL, _ d: UserDefaults = .standard) {
        var paths = d.stringArray(forKey: Pref.captureRecent) ?? []
        paths.removeAll { $0 == url.path }
        paths.insert(url.path, at: 0)
        d.set(Array(paths.prefix(limit)), forKey: Pref.captureRecent)
    }

    static func replace(_ old: URL, with new: URL, _ d: UserDefaults = .standard) {
        let paths = (d.stringArray(forKey: Pref.captureRecent) ?? []).map { $0 == old.path ? new.path : $0 }
        d.set(paths, forKey: Pref.captureRecent)
    }

    static func remove(_ url: URL, _ d: UserDefaults = .standard) {
        d.set((d.stringArray(forKey: Pref.captureRecent) ?? []).filter { $0 != url.path }, forKey: Pref.captureRecent)
    }
}
