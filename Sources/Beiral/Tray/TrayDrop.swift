import AppKit
import UniformTypeIdentifiers

/// O que chega num arrasto até o Tray ou um Pocket vira arquivo: o próprio arquivo, a cópia de um prometido,
/// um `.webloc` para link ou um `.txt` para texto.
enum TrayDrop {
    /// Soltar em qualquer ponto do notch aberto. Texto puro fica de fora: arrastar uma seleção sobre as notas
    /// não pode criar arquivo.
    nonisolated static let notchTypes: [UTType] = [.fileURL, .image, .movie, .audio, .pdf, .archive, .url] + FilePromises.dropTypes
    /// A prateleira do Tray e o Pocket também aceitam texto.
    nonisolated static let shelfTypes: [UTType] = notchTypes + [.plainText]

    private static let fileTypes: [UTType] = [.image, .movie, .audio, .pdf, .archive]

    /// Entrega cada item na thread principal. `made` = arquivo criado agora dentro de `directory`
    /// (link, texto, prometido); `false` = arquivo que já existia e continua onde está. `promised` recebe de
    /// uma vez os arquivos prometidos, para quem os empilha.
    @MainActor
    static func receive(_ providers: [NSItemProvider], into directory: URL, pasteboard: NSPasteboard = NSPasteboard(name: .drag),
                        promised batch: (@MainActor @Sendable ([URL]) -> Void)? = nil,
                        _ deliver: @escaping @MainActor @Sendable (URL, _ made: Bool) -> Void) {
        @Sendable func finish(_ url: URL?, made: Bool) {
            guard let url else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { deliver(url, made) } }
        }
        func has(_ p: NSItemProvider, _ t: UTType) -> Bool { p.hasItemConformingToTypeIdentifier(t.identifier) }
        /// Arquivo prometido: o provedor gera uma cópia temporária, que o sistema apaga ao fim do bloco.
        func promised(_ p: NSItemProvider, _ type: UTType) {
            let suggested = p.suggestedName
            p.loadFileRepresentation(forTypeIdentifier: type.identifier) { tmp, _ in
                guard let tmp else { return }
                let name = suggested.map { n in
                    tmp.pathExtension.isEmpty || n.hasSuffix("." + tmp.pathExtension) ? n : n + "." + tmp.pathExtension
                } ?? tmp.lastPathComponent
                finish(TrayStore.place(name, in: directory) { TrayStore.copy(tmp, to: $0) }, made: true)
            }
        }
        // Arquivos pela pasteboard do arrasto: com texto entre os tipos aceitos, o SwiftUI entrega um `.txt` arrastado
        // só como texto, e o arquivo viraria uma cópia sem nome.
        let files = Self.files(on: pasteboard)
        if !files.isEmpty {
            files.forEach { finish($0, made: false) }
            return
        }
        // Arquivos que só existem depois de pedidos (Fotos, Mail): o provedor do SwiftUI não sabe pedi-los.
        if let promises = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !promises.isEmpty {
            FilePromises.receive(promises, into: directory, each: { deliver($0, true) }, all: batch)
            return
        }
        // Texto formatado de um editor também traz uma imagem ou PDF dele; continua sendo texto.
        if let text = styledText(on: pasteboard) {
            DispatchQueue.global(qos: .userInitiated).async { finish(write(text: text, into: directory), made: true) }
            return
        }
        for p in providers {
            let suggested = p.suggestedName
            if has(p, .fileURL) {
                p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    var url: URL?
                    if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                    else if let u = item as? URL { url = u }
                    finish(url, made: false)
                }
            } else if let type = fileTypes.first(where: { has(p, $0) }) {
                promised(p, type)
            } else if has(p, .url) {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    if url.isFileURL { finish(url, made: false) }
                    else { finish(writeLink(url, title: suggested, into: directory), made: true) }
                }
            } else if has(p, .text) {
                _ = p.loadObject(ofClass: NSString.self) { text, _ in
                    guard let text = text as? String else { return }
                    finish(write(text: text, into: directory), made: true)
                }
            } else if has(p, .item) {
                promised(p, .item)
            }
        }
    }

    nonisolated static func files(on pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// O texto de um arrasto formatado. `nil` se só há o marcador de um anexo (uma imagem arrastada de um documento).
    nonisolated static func styledText(on pasteboard: NSPasteboard) -> String? {
        guard pasteboard.availableType(from: [.rtf, .rtfd]) != nil, let text = pasteboard.string(forType: .string),
              !text.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return text
    }

    /// Texto que é só um endereço da web vira link, não arquivo de texto.
    nonisolated static func webLink(in text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.contains(where: \.isWhitespace), let url = URL(string: t),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil else { return nil }
        return url
    }

    /// Um nome de arquivo a partir de um título: sem separadores, sem ponto no começo (ficaria escondido) e curto.
    nonisolated static func fileName(_ title: String?, fallback: String) -> String {
        let line = (title ?? "").split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        var name = line.map { "/:".contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        name = String(name.prefix(48)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? fallback : name
    }

    nonisolated static func isCaptureType(_ type: NSPasteboard.PasteboardType) -> Bool {
        type == .pdf || NSImage.imageTypes.contains(type.rawValue)
    }

    /// O que o iPhone mandou e o nome que o arquivo leva. Lê a área de transferência, sem gravar nada.
    nonisolated static func captured(on pasteboard: NSPasteboard) -> (data: Data, type: UTType, name: String)? {
        let kinds: [(UTType, String)] = [(.pdf, String(localized: "Scan")), (.jpeg, String(localized: "Photo")), (.heic, String(localized: "Photo")), (.png, String(localized: "Photo")), (.tiff, String(localized: "Photo"))]
        for (type, name) in kinds {
            if let data = pasteboard.data(forType: .init(type.identifier)), !data.isEmpty { return (data, type, name) }
        }
        return nil
    }

    /// Grava PDF, JPEG, HEIC ou PNG como vieram; TIFF vira PNG, menor e aberto em todo lugar. Fora da thread
    /// principal: espera a fila de cópias da Bandeja.
    @discardableResult
    nonisolated static func write(captured: (data: Data, type: UTType, name: String), into directory: URL) -> URL? {
        var (data, kind, name) = captured
        if kind == .tiff, let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) {
            data = png
            kind = .png
        }
        return TrayStore.place("\(name).\(kind.preferredFilenameExtension ?? "dat")", in: directory) {
            (try? data.write(to: $0, options: .withoutOverwriting)) != nil
        }
    }

    @discardableResult
    nonisolated static func writeLink(_ url: URL, title: String?, into directory: URL) -> URL? {
        guard let data = try? PropertyListSerialization.data(fromPropertyList: ["URL": url.absoluteString], format: .xml, options: 0)
        else { return nil }
        let name = fileName(title ?? url.host(), fallback: String(localized: "Link"))
        return TrayStore.place("\(name).webloc", in: directory) {
            guard (try? data.write(to: $0, options: .withoutOverwriting)) != nil else { return false }
            TrayOrigin.link.mark($0)
            return true
        }
    }

    @discardableResult
    nonisolated static func write(text: String, into directory: URL) -> URL? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if let link = webLink(in: text) { return writeLink(link, title: nil, into: directory) }
        let name = fileName(text, fallback: String(localized: "Text"))
        return TrayStore.place("\(name).txt", in: directory) {
            guard (try? Data(text.utf8).write(to: $0, options: .withoutOverwriting)) != nil else { return false }
            TrayOrigin.text.mark($0)
            return true
        }
    }
}
