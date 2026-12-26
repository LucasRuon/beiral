import AppKit
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Lightweight Shelf thumbnails: images are decoded at reduced size (a 6000 px photo does not consume tens of MB to
/// become a 64 pt icon); PDFs, videos, and documents use Quick Look.
enum Thumbnail {
    static func image(at url: URL, maxPixels: Int = 160) -> NSImage? {
        guard let t = UTType(filenameExtension: url.pathExtension), t.conforms(to: .image),
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,   // respects camera orientation
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// NSCache is thread-safe.
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 200
        return c
    }()

    /// Thumbnail for any file; `nil` when only the file type icon is available.
    static func load(at url: URL, maxPixels: Int = 160) async -> NSImage? {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let key = "\(url.path)|\(modified?.timeIntervalSince1970 ?? 0)|\(maxPixels)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        var made = image(at: url, maxPixels: maxPixels)
        if made == nil {
            let side = CGFloat(maxPixels) / 2
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side), scale: 2,
                                                       representationTypes: .thumbnail)
            made = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
        }
        if let made { cache.setObject(made, forKey: key) }
        return made
    }
}
