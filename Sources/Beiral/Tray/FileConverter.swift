import AppKit
import AVFoundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// File conversion for the Shelf converter: images (ImageIO), PDF (PDFKit), text documents (AppKit), and
/// audio/video (AVFoundation). Everything runs off the main thread and stays on the Mac.
enum FileConverter {
    enum Target: String, CaseIterable, Identifiable {
        case png, jpeg, heic, tiff, pdf, mp4, mov, m4a, wav, docx, rtf, txt, webp, gif
        var id: String { rawValue }
        var title: String {
            switch self {
            case .mp4: String(localized: "MP4 Video")
            case .mov: String(localized: "MOV Video")
            case .m4a: String(localized: "M4A Audio")
            case .wav: String(localized: "WAV Audio")
            case .txt: String(localized: "Text (TXT)")
            case .webp: "WebP"
            default: rawValue.uppercased()
            }
        }
        var ext: String { self == .jpeg ? "jpg" : rawValue }
        var utType: UTType {
            switch self {
            case .png: .png
            case .jpeg: .jpeg
            case .heic: .heic
            case .tiff: .tiff
            case .pdf: .pdf
            case .mp4: .mpeg4Movie
            case .mov: .quickTimeMovie
            case .m4a: .mpeg4Audio
            case .wav: .wav
            case .docx: UTType(filenameExtension: "docx") ?? .data
            case .rtf: .rtf
            case .txt: .plainText
            case .webp: .webP
            case .gif: .gif
            }
        }
    }

    /// How much to reduce the output. Applies to images, PDF pages, and video.
    enum Quality: String, CaseIterable, Identifiable {
        case high, medium, small
        var id: String { rawValue }
        var title: String {
            switch self {
            case .high: String(localized: "Original")
            case .medium: String(localized: "medium.feminine", defaultValue: "Medium")
            case .small: String(localized: "small.feminine", defaultValue: "Small")
            }
        }
        /// Longest image edge in pixels (`nil` = unchanged).
        var maxPixels: Int? {
            switch self {
            case .high: nil
            case .medium: 2560
            case .small: 1280
            }
        }
        var compression: Double {
            switch self {
            case .high: 0.92
            case .medium: 0.75
            case .small: 0.55
            }
        }
        var pageDPI: CGFloat {
            switch self {
            case .high: 200
            case .medium: 144
            case .small: 96
            }
        }
        var videoPreset: String {
            switch self {
            case .high: AVAssetExportPresetHighestQuality
            case .medium: AVAssetExportPreset1280x720
            case .small: AVAssetExportPreset640x480
            }
        }

        static var saved: Quality { Quality(rawValue: UserDefaults.standard.string(forKey: Pref.convertQuality) ?? "") ?? .high }
    }

    enum Failure: LocalizedError {
        case unsupported, failed(String)
        var errorDescription: String? {
            switch self {
            case .unsupported: String(localized: "Unsupported format")
            case .failed(let m): m
            }
        }
    }

    enum Kind { case image, pdf, video, audio, document }

    /// HTML is deliberately excluded: the system reader would download resources referenced by the page.
    private static let documentTypes: [String: NSAttributedString.DocumentType] = [
        "docx": .officeOpenXML, "doc": .docFormat, "rtf": .rtf, "rtfd": .rtfd, "odt": .openDocument,
        "txt": .plain, "md": .plain, "markdown": .plain,
    ]

    /// A PDF larger than this would produce hundreds of files in the Shelf.
    static let maxPages = 100

    static func kind(of url: URL) -> Kind? {
        let ext = url.pathExtension.lowercased()
        if documentTypes[ext] != nil { return .document }
        guard let t = UTType(filenameExtension: ext) else { return nil }
        if t.conforms(to: .pdf) { return .pdf }
        if t.conforms(to: .svg) { return nil }
        if t.conforms(to: .image) { return .image }
        if t.conforms(to: .movie) || t.conforms(to: .video) { return .video }
        if t.conforms(to: .audio) { return .audio }
        return nil
    }

    /// Suitable formats for this file. Its own format appears only when the quality setting reduces its size.
    static func targets(for url: URL, quality: Quality = .high) -> [Target] {
        guard let kind = kind(of: url) else { return [] }
        let all: [Target] = switch kind {
        case .image: [.png, .jpeg, .heic, .tiff, .pdf]
        case .pdf: [.png, .jpeg, .txt]
        case .video: [.mp4, .mov, .m4a]
        case .audio: [.m4a, .wav]
        case .document: [.pdf, .docx, .rtf, .txt]
        }
        let own = UTType(filenameExtension: url.pathExtension.lowercased())
        let shrinks = quality != .high && (kind == .image || kind == .video)
        return all.filter { $0.utType != own || (shrinks && $0 != .pdf) }
    }

    /// Common targets for multiple files.
    static func commonTargets(for urls: [URL], quality: Quality = .high) -> [Target] {
        guard var common = urls.first.map({ targets(for: $0, quality: quality) }) else { return [] }
        for u in urls.dropFirst() { let t = targets(for: u, quality: quality); common = common.filter { t.contains($0) } }
        return common
    }

    /// A format that requires an installed tool: `missing` describes what is missing for display in the menu.
    struct External: Identifiable, Equatable {
        let target: Target
        var missing: String?
        var id: String { target.rawValue }
    }

    /// WebP (cwebp and gif2webp) for images and GIF (ffmpeg) for videos.
    static func external(for urls: [URL], find: (String) -> URL? = { Tools.find($0) }) -> [External] {
        guard !urls.isEmpty else { return [] }
        let kinds = urls.map { kind(of: $0) }
        func lacking(_ tools: Set<String>, package: String) -> String? {
            let gone = tools.filter { find($0) == nil }.sorted()
            return gone.isEmpty ? nil
                : String(localized: "install \(gone.joined(separator: String(localized: " and "))) (brew install \(package))")
        }
        let extensions = urls.map { $0.pathExtension.lowercased() }
        if kinds.allSatisfy({ $0 == .image }), extensions.contains(where: { $0 != "webp" }) {
            let tools = Set(extensions.filter { $0 != "webp" }.map { $0 == "gif" ? "gif2webp" : "cwebp" })
            return [External(target: .webp, missing: lacking(tools, package: "webp"))]
        }
        if kinds.allSatisfy({ $0 == .video }) {
            return [External(target: .gif, missing: lacking(["ffmpeg"], package: "ffmpeg"))]
        }
        return []
    }

    /// Conversion card buttons: formats supported by all files, in a fixed order, plus those requiring a tool
    /// (`missing` explains the disabled button).
    static func choices(for urls: [URL], quality: Quality = .high, find: (String) -> URL? = { Tools.find($0) }) -> [External] {
        let all = commonTargets(for: urls, quality: quality).map { External(target: $0) } + external(for: urls, find: find)
        let order: [Target] = [.png, .jpeg, .heic, .webp, .tiff, .pdf, .mp4, .mov, .gif, .m4a, .wav, .docx, .rtf, .txt]
        return all.sorted { order.firstIndex(of: $0.target)! < order.firstIndex(of: $1.target)! }
    }

    /// Multiple images and PDFs can become a single PDF.
    static func canMerge(_ urls: [URL]) -> Bool {
        urls.count > 1 && urls.allSatisfy { let k = kind(of: $0); return k == .image || k == .pdf }
    }

    // MARK: Input

    /// The original's name without its extension, cut so that what the results add (" (merged).pdf", " p12.jpeg", " 2")
    /// still fits in the 255 bytes of a file name.
    static func stem(of url: URL) -> String {
        var stem = url.deletingPathExtension().lastPathComponent
        while stem.utf8.count > 235 { stem.removeLast() }
        return stem
    }

    /// Converts and returns new files (one per page for PDF to image), beside the original or in `directory`.
    static func convert(_ src: URL, to target: Target, quality: Quality = .high, into directory: URL? = nil) async throws -> [URL] {
        guard let kind = kind(of: src) else { throw Failure.unsupported }
        let base = stem(of: src)
        return try await staged(into: directory ?? src.deletingLastPathComponent()) { work in
            let out = work.appendingPathComponent("\(base).\(target.ext)")
            switch (kind, target) {
            case (.image, .webp): try await webP(src, quality: quality, work: work, dst: out)
            case (.video, .gif): try await videoGIF(src, quality: quality, work: work, dst: out)
            case (.image, .pdf): try imagePDF(src, quality: quality, to: out)
            case (.image, .png), (.image, .jpeg), (.image, .heic), (.image, .tiff): try convertImage(src, to: target, quality: quality, dst: out)
            case (.pdf, .png), (.pdf, .jpeg): return try renderPages(src, to: target, quality: quality, work: work, base: base)
            case (.pdf, .txt): try pdfText(src, to: out)
            case (.video, .mp4), (.video, .mov), (.video, .m4a), (.audio, .m4a): try await export(src, to: target, quality: quality, dst: out)
            case (.audio, .wav): try writeWAV(src, to: out)
            case (.document, .pdf), (.document, .docx), (.document, .rtf), (.document, .txt): try convertDocument(src, to: target, dst: out)
            default: throw Failure.unsupported
            }
            return [out]
        }
    }

    /// Merges images and PDFs into one PDF, sorted by name (like Finder: "p2" before "p10"). The Shelf lists newest
    /// first, which would reverse the order.
    static func merge(_ unordered: [URL], quality: Quality = .high, into directory: URL? = nil) async throws -> URL {
        let urls = unordered.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard let first = urls.first else { throw Failure.unsupported }
        let name = String(localized: "\(stem(of: first)) (merged).pdf")
        let made = try await staged(into: directory ?? first.deletingLastPathComponent()) { work in
            let result = PDFDocument()
            for (i, url) in urls.enumerated() {
                let part: PDFDocument
                if kind(of: url) == .pdf {
                    part = try openPDF(url)
                } else {
                    let page = work.appendingPathComponent("parte\(i).pdf")
                    try imagePDF(url, quality: quality, to: page)
                    part = try openPDF(page)
                }
                for n in 0..<part.pageCount {
                    if let p = part.page(at: n)?.copy() as? PDFPage { result.insert(p, at: result.pageCount) }
                }
            }
            let out = work.appendingPathComponent(name)
            guard result.pageCount > 0, result.write(to: out) else { throw Failure.failed(String(localized: "Couldn’t write the PDF")) }
            return [out]
        }
        return made[0]
    }

    /// Writes to a temporary folder, then moves to the destination without overwriting: a failure midway leaves no
    /// partial files.
    static func staged(into directory: URL, _ make: (URL) async throws -> [URL]) async throws -> [URL] {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("Beiral-convert/\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        var moved: [URL] = []
        for file in try await make(work) {
            let base = file.deletingPathExtension().lastPathComponent, ext = file.pathExtension
            var dst = directory.appendingPathComponent(file.lastPathComponent)
            var n = 2
            while fm.fileExists(atPath: dst.path) {
                dst = directory.appendingPathComponent("\(base) \(n).\(ext)")
                n += 1
            }
            try fm.moveItem(at: file, to: dst)
            moved.append(dst)
        }
        return moved
    }

    // MARK: Images

    private static func imageSource(_ url: URL) throws -> (source: CGImageSource, props: [CFString: Any]) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { throw Failure.unsupported }
        return (source, props)
    }

    /// The image with camera orientation applied and its longest edge limited.
    private static func oriented(_ source: CGImageSource, props: [CFString: Any], maxPixels: Int?) throws -> CGImage {
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let side = min(maxPixels ?? .max, max(w, h))
        guard side > 0, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary) else { throw Failure.unsupported }
        return image
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
    }

    /// JPEG has no transparency: without this, transparent backgrounds would turn black.
    private static func onWhite(_ image: CGImage) throws -> CGImage {
        guard hasAlpha(image) else { return image }
        let ctx = try bitmap(width: image.width, height: image.height)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let flat = ctx.makeImage() else { throw Failure.unsupported }
        return flat
    }

    private static func bitmap(width: Int, height: Int) throws -> CGContext {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw Failure.failed(String(localized: "Image too large")) }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx
    }

    private static func write(_ image: CGImage, as target: Target, quality: Quality, to dst: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(dst as CFURL, target.utType.identifier as CFString, 1, nil)
        else { throw Failure.unsupported }
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality.compression]
        if target == .tiff { props[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 5] }  // LZW
        CGImageDestinationAddImage(dest, try target == .jpeg ? onWhite(image) : image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Failure.failed(String(localized: "Failed to write \(target.title)")) }
    }

    private static func convertImage(_ src: URL, to target: Target, quality: Quality, dst: URL) throws {
        let (source, props) = try imageSource(src)
        let transparent = props[kCGImagePropertyHasAlpha] as? Bool ?? false
        // Without downscaling, preserves the original metadata (date, location, orientation).
        if quality == .high, !(target == .jpeg && transparent) {
            guard let dest = CGImageDestinationCreateWithURL(dst as CFURL, target.utType.identifier as CFString, 1, nil)
            else { throw Failure.unsupported }
            var out = props
            out[kCGImageDestinationLossyCompressionQuality] = quality.compression
            CGImageDestinationAddImageFromSource(dest, source, 0, out as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw Failure.failed(String(localized: "Failed to write \(target.title)")) }
        } else {
            try write(try oriented(source, props: props, maxPixels: quality.maxPixels), as: target, quality: quality, to: dst)
        }
    }

    /// An image on a PDF page matching its size (up to the length of an A4 sheet).
    private static func imagePDF(_ src: URL, quality: Quality, to dst: URL) throws {
        let (source, props) = try imageSource(src)
        var image = try oriented(source, props: props, maxPixels: quality.maxPixels)
        // At reduced quality, the page contains a JPEG (Quartz embeds it as is); at original quality, it is lossless.
        if quality != .high {
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw Failure.unsupported }
            CGImageDestinationAddImage(dest, try onWhite(image), [kCGImageDestinationLossyCompressionQuality: quality.compression] as CFDictionary)
            guard CGImageDestinationFinalize(dest), let provider = CGDataProvider(data: data),
                  let jpeg = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            else { throw Failure.unsupported }
            image = jpeg
        }
        let scale = min(1, 842 / CGFloat(max(image.width, image.height)))
        var box = CGRect(x: 0, y: 0, width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        guard let ctx = CGContext(dst as CFURL, mediaBox: &box, nil) else { throw Failure.failed(String(localized: "Couldn’t write the PDF")) }
        ctx.beginPDFPage(nil)
        ctx.draw(image, in: box)
        ctx.endPDFPage()
        ctx.closePDF()
    }

    // MARK: Installed tools

    private static func tool(_ name: String) throws -> URL {
        guard let url = Tools.find(name) else { throw Failure.failed(String(localized: "\(name) isn’t installed on this Mac")) }
        return url
    }

    private static func webP(_ src: URL, quality: Quality, work: URL, dst: URL) async throws {
        let q = String(Int((quality.compression * 100).rounded()))
        // Passes the GIF directly to preserve animation.
        if src.pathExtension.lowercased() == "gif" {
            try await Tools.run(tool("gif2webp"), ["-lossy", "-q", q, src.path, "-o", dst.path], failure: String(localized: "Failed to write WebP"))
            return
        }
        let encoder = try tool("cwebp")
        // cwebp cannot read HEIC or apply camera orientation: it receives a prepared PNG.
        let (source, props) = try imageSource(src)
        let png = work.appendingPathComponent("entrada-\(UUID().uuidString).png")
        try write(try oriented(source, props: props, maxPixels: quality.maxPixels), as: .png, quality: quality, to: png)
        try await Tools.run(encoder, ["-quiet", "-q", q, png.path, "-o", dst.path], failure: String(localized: "Failed to write WebP"))
    }

    /// Long GIFs take hundreds of MB: reject them rather than silently truncate the video.
    static let maxGIFSeconds = 60.0

    private static func videoGIF(_ src: URL, quality: Quality, work: URL, dst: URL) async throws {
        let ffmpeg = try tool("ffmpeg")
        if let duration = try? await AVURLAsset(url: src).load(.duration), duration.seconds > maxGIFSeconds {
            throw Failure.failed(String(localized: "Video longer than 1 minute: the GIF would be too large"))
        }
        let width = quality == .high ? 960 : (quality == .medium ? 640 : 480)
        let frames = "fps=12,scale='min(\(width),iw)':-2:flags=lanczos"
        // Local files only: a playlist disguised as a video cannot fetch anything over the network.
        let input = ["-nostdin", "-loglevel", "error", "-protocol_whitelist", "file", "-i", src.path]
        // Two passes: in a single pass, ffmpeg holds every frame in memory until the palette is ready.
        let palette = work.appendingPathComponent("paleta-\(UUID().uuidString).png")
        try await Tools.run(ffmpeg, input + ["-vf", "\(frames),palettegen", palette.path], failure: String(localized: "Failed to write GIF"))
        try await Tools.run(ffmpeg, input + ["-protocol_whitelist", "file", "-i", palette.path,
                                             "-lavfi", "\(frames)[x];[x][1:v]paletteuse", "-loop", "0", dst.path],
                            failure: String(localized: "Failed to write GIF"))
    }

    // MARK: PDF

    private static func openPDF(_ url: URL) throws -> PDFDocument {
        guard let doc = PDFDocument(url: url) else { throw Failure.failed(String(localized: "Couldn’t read the PDF")) }
        guard !doc.isLocked else { throw Failure.failed(String(localized: "Password-protected PDF")) }
        return doc
    }

    private static func renderPages(_ src: URL, to target: Target, quality: Quality, work: URL, base: String) throws -> [URL] {
        let doc = try openPDF(src)
        guard doc.pageCount > 0 else { throw Failure.failed(String(localized: "PDF with no pages")) }
        guard doc.pageCount <= maxPages else { throw Failure.failed(String(localized: "PDF with more than \(maxPages) pages")) }
        return try (0..<doc.pageCount).map { n in
            try autoreleasepool {
                guard let page = doc.page(at: n) else { throw Failure.failed(String(localized: "Couldn’t read the PDF")) }
                var size = page.bounds(for: .cropBox).size
                if page.rotation % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
                let scale = min(quality.pageDPI / 72, 6000 / max(size.width, size.height, 1))
                let ctx = try bitmap(width: max(1, Int((size.width * scale).rounded())), height: max(1, Int((size.height * scale).rounded())))
                ctx.scaleBy(x: scale, y: scale)
                page.draw(with: .cropBox, to: ctx)
                guard let image = ctx.makeImage() else { throw Failure.failed(String(localized: "Failed to draw the page")) }
                let name = doc.pageCount == 1 ? base : "\(base) p\(n + 1)"
                let out = work.appendingPathComponent("\(name).\(target.ext)")
                try write(image, as: target, quality: quality, to: out)
                return out
            }
        }
    }

    private static func pdfText(_ src: URL, to dst: URL) throws {
        let text = try openPDF(src).string ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.failed(String(localized: "The PDF has no text (image only)")) }
        try text.write(to: dst, atomically: false, encoding: .utf8)
    }

    // MARK: Documents

    private static func readDocument(_ src: URL) throws -> (text: NSAttributedString, paper: CGSize?) {
        guard let type = documentTypes[src.pathExtension.lowercased()] else { throw Failure.unsupported }
        if type == .plain {
            var encoding = String.Encoding.utf8
            guard let s = (try? String(contentsOf: src, encoding: .utf8))
                ?? (try? String(contentsOf: src, usedEncoding: &encoding))
                ?? (try? String(contentsOf: src, encoding: .windowsCP1252)) else { throw Failure.failed(String(localized: "Couldn’t read the text")) }
            return (NSAttributedString(string: s, attributes: [.font: NSFont(name: "Helvetica", size: 11) ?? .systemFont(ofSize: 11)]), nil)
        }
        // Specifies the type explicitly: otherwise the system could treat the content as HTML and fetch network resources.
        var attributes: NSDictionary?
        let text = try NSAttributedString(url: src, options: [.documentType: type], documentAttributes: &attributes)
        return (text, (attributes?[NSAttributedString.DocumentAttributeKey.paperSize] as? NSValue)?.sizeValue)
    }

    private static func convertDocument(_ src: URL, to target: Target, dst: URL) throws {
        let doc = try readDocument(src)
        let all = NSRange(location: 0, length: doc.text.length)
        switch target {
        case .pdf: try textPDF(doc.text, paper: doc.paper, to: dst)
        case .txt: try doc.text.string.write(to: dst, atomically: false, encoding: .utf8)
        case .rtf, .docx:
            try doc.text.data(from: all, documentAttributes: [.documentType: target == .rtf ? NSAttributedString.DocumentType.rtf : .officeOpenXML])
                .write(to: dst)
        default: throw Failure.unsupported
        }
    }

    /// Paginates text onto sheets (A4 if the document does not specify a size).
    static func textPDF(_ text: NSAttributedString, paper: CGSize?, to dst: URL, limit: Int = 2000) throws {
        let page = paper.flatMap { $0.width > 200 && $0.height > 200 ? $0 : nil } ?? CGSize(width: 595, height: 842)
        let margin: CGFloat = 56
        let area = CGSize(width: page.width - 2 * margin, height: page.height - 2 * margin)
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        var containers: [NSTextContainer] = []
        var laid = 0
        repeat {
            let container = NSTextContainer(size: area)
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            containers.append(container)
            let range = layout.glyphRange(for: container)
            // Something cannot fit on any page (a huge image): stop instead of creating endless sheets.
            if range.length == 0 { break }
            laid = NSMaxRange(range)
        } while laid < layout.numberOfGlyphs && containers.count < limit
        // Fail rather than return a truncated PDF as if it were complete.
        guard laid >= layout.numberOfGlyphs else { throw Failure.failed(String(localized: "Document too large to become a complete PDF")) }

        var box = CGRect(origin: .zero, size: page)
        guard let ctx = CGContext(dst as CFURL, mediaBox: &box, nil) else { throw Failure.failed(String(localized: "Couldn’t write the PDF")) }
        let previous = NSGraphicsContext.current
        defer { NSGraphicsContext.current = previous }
        for container in containers {
            ctx.beginPDFPage(nil)
            ctx.translateBy(x: 0, y: page.height)
            ctx.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            let range = layout.glyphRange(for: container)
            layout.drawBackground(forGlyphRange: range, at: CGPoint(x: margin, y: margin))
            layout.drawGlyphs(forGlyphRange: range, at: CGPoint(x: margin, y: margin))
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    // MARK: Audio and video

    private static func export(_ src: URL, to target: Target, quality: Quality, dst: URL) async throws {
        let preset = target == .m4a ? AVAssetExportPresetAppleM4A : quality.videoPreset
        guard let session = AVAssetExportSession(asset: AVURLAsset(url: src), presetName: preset) else { throw Failure.unsupported }
        let type: AVFileType = target == .m4a ? .m4a : (target == .mov ? .mov : .mp4)
        do { try await session.export(to: dst, as: type) }
        catch { throw Failure.failed(error.localizedDescription) }
    }

    /// 16-bit PCM, read and written in chunks.
    private static func writeWAV(_ src: URL, to dst: URL) throws {
        let input = try AVAudioFile(forReading: src)
        let format = input.processingFormat
        let output = try AVAudioFile(forWriting: dst, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ], commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else { throw Failure.unsupported }
        while input.framePosition < input.length {
            try input.read(into: buffer)
            if buffer.frameLength == 0 { break }
            try output.write(from: buffer)
        }
    }
}
