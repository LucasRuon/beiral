import AppKit
import AVFoundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import Beiral

private func writeImage(_ url: URL, width: Int, height: Int, type: UTType = .png, orientation: Int = 1) throws {
    let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), [kCGImagePropertyOrientation: orientation] as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
}

@Suite struct ConverterTests {
    let dir = TempDir()

    @Test func availableFormatsAreOffered() {
        func t(_ n: String, _ q: FileConverter.Quality = .high) -> [FileConverter.Target] {
            FileConverter.targets(for: URL(fileURLWithPath: "/x/\(n)"), quality: q)
        }
        #expect(t("a.png") == [.jpeg, .heic, .tiff, .pdf])
        #expect(t("a.JPG") == [.png, .heic, .tiff, .pdf])
        #expect(t("a.jpg", .small) == [.png, .jpeg, .heic, .tiff, .pdf])
        #expect(t("a.mov") == [.mp4, .m4a])
        #expect(t("a.mov", .medium) == [.mp4, .mov, .m4a])
        #expect(t("a.mp3") == [.m4a, .wav])
        #expect(t("a.pdf") == [.png, .jpeg, .txt])
        #expect(t("a.docx") == [.pdf, .rtf, .txt])
        #expect(t("a.txt", .small) == [.pdf, .docx, .rtf])
        // HTML and SVG are excluded.
        #expect(t("a.html").isEmpty)
        #expect(t("a.svg").isEmpty)
        #expect(t("semextensao").isEmpty)
        let urls = ["a.png", "b.pdf"].map { URL(fileURLWithPath: "/x/\($0)") }
        #expect(FileConverter.commonTargets(for: urls) == [.jpeg])
        #expect(FileConverter.canMerge(urls))
        #expect(!FileConverter.canMerge([urls[0]]))
        #expect(!FileConverter.canMerge([urls[0], URL(fileURLWithPath: "/x/c.mp3")]))
        #expect(FileConverter.commonTargets(for: []).isEmpty)
    }

    @Test func qualityReducesTheLongestSide() async throws {
        let src = dir.url.appendingPathComponent("foto.png")
        try writeImage(src, width: 3000, height: 1500)
        let out = try await FileConverter.convert(src, to: .jpeg, quality: .small)[0]
        let image = try #require(Thumbnail.image(at: out, maxPixels: 5000))
        #expect(image.size == CGSize(width: 1280, height: 640))
    }

    @Test func imagesBecomeAPDFAndReturn() async throws {
        let a = dir.url.appendingPathComponent("a.png"), b = dir.url.appendingPathComponent("b.jpg")
        try writeImage(a, width: 200, height: 100)
        try writeImage(b, width: 100, height: 200, type: .jpeg, orientation: 6)
        let pdf = try await FileConverter.merge([a, b], quality: .medium)
        #expect(pdf.lastPathComponent == "a (merged).pdf")
        let doc = try #require(PDFDocument(url: pdf))
        #expect(doc.pageCount == 2)
        // Camera orientation is applied: the "portrait" photo with orientation 6 comes out in landscape.
        #expect(doc.page(at: 1)?.bounds(for: .mediaBox).size == CGSize(width: 200, height: 100))
        let pages = try await FileConverter.convert(pdf, to: .png)
        #expect(pages.map(\.lastPathComponent) == ["a (merged) p1.png", "a (merged) p2.png"])
    }

    @Test func theLongestFileNamesStillConvertAndMerge() async throws {
        let long = dir.url.appendingPathComponent(String(repeating: "a", count: 251) + ".png")
        let other = dir.url.appendingPathComponent("b.png")
        try writeImage(other, width: 20, height: 10)
        // ImageIO itself needs room for a temporary name: write it short and rename.
        try FileManager.default.copyItem(at: other, to: long)
        for _ in 0..<2 {      // the second one is numbered
            #expect(try await FileConverter.merge([long, other]).lastPathComponent.hasPrefix("aaa"))
            #expect(try await FileConverter.convert(long, to: .jpeg).count == 1)
        }
        #expect(FileConverter.stem(of: URL(fileURLWithPath: "/x/short.name.png")) == "short.name")
    }

    @Test func joiningFollowsFilenameOrder() async throws {
        let pages = ["p10", "p2", "p1"].enumerated().map { i, name in (dir.url.appendingPathComponent("\(name).png"), 100 + i * 100) }
        for (url, width) in pages { try writeImage(url, width: width, height: 100) }
        let pdf = try await FileConverter.merge(pages.map(\.0))
        #expect(pdf.lastPathComponent == "p1 (merged).pdf")
        let doc = try #require(PDFDocument(url: pdf))
        #expect((0..<3).map { doc.page(at: $0)?.bounds(for: .mediaBox).width } == [300, 200, 100])
    }

    @Test func oversizedDocumentIsNotTruncated() throws {
        // Each page break produces a separate sheet.
        let text = NSAttributedString(string: String(repeating: "x\u{0C}", count: 5))
        let out = dir.url.appendingPathComponent("longo.pdf")
        #expect(throws: (any Error).self) { try FileConverter.textPDF(text, paper: nil, to: out, limit: 3) }
        #expect(!FileManager.default.fileExists(atPath: out.path))
        try FileConverter.textPDF(text, paper: nil, to: out, limit: 10)
        #expect(PDFDocument(url: out)?.pageCount == 5)
    }

    @Test func documentBecomesAPaginatedPDFWithText() async throws {
        let src = dir.write("notas.txt", (1...150).map { "linha \($0) com acentuação" }.joined(separator: "\n"))
        let pdf = try await FileConverter.convert(src, to: .pdf)[0]
        let doc = try #require(PDFDocument(url: pdf))
        #expect(doc.pageCount > 1)
        let text = try #require(doc.string)
        #expect(text.contains("linha 1 com acentuação") && text.contains("linha 150 com acentuação"))
        let back = try await FileConverter.convert(pdf, to: .txt, into: dir.url)[0]
        #expect(try String(contentsOf: back, encoding: .utf8).contains("linha 150"))
    }

    @Test func documentConvertsBetweenFormats() async throws {
        let src = dir.write("carta.txt", "Olá, mundo")
        let docx = try await FileConverter.convert(src, to: .docx)[0]
        let rtf = try await FileConverter.convert(docx, to: .rtf)[0]
        let txt = try await FileConverter.convert(rtf, to: .txt)[0]
        #expect(txt.lastPathComponent == "carta 2.txt")
        #expect(try String(contentsOf: txt, encoding: .utf8).trimmingCharacters(in: .newlines) == "Olá, mundo")
    }

    @Test func textlessPDFFailsWithoutResidue() async throws {
        let src = dir.url.appendingPathComponent("foto.png")
        try writeImage(src, width: 40, height: 20)
        let pdf = try await FileConverter.convert(src, to: .pdf)[0]
        await #expect(throws: (any Error).self) { try await FileConverter.convert(pdf, to: .txt) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.url.path).sorted() == ["foto.pdf", "foto.png"])
    }

    @Test func pdfThumbnailIsGenerated() async throws {
        let src = dir.write("notas.txt", "texto")
        let pdf = try await FileConverter.convert(src, to: .pdf)[0]
        #expect(Thumbnail.image(at: pdf) == nil)
        #expect(await Thumbnail.load(at: pdf) != nil)
    }

    @Test func conversionSummaryIsProvided() {
        #expect(ConversionCenter.summary(done: 1, failures: []) == "1 converted")
        #expect(ConversionCenter.summary(done: 3, failures: []) == "3 converted")
        #expect(ConversionCenter.summary(done: 0, failures: ["PDF protegido por senha"]) == "PDF protegido por senha")
        #expect(ConversionCenter.summary(done: 2, failures: ["x"]) == "2 ok, 1 failed: x")
    }

    @Test(arguments: [FileConverter.Target.jpeg, .heic])
    func imageConversionDoesNotOverwrite(_ target: FileConverter.Target) async throws {
        let src = dir.url.appendingPathComponent("foto.png")
        try writeImage(src, width: 40, height: 20)
        let a = try await FileConverter.convert(src, to: target)[0]
        let b = try await FileConverter.convert(src, to: target)[0]
        #expect(a.lastPathComponent == "foto.\(target.ext)")
        #expect(b.lastPathComponent == "foto 2.\(target.ext)")
        let s = try #require(CGImageSourceCreateWithURL(a as CFURL, nil))
        #expect(CGImageSourceGetType(s) as String? == target.utType.identifier)
        #expect(CGImageSourceCreateImageAtIndex(s, 0, nil)?.width == 40)
        #expect(FileManager.default.fileExists(atPath: src.path))
    }

    @Test func nonImageFileFails() async {
        let src = dir.write("falsa.png", "não sou uma imagem")
        await #expect(throws: (any Error).self) { try await FileConverter.convert(src, to: .jpeg) }
        #expect(!FileManager.default.fileExists(atPath: dir.path("falsa.jpg")))
    }

    @Test func audioIsConverted() async throws {
        let src = dir.url.appendingPathComponent("tom.wav")
        do {
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22050))
            buffer.frameLength = 22050
            try AVAudioFile(forWriting: src, settings: format.settings).write(from: buffer)
        }
        let out = try await FileConverter.convert(src, to: .m4a)[0]
        #expect(abs(try await AVURLAsset(url: out).load(.duration).seconds - 0.5) < 0.1)
        let wav = try await FileConverter.convert(out, to: .wav, into: dir.url)[0]
        #expect(wav.lastPathComponent == "tom 2.wav")
        #expect(abs(try await AVURLAsset(url: wav).load(.duration).seconds - 0.5) < 0.1)
    }

    @Test func thumbnailIsScaledAndCorrectlyOriented() throws {
        let src = dir.url.appendingPathComponent("grande.jpg")
        try writeImage(src, width: 3000, height: 1500, type: .jpeg, orientation: 6)
        let img = try #require(Thumbnail.image(at: src))
        #expect(img.size == CGSize(width: 80, height: 160))
        #expect(Thumbnail.image(at: dir.write("a.txt", "x")) == nil)
        #expect(Thumbnail.image(at: dir.write("a.png", "x")) == nil)
    }
}

@Suite struct VideoDownloaderTests {
    @Test(arguments: ["https://www.youtube.com/watch?v=abc", "https://youtu.be/abc", "https://youtube.com/shorts/abc",
                      "https://vimeo.com/12345", "https://x.com/u/status/1", "https://www.instagram.com/reel/abc/",
                      " https://www.tiktok.com/@u/video/1 "])
    func videoLinkIsRecognized(_ s: String) { #expect(VideoDownloader.isVideoLink(s) != nil) }

    @Test(arguments: ["https://www.youtube.com/", "https://www.youtube.com/@canal", "https://x.com/u", "https://vimeo.com/about",
                      "https://naoyoutube.com/watch?v=abc", "ftp://youtu.be/abc", "file:///etc/passwd", "--exec rm", "texto https://youtu.be/abc", ""])
    func nonVideoIsRejected(_ s: String) { #expect(VideoDownloader.isVideoLink(s) == nil) }

    @Test func ytDlpLinesAreParsed() {
        #expect(VideoDownloader.parse("PCT: 42.5%") == .progress(0.425))
        #expect(VideoDownloader.parse("PCT:N/A") == nil)
        #expect(VideoDownloader.parse("FILE:/tmp/a: b.mp4") == .file(URL(fileURLWithPath: "/tmp/a: b.mp4")))
        #expect(VideoDownloader.parse("[download] x") == nil)
    }

    @Test func onlyOldPartialsAreDeleted() throws {
        let dir = TempDir()
        dir.write("velho/a.part", "x"); dir.write("novo/a.part", "x")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 86400)], ofItemAtPath: dir.path("velho"))
        VideoDownloader.removeStalePartials(in: dir.url)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.url.path) == ["novo"])
    }
}

@Suite struct DownloadsMonitorTests {
    let dir = TempDir()

    @Test func absentDownloadIsHandled() {
        dir.write("pronto.zip", "x")
        #expect(DownloadsMonitor.scan(dir.url) == nil)
        #expect(DownloadsMonitor.scan(URL(fileURLWithPath: "/nao/existe")) == nil)
    }

    @Test func chromeShowsDownloadSize() {
        dir.write("filme.mp4.crdownload", "12345")
        #expect(DownloadsMonitor.scan(dir.url) == .init(name: "filme.mp4", bytes: 5, fraction: nil))
        // Idle for more than 20 s does not count.
        #expect(DownloadsMonitor.scan(dir.url, now: Date().addingTimeInterval(30)) == nil)
    }

    @Test func safariShowsDownloadFraction() throws {
        dir.write("app.dmg.download/x", "")
        let plist = try PropertyListSerialization.data(fromPropertyList: ["DownloadEntryProgressTotalToLoad": 200, "DownloadEntryProgressBytesSoFar": 50], format: .binary, options: 0)
        try plist.write(to: URL(fileURLWithPath: dir.path("app.dmg.download/Info.plist")))
        #expect(DownloadsMonitor.scan(dir.url) == .init(name: "app.dmg", bytes: 50, fraction: 0.25))
    }
}

@Suite struct PocketTests {
    @Test @MainActor func windowStaysOnTheCursorScreen() {
        let main = CGRect(x: 0, y: 0, width: 1800, height: 1169), side = CGRect(x: 1800, y: 0, width: 1920, height: 1080)
        let screens = [(frame: main, visible: main), (frame: side, visible: side)]
        let size = CGSize(width: 330, height: 104)
        #expect(PocketController.origin(near: CGPoint(x: 900, y: 600), size: size, screens: screens) == CGPoint(x: 735, y: 456))
        // On the other screen, aligned with its left edge rather than the main screen's.
        #expect(PocketController.origin(near: CGPoint(x: 1810, y: 600), size: size, screens: screens).x == 1808)
        // Without room below, it goes above the cursor.
        #expect(PocketController.origin(near: CGPoint(x: 900, y: 30), size: size, screens: screens).y == 70)
        // At the top edge (y == maxY), it stays on the cursor's screen.
        #expect(PocketController.origin(near: CGPoint(x: 2000, y: 1080), size: size, screens: screens).x == 1835)
        #expect(ScreenPick.index(of: CGPoint(x: 2000, y: 1080), in: [main, side]) == 1)
        #expect(ScreenPick.index(of: .zero, in: []) == nil)
    }

    @Test @MainActor func shakingIsDetected() {
        func points(_ xs: [CGFloat]) -> [(x: CGFloat, t: TimeInterval)] { xs.enumerated().map { ($1, Double($0) * 0.05) } }
        #expect(PocketController.isShake(points([0, 50, 0, 50, 0, 50, 0, 50])))
        #expect(!PocketController.isShake(points([0, 50, 100, 150, 200, 250, 300, 350])))
        #expect(!PocketController.isShake(points([0, 10, 0, 10, 0, 10, 0, 10])))
    }
}
