import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Beiral

@MainActor @Suite struct PocketShapeTests {
    let dir = TempDir()

    @Test func textDescribesBasketContents() {
        #expect(PocketText.label(for: ["/a/x.png"]) == "1 image")
        #expect(PocketText.label(for: ["/a/x.png", "/a/y.jpg"]) == "2 images")
        #expect(PocketText.label(for: ["/a/x.webloc"]) == "1 link")
        #expect(PocketText.label(for: ["/a/x.mp4", "/a/y.mov"]) == "2 videos")
        #expect(PocketText.label(for: ["/a/x.zip", "/a/y.txt"]) == "2 files")
        #expect(PocketText.label(for: ["/a/x.png", "/a/y.zip"]) == "2 items")
    }

    @Test func folderSizeIsIncluded() {
        let a = dir.write("a.txt", "12345")
        dir.write("pasta/b.txt", "123")
        #expect(PocketText.bytes(of: [a.path, dir.path("pasta"), dir.path("sumiu")]) == 8)
    }

    @Test func otherSizesOpenCenteredInTheSquare() {
        let anchor = CGPoint(x: 400, y: 600)
        let square = PocketController.frame(anchor: anchor, size: PocketMode.compact.size)
        #expect(square == CGRect(x: 400, y: 380, width: 196, height: 220))
        for mode in [PocketMode.expanded, .convert(PocketConversion(paths: []))] {
            let f = PocketController.frame(anchor: anchor, size: mode.size)
            #expect(f.midX == square.midX && f.maxY == square.maxY)
        }
    }

    @Test func imageButtonsFollowCardOrder() {
        let png = [URL(fileURLWithPath: "/a/x.png")]
        let found = FileConverter.choices(for: png, find: { URL(fileURLWithPath: "/bin/\($0)") })
        #expect(found.map(\.target) == [.jpeg, .heic, .webp, .tiff, .pdf])
        #expect(found.allSatisfy { $0.missing == nil })
        let without = FileConverter.choices(for: png, find: { _ in nil })
        #expect(without.first { $0.target == .webp }?.missing != nil)
        #expect(FileConverter.choices(for: [URL(fileURLWithPath: "/a/x.zip")]).isEmpty)
    }

    @Test func savingCopiesTemporaryFilesAndLeavesTheRest() throws {
        let store = PocketStore(directory: dir.url.appendingPathComponent("Pockets"))
        let id = store.create(at: .zero)
        let a = dir.write("a.png", "x").standardizedFileURL
        #expect(store.keep(a, in: id, isTemporary: { _ in false }) == a)
        let copy = try #require(store.keep(a, in: id, isTemporary: { _ in true }))
        #expect(copy.deletingLastPathComponent().path == store.folder(of: id).standardizedFileURL.path)
        // Staging for conversion does not put the file in the Basket.
        #expect(store[id]?.paths.isEmpty == true)
    }

    @Test func conversionOnlyCopyIsRemovedAndListedItemsRemain() throws {
        let store = PocketStore(directory: dir.url.appendingPathComponent("Pockets"))
        let id = store.create(at: .zero)
        let outside = dir.write("fora.txt", "x").standardizedFileURL
        let listed = try #require(store.keep(dir.write("a.txt", "x"), in: id, isTemporary: { _ in true }))
        store.add([listed], to: id)
        let hidden = try #require(store.keep(dir.write("b.txt", "x"), in: id, isTemporary: { _ in true }))
        store.discard([outside.path, listed.path, hidden.path], in: id)
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(FileManager.default.fileExists(atPath: listed.path))
        #expect(!FileManager.default.fileExists(atPath: hidden.path))
    }

    @Test func unsavedFolderIsRemovedOnOpen() throws {
        let pockets = dir.url.appendingPathComponent("Pockets")
        let store = PocketStore(directory: pockets)
        let kept = store.create(at: .zero)
        store.add([dir.write("a.txt", "x")], to: kept, isTemporary: { _ in true })
        // Empty, like the folder of an abandoned conversion card.
        let orphan = pockets.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)
        let other = pockets.appendingPathComponent("nao-e-pocket")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        PocketStore(directory: pockets).sweep()
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
        #expect(FileManager.default.fileExists(atPath: store.folder(of: kept).path))
    }

    @Test func basketConversionOutputsToATemporaryFolder() async throws {
        let png = dir.url.appendingPathComponent("foto.png")
        let ctx = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let dest = try #require(CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
        #expect(CGImageDestinationFinalize(dest))
        let made: [URL] = await withCheckedContinuation { done in
            ConversionCenter.shared.convert([png], to: .jpeg) { urls, _ in done.resume(returning: urls) }
        }
        let out = try #require(made.first)
        #expect(out.lastPathComponent == "foto.jpg")
        // In the Basket it gets its own copy because it is in a temporary folder.
        #expect(PocketStore.isTemporary(out))
        try? FileManager.default.removeItem(at: out.deletingLastPathComponent())
    }
}
