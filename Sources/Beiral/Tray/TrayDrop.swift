import AppKit
import UniformTypeIdentifiers

/// Items dragged to the Shelf or a Basket become files: the file itself, a copy of a promised file, a `.webloc` for
/// a link, or a `.txt` for text.
enum TrayDrop {
    /// Drop anywhere on the open notch. Plain text is excluded: dragging a selection over notes must not create a file.
    nonisolated static let notchTypes: [UTType] = [.fileURL, .image, .movie, .audio, .pdf, .archive, .url] + FilePromises.dropTypes
    /// The Shelf's Clipboard panel and the Basket also accept text.
    nonisolated static let shelfTypes: [UTType] = notchTypes + [.plainText]

    private static let fileTypes: [UTType] = [.image, .movie, .audio, .pdf, .archive]

    /// Delivers each item on the main thread. `made` = a file just created in `directory` (link, text, promised file);
    /// `false` = an existing file that stays in place. `promised` receives promised files together for callers that
    /// stack them.
    @MainActor
    static func receive(_ providers: [NSItemProvider], into directory: URL, pasteboard: NSPasteboard = NSPasteboard(name: .drag),
                        promised batch: (@MainActor @Sendable ([URL]) -> Void)? = nil,
                        _ deliver: @escaping @MainActor @Sendable (URL, _ made: Bool) -> Void) {
        @Sendable func finish(_ url: URL?, made: Bool) {
            guard let url else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { deliver(url, made) } }
        }
        func has(_ p: NSItemProvider, _ t: UTType) -> Bool { p.hasItemConformingToTypeIdentifier(t.identifier) }
        /// Promised file: the provider creates a temporary copy that the system deletes when the block ends.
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
        // Files from the drag pasteboard: with text among accepted types, SwiftUI delivers a dragged `.txt` only as text,
        // which would turn the file into an unnamed copy.
        let files = Self.files(on: pasteboard)
        if !files.isEmpty {
            files.forEach { finish($0, made: false) }
            return
        }
        // Files that exist only after being requested (Photos, Mail): SwiftUI's provider cannot request them.
        if let promises = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !promises.isEmpty {
            FilePromises.receive(promises, into: directory, each: { deliver($0, true) }, all: batch)
            return
        }
        // Rich text from an editor also includes an image or PDF of it; it is still text.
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

    /// Text from a rich-text drag. `nil` if it contains only an attachment marker (an image dragged from a document).
    nonisolated static func styledText(on pasteboard: NSPasteboard) -> String? {
        guard pasteboard.availableType(from: [.rtf, .rtfd]) != nil, let text = pasteboard.string(forType: .string),
              !text.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return text
    }

    /// Text containing only a web address becomes a link, not a text file.
    nonisolated static func webLink(in text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.contains(where: \.isWhitespace), let url = URL(string: t),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil else { return nil }
        return url
    }

    /// A filename from a title: short, without separators or a leading dot (which would hide it).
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

    /// What the iPhone sent and the resulting filename. Reads the clipboard without writing anything.
    nonisolated static func captured(on pasteboard: NSPasteboard) -> (data: Data, type: UTType, name: String)? {
        let kinds: [(UTType, String)] = [(.pdf, String(localized: "Scan")), (.jpeg, String(localized: "Photo")), (.heic, String(localized: "Photo")), (.png, String(localized: "Photo")), (.tiff, String(localized: "Photo"))]
        for (type, name) in kinds {
            if let data = pasteboard.data(forType: .init(type.identifier)), !data.isEmpty { return (data, type, name) }
        }
        return nil
    }

    /// Writes PDF, JPEG, HEIC, or PNG as received; converts TIFF to PNG, smaller and widely supported. Off the main
    /// thread: waits for the Shelf copy queue.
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
