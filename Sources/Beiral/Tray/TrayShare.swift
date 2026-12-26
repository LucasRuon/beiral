import AppKit
import UniformTypeIdentifiers

/// What the Share extension delivers: one pasteboard item per shared item, in a named pasteboard announced by
/// `beiral://share?id=…`. Names must match those in `Sources/BeiralShare`.
enum TrayShare {
    static let prefix = "com.lucasruon.beiral.share."
    /// Suggested name for items received without a file.
    static let nameType = NSPasteboard.PasteboardType("com.lucasruon.beiral.name")

    /// The identifier from a share link; `nil` if it is another kind of link.
    static func id(from url: URL) -> UUID? {
        guard URLCommand.schemes.contains(url.scheme?.lowercased() ?? ""), url.host()?.lowercased() == "share",
              let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value
        else { return nil }
        return UUID(uuidString: value)
    }

    /// Off the main thread: writes files through the Shelf copy queue. Returns files to copy and the number of items
    /// created in the folder.
    static func read(_ items: [NSPasteboardItem], into directory: URL) -> (files: [URL], made: Int) {
        var files: [URL] = [], made = 0
        for item in items {
            if let string = item.string(forType: .fileURL), let url = URL(string: string), url.isFileURL {
                files.append(url)
                continue
            }
            if let string = item.string(forType: .URL), let url = URL(string: string),
               ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                if TrayDrop.writeLink(url, title: nil, into: directory) != nil { made += 1 }
                continue
            }
            let suggested = item.string(forType: nameType)
            let dataType = item.types.lazy.filter { $0 != nameType && $0 != .string && $0 != .URL }
                .compactMap { UTType($0.rawValue) }
                // SVG is text (XML) and still an image file.
                .first { $0.conforms(to: .data) && (!$0.conforms(to: .text) || $0.conforms(to: .image)) }
            if let dataType, var data = item.data(forType: .init(dataType.identifier)), !data.isEmpty {
                var kind = dataType
                if kind == .tiff, let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) {
                    data = png
                    kind = .png
                }
                let name = TrayDrop.fileName(suggested, fallback: kind.conforms(to: .image) ? String(localized: "Image") : String(localized: "File"))
                let full = kind.preferredFilenameExtension.map { "\(name).\($0)" } ?? name
                if TrayStore.place(full, in: directory, { (try? data.write(to: $0, options: .withoutOverwriting)) != nil }) != nil {
                    made += 1
                }
                continue
            }
            if let text = item.string(forType: .string), TrayDrop.write(text: text, into: directory) != nil { made += 1 }
        }
        return (files, made)
    }

    @MainActor
    static func receive(_ id: UUID) {
        let pasteboard = NSPasteboard(name: .init(prefix + id.uuidString))
        guard AppModule.tray.isOn() else {
            pasteboard.releaseGlobally()
            return CaptureNotice.info(String(localized: "The Shelf is off (Settings > Modules)."))
        }
        // Items are valid only while the pasteboard exists: read the data before releasing it.
        nonisolated(unsafe) let items = (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types { item.data(forType: type).map { _ = copy.setData($0, forType: type) } }
            return copy
        }
        pasteboard.releaseGlobally()
        guard !items.isEmpty else { return CaptureNotice.error(String(localized: "What you shared didn’t reach the Shelf.")) }
        let count = items.count
        let tray = TrayStore.shared
        let directory = tray.directory
        DispatchQueue.global(qos: .userInitiated).async {
            let result = read(items, into: directory)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    tray.reload()
                    let finish = { (stored: Int) in
                        if stored > 0 { NotificationCenter.default.post(name: .beiralShowTray, object: nil) }
                        // The share sheet has already closed as if sharing succeeded.
                        if stored < count { CaptureNotice.error(String(localized: "Some of what you shared didn’t get into the Shelf.")) }
                    }
                    if result.files.isEmpty { finish(result.made) }
                    else { tray.add(result.files, stack: result.files.count > 1) { finish($0 + result.made) } }
                }
            }
        }
    }
}
