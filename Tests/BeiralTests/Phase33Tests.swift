import Foundation
import ImageIO
import Testing
@testable import Beiral

@MainActor @Suite struct PocketStoreTests {
    let dir = TempDir()
    private var pockets: URL { dir.url.appendingPathComponent("Pockets") }

    private func file(_ name: String) throws -> URL {
        let url = dir.url.appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        return url.standardizedFileURL
    }

    @Test func twoBasketsReturnAfterReopening() throws {
        let a = try file("a.txt"), b = try file("b.txt")
        let store = PocketStore(directory: pockets)
        let one = store.create(at: CGPoint(x: 10, y: 20)), two = store.create(at: .zero)
        store.add([a], to: one, isTemporary: { _ in false })
        store.add([b, b], to: two, isTemporary: { _ in false })
        store.setMinimized(true, two)
        // An empty one is not written to disk.
        _ = store.create(at: .zero)
        let again = PocketStore(directory: pockets)
        #expect(again.pockets.map(\.paths) == [[a.path], [b.path]])
        #expect(again.minimized.map(\.id) == [two])
        #expect(again[one]?.x == 10)
    }

    @Test func closingLeavesOriginalsUntouched() throws {
        let a = try file("a.txt")
        let store = PocketStore(directory: pockets)
        let id = store.create(at: .zero)
        store.add([a], to: id, isTemporary: { _ in false })
        store.close(id)
        #expect(FileManager.default.fileExists(atPath: a.path))
        #expect(store.pockets.isEmpty)
        #expect(PocketStore(directory: pockets).pockets.isEmpty)
    }

    @Test func temporaryFileIsCopiedAndRemovedItemLeavesTheList() throws {
        let a = try file("foto.png"), b = try file("b.txt")
        let store = PocketStore(directory: pockets)
        let id = store.create(at: .zero)
        store.add([a], to: id, isTemporary: { _ in true })
        store.add([b], to: id, isTemporary: { _ in false })
        let copy = try #require(store[id]?.urls.first)
        #expect(copy.deletingLastPathComponent().path == store.folder(of: id).standardizedFileURL.path)
        try FileManager.default.removeItem(at: a)
        store.prune()
        #expect(store[id]?.paths.count == 2)   // copying continues
        try FileManager.default.removeItem(at: b)
        store.prune()
        #expect(store[id]?.paths == [copy.path])
        // Disconnected drive: even the folder is missing, so the item remains.
        store.add([URL(fileURLWithPath: "/Volumes/nao-existe-beiral/x.txt")], to: id, isTemporary: { _ in false })
        store.prune()
        #expect(store[id]?.paths.count == 2)
    }

    @Test func contentFromAnotherBasketGetsACopy() throws {
        let store = PocketStore(directory: pockets)
        let a = store.create(at: .zero), b = store.create(at: .zero)
        store.add([try file("foto.png")], to: a, isTemporary: { _ in true })
        store.add(try #require(store[a]?.urls), to: b, isTemporary: { _ in false })
        let copy = try #require(store[b]?.urls.first)
        #expect(copy.path.hasPrefix(store.folder(of: b).standardizedFileURL.path))
        store.close(a)
        #expect(FileManager.default.fileExists(atPath: copy.path))
    }

    @Test func temporaryContentIsIdentified() {
        #expect(PocketStore.isTemporary(URL(fileURLWithPath: "/var/folders/ab/xy/T/TemporaryItems/NSIRD/Captura.png")))
        #expect(!PocketStore.isTemporary(URL(fileURLWithPath: "/Users/x/Documents/a.png")))
    }
}

@Suite struct PocketGestureTests {
    private func points(_ xs: [CGFloat]) -> [(x: CGFloat, t: TimeInterval)] { xs.map { ($0, 0) } }

    @Test func sensitivityIsApplied() {
        let soft = points([0, 30, 0, 30, 0, 30, 0, 30])
        #expect(PocketController.isShake(soft, sensitivity: .high))
        #expect(!PocketController.isShake(soft, sensitivity: .normal))
        let three = points([0, 40, 80, 40, 0, 40, 80, 40, 0, 40, 80])   // four wide reversals
        #expect(PocketController.isShake(three, sensitivity: .low))
        #expect(!PocketController.isShake(points([0, 60, 0, 60, 0, 30, 0]), sensitivity: .low))
    }

    @Test func newBasketDoesNotOverlapAnother() {
        let a = CGPoint(x: 100, y: 500)
        #expect(PocketController.beside(a, taken: []) == a)
        #expect(PocketController.beside(a, taken: [a]) == CGPoint(x: 306, y: 500))
        #expect(PocketController.beside(a, taken: [CGPoint(x: 306, y: 500), a]) == CGPoint(x: 512, y: 500))
        #expect(PocketController.beside(a, taken: [CGPoint(x: 900, y: 500)]) == a)
        // At the screen's right edge, the next one goes to the left.
        let edge = CGPoint(x: 1100, y: 500)
        #expect(PocketController.beside(edge, taken: [edge], within: 0...1440) == CGPoint(x: 894, y: 500))
    }

    @Test func windowFromADisconnectedMonitorReturnsOnscreen() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        #expect(PocketController.clamp(CGPoint(x: 3000, y: -500), size: CGSize(width: 330, height: 176), screens: [screen])
            == CGPoint(x: 1102, y: 8))
    }
}

@Suite struct TrayDropTests {
    let dir = TempDir()

    @Test func linkBecomesAWebShortcut() throws {
        let url = try #require(TrayDrop.write(text: " https://example.com/a?b=1 \n", into: dir.url))
        #expect(url.lastPathComponent == "example.com.webloc")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: String]
        #expect(plist == ["URL": "https://example.com/a?b=1"])
    }

    @Test func textBecomesTxtWithoutOverwriting() throws {
        let a = try #require(TrayDrop.write(text: "Lista/de: compras\nleite", into: dir.url))
        let b = try #require(TrayDrop.write(text: "Lista/de: compras\npão", into: dir.url))
        #expect(a.lastPathComponent == "Lista-de- compras.txt")
        #expect(b.lastPathComponent == "Lista-de- compras 2.txt")
        #expect(try String(contentsOf: a, encoding: .utf8) == "Lista/de: compras\nleite")
        #expect(TrayDrop.write(text: "  \n ", into: dir.url) == nil)
    }

    @Test func namesAndLinksAreParsed() {
        #expect(TrayDrop.fileName("...oculto", fallback: "Texto") == "oculto")
        #expect(TrayDrop.fileName(nil, fallback: "Texto") == "Texto")
        #expect(TrayDrop.fileName(String(repeating: "a", count: 90), fallback: "x").count == 48)
        #expect(TrayDrop.webLink(in: "veja https://example.com") == nil)
        #expect(TrayDrop.webLink(in: "file:///etc/hosts") == nil)
    }
}

@Suite struct ArchiveTests {
    let dir = TempDir()

    private func file(_ name: String, _ text: String = "x") throws -> URL {
        let url = dir.url.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func renamingPreservesExtensionAndAvoidsOverwriting() throws {
        let a = try file("a.txt", "um")
        _ = try file("b.txt", "dois")
        #expect(throws: Archive.RenameError.taken) { try Archive.rename(a, to: "b") }
        for bad in ["", "  ", ".oculto", "x/y", "x:y"] {
            #expect(throws: Archive.RenameError.invalid) { try Archive.rename(a, to: bad) }
        }
        let c = try Archive.rename(a, to: "c")
        #expect(c.lastPathComponent == "c.txt")
        let upper = try Archive.rename(c, to: "C.txt")
        #expect(upper.lastPathComponent == "C.txt")
        #expect(try String(contentsOf: upper, encoding: .utf8) == "um")
        #expect(try String(contentsOf: dir.url.appendingPathComponent("b.txt"), encoding: .utf8) == "dois")
    }

    @Test func dotInNameDoesNotChangeExtension() throws {
        let pdf = try file("relatorio.pdf")
        let dotted = try Archive.rename(pdf, to: "Relatório v1.2")
        #expect(dotted.lastPathComponent == "Relatório v1.2.pdf")
        #expect(try Archive.rename(dotted, to: "nota.txt").lastPathComponent == "nota.txt")
    }

    @Test func singleAndMultipleItemsCanBeZipped() async throws {
        let a = try file("a.txt", "um"), b = try file("b.txt", "dois")
        let out = dir.url.appendingPathComponent("saida")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let one = try await Archive.zip([a], into: out)
        let many = try await Archive.zip([a, b], into: out)
        let again = try await Archive.zip([a, b], into: out)
        #expect([one, many, again].map(\.lastPathComponent) == ["a.zip", "Files.zip", "Files 2.zip"])
        let open = dir.url.appendingPathComponent("aberto")
        try await Tools.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", many.path, open.path], failure: "abrir")
        #expect(try FileManager.default.contentsOfDirectory(atPath: open.path).sorted() == ["a.txt", "b.txt"])
    }
}

@Suite struct ExternalFormatTests {
    private func urls(_ names: String...) -> [URL] { names.map { URL(fileURLWithPath: "/x/\($0)") } }
    private let all: (String) -> URL? = { URL(fileURLWithPath: "/bin/\($0)") }
    private let none: (String) -> URL? = { _ in nil }

    @Test func webpAndGIFRequireTheTool() {
        #expect(FileConverter.external(for: urls("a.png", "b.heic"), find: all) == [.init(target: .webp)])
        #expect(FileConverter.external(for: urls("a.mov"), find: all) == [.init(target: .gif)])
        #expect(FileConverter.external(for: urls("a.webp"), find: all).isEmpty)
        #expect(FileConverter.external(for: urls("a.png", "b.mov"), find: all).isEmpty)
        #expect(FileConverter.external(for: [], find: all).isEmpty)
        #expect(FileConverter.external(for: urls("a.gif"), find: none)
            == [.init(target: .webp, missing: "install gif2webp (brew install webp)")])
        #expect(FileConverter.external(for: urls("a.mp4"), find: none)
            == [.init(target: .gif, missing: "install ffmpeg (brew install ffmpeg)")])
    }

    @Test(.enabled(if: Tools.find("cwebp") != nil)) func imageConvertsToWebP() async throws {
        let dir = TempDir()
        let src = dir.url.appendingPathComponent("foto.png")
        let ctx = try #require(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let dest = try #require(CGImageDestinationCreateWithURL(src as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
        #expect(CGImageDestinationFinalize(dest))
        let out = try await FileConverter.convert(src, to: .webp)
        #expect(out.map(\.lastPathComponent) == ["foto.webp"])
        #expect(try Data(contentsOf: out[0]).prefix(4) == Data("RIFF".utf8))
    }
}

@Suite struct AnimationConversionTests {
    let dir = TempDir()

    @Test(.enabled(if: Tools.find("ffmpeg") != nil && Tools.find("gif2webp") != nil)) func videoConvertsToGIFThenWebP() async throws {
        let video = dir.url.appendingPathComponent("clipe.mp4")
        try await Tools.run(try #require(Tools.find("ffmpeg")),
                            ["-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=160x90:rate=10", "-t", "1", "-pix_fmt", "yuv420p", video.path],
                            failure: "clipe")
        let gif = try await FileConverter.convert(video, to: .gif)[0]
        #expect(try Data(contentsOf: gif).prefix(3) == Data("GIF".utf8))
        let webp = try await FileConverter.convert(gif, to: .webp)[0]
        // Remains animated.
        #expect(try Data(contentsOf: webp).range(of: Data("ANIM".utf8)) != nil)
    }
}

@Suite struct TrayActivityTests {
    @Test @MainActor func shelfShortcutAndConversionWork() {
        let one = TrayShortcut.activity(["/a"]), four = TrayShortcut.activity(["/a", "/b", "/c", "/d"])
        #expect(one.detail == "1 file" && four.detail == "4 files")
        #expect(one != four)
        // Changing one of the first three redraws; the fifth changes nothing.
        #expect(TrayShortcut.activity(["/a", "/b"]) != TrayShortcut.activity(["/a", "/x"]))
        let d = UserDefaults(suiteName: testSuiteName())!
        #expect(LiveActivity.Kind.conversion.isAllowed(master: false, d))
        #expect(!LiveActivity.Kind.trayFiles.isAllowed(master: false, d))
        d.set(true, forKey: Pref.trayBeside)
        #expect(LiveActivity.Kind.trayFiles.isAllowed(master: false, d))
    }
}
