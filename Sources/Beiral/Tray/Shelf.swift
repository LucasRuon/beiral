import AppKit
import Darwin

// Shelf metadata: pins and stacks live in an index; text and link origins stay on each file.

/// O que um arquivo do Tray era quando foi solto. Fica num atributo do arquivo, que acompanha cópia e renomeação.
enum TrayOrigin: String {
    case text, link

    private static let attribute = "com.meunotch.tray.origin"
    /// Texto maior que isto sai como arquivo: não vale carregar tudo para um arrasto.
    private static let textLimit = 2_000_000

    func mark(_ url: URL) {
        let data = Array(rawValue.utf8)
        _ = url.withUnsafeFileSystemRepresentation { path in
            path.map { setxattr($0, Self.attribute, data, data.count, 0, 0) }
        }
    }

    static func of(_ url: URL) -> TrayOrigin? {
        var buffer = [UInt8](repeating: 0, count: 8)
        let size = url.withUnsafeFileSystemRepresentation { path in
            path.map { getxattr($0, attribute, &buffer, buffer.count, 0, 0) } ?? -1
        }
        return size > 0 ? TrayOrigin(rawValue: String(decoding: buffer.prefix(size), as: UTF8.self)) : nil
    }

    static func text(at url: URL) -> String? {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= textLimit else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// O primeiro quilobyte do texto (um caractere cortado no fim vira o de substituição).
    static func head(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 1024) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func link(at url: URL) -> URL? {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let string = plist["URL"] as? String, let link = URL(string: string), !link.isFileURL else { return nil }
        return link
    }
}

/// O que um item do Tray entrega ao ser arrastado para fora: o texto, o endereço ou o arquivo.
enum TrayContent {
    case text(String), link(URL), file(URL)

    init(_ url: URL) {
        switch TrayOrigin.of(url) {
        case .text: self = TrayOrigin.text(at: url).map(TrayContent.text) ?? .file(url)
        case .link: self = TrayOrigin.link(at: url).map(TrayContent.link) ?? .file(url)
        case nil: self = .file(url)
        }
    }

    var writer: NSPasteboardWriting {
        switch self {
        case .text(let s): s as NSString
        case .link(let u), .file(let u): u as NSURL
        }
    }

    var itemProvider: NSItemProvider {
        switch self {
        case .text(let s): NSItemProvider(object: s as NSString)
        case .link(let u): NSItemProvider(object: u as NSURL)
        case .file(let u): NSItemProvider(contentsOf: u) ?? NSItemProvider()
        }
    }
}

/// O que o quadro mostra. De um texto lê só o começo: o quadro é redesenhado a cada passada do mouse.
enum TrayFace: Equatable {
    case text(String), link(URL), file

    init(_ url: URL) {
        switch TrayOrigin.of(url) {
        case .text: self = TrayOrigin.head(of: url).map(TrayFace.text) ?? .file
        case .link: self = TrayOrigin.link(at: url).map(TrayFace.link) ?? .file
        case nil: self = .file
        }
    }
}

/// Fixados e pilhas, por nome de arquivo.
struct TrayIndex: Codable, Equatable {
    var pinned: Set<String> = []
    var stacks: [[String]] = []

    /// Agrupa os nomes (do mais novo para o mais velho): uma pilha aparece onde está o seu item mais novo.
    func groups(_ names: [String]) -> [[String]] {
        let present = Set(names)
        var done: Set<String> = []
        return names.compactMap { name in
            guard !done.contains(name) else { return nil }
            let group = stacks.first { $0.contains(name) }?.filter(present.contains) ?? [name]
            done.formUnion(group)
            return group
        }
    }

    /// Junta numa pilha; quem já estava em outra sai dela. Uma fixada fixa a pilha toda.
    mutating func stack(_ names: [String]) {
        guard names.count > 1 else { return }
        let pin = names.contains(where: pinned.contains)
        unstack(Set(names))
        stacks.append(names)
        if pin { pinned.formUnion(names) }
    }

    mutating func unstack(_ names: Set<String>) {
        stacks = stacks.map { $0.filter { !names.contains($0) } }.filter { $0.count > 1 }
    }

    mutating func rename(_ old: String, to new: String) {
        if pinned.remove(old) != nil { pinned.insert(new) }
        stacks = stacks.map { $0.map { $0 == old ? new : $0 } }
    }

    /// Esquece o que não está mais na pasta.
    mutating func prune(keeping names: Set<String>) {
        pinned.formIntersection(names)
        stacks = stacks.map { $0.filter(names.contains) }.filter { $0.count > 1 }
    }
}
