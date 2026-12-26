import AppKit
import Darwin

// Shelf metadata: pins and stacks live in an index; text and link origins stay on each file.

/// What a Shelf file was when dropped. Stored in a file attribute that survives copying and renaming.
enum TrayOrigin: String {
    case text, link

    private static let attribute = "com.meunotch.tray.origin"
    /// Larger text is dragged as a file: loading it all for a drag is not worthwhile.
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

    /// The first kilobyte of text (a character truncated at the end becomes a replacement character).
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

/// What a Shelf item provides when dragged out: text, a URL, or a file.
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

/// What the tile displays. Reads only the beginning of text: the tile redraws on every mouse pass.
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

/// Pinned items and stacks, by filename.
struct TrayIndex: Codable, Equatable {
    var pinned: Set<String> = []
    var stacks: [[String]] = []

    /// Groups names (newest first): a stack appears at the position of its newest item.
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

    /// Combines into a stack; items leave any previous stack. One pinned item pins the entire stack.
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

    /// Forgets items no longer in the folder.
    mutating func prune(keeping names: Set<String>) {
        pinned.formIntersection(names)
        stacks = stacks.map { $0.filter(names.contains) }.filter { $0.count > 1 }
    }
}
