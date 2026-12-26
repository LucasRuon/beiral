import AppKit
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Miniaturas leves para o Tray: imagens lidas já reduzidas (uma foto de 6000 px não ocupa dezenas de MB para
/// virar um ícone de 64 pt); PDF, vídeo e documentos pelo Quick Look.
enum Thumbnail {
    static func image(at url: URL, maxPixels: Int = 160) -> NSImage? {
        guard let t = UTType(filenameExtension: url.pathExtension), t.conforms(to: .image),
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,   // respeita a orientação da câmera
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// NSCache é seguro entre threads.
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 200
        return c
    }()

    /// Miniatura de qualquer arquivo; `nil` quando só resta o ícone do tipo.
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
