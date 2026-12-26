import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Marks the editor's own drag handle to keep the image from being dropped back into it.
@MainActor protocol EditorDragSource: NSView {}

enum EditorImages {
    private static let fileOptions: [NSPasteboard.ReadingOptionKey: Any] = [
        .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier],
    ]

    static func hasImage(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: fileOptions) ||
        pasteboard.availableType(from: [.png, .tiff]) != nil
    }

    /// Image files; if there is no file, the image supplied as data.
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

/// Where "Save" writes the edited image.
enum EditorSave {
    static func format(for url: URL) -> CaptureFormat? {
        switch url.pathExtension.lowercased() {
        case "png": .png
        case "jpg", "jpeg": .jpeg
        case "heic": .heic
        default: nil
        }
    }

    /// A saved capture is rewritten in place. A user file opened by Beiral is never overwritten: the edit becomes a new
    /// file in the captures folder, like an unsaved capture.
    static func destination(for url: URL, isSaved: Bool, isExternal: Bool, folder: URL,
                            preferred: CaptureFormat) -> (url: URL, format: CaptureFormat, replaces: Bool) {
        if isSaved, !isExternal, let format = format(for: url) { return (url, format, true) }
        let own = isExternal ? nil : format(for: url)
        let format = own ?? preferred
        let name = url.deletingPathExtension().lastPathComponent + (isExternal ? String(localized: " (edited)") : "")
        return (TrayStore.freeURL(for: "\(name).\(format.fileExtension)", in: folder), format, false)
    }
}
