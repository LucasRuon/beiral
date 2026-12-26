import AppKit
import Carbon.HIToolbox
import Testing
import UniformTypeIdentifiers
@testable import Beiral

private func png(_ side: Int = 8) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    return rep.representation(using: .png, properties: [:])!
}

private func board() -> NSPasteboard { NSPasteboard(name: .init("com.lucasruon.beiral.teste.\(UUID().uuidString)")) }

@Suite struct DragRulesTests {
    @Test func ignoredKeyOrAppDoesNotOpen() {
        func quiet(_ flags: NSEvent.ModifierFlags = [], _ apps: [String?] = ["com.a"], _ key: DragSkipKey = .function,
                   _ ignored: [String] = []) -> Bool {
            DragRules.suppressed(flags: flags, apps: apps, key: key, ignored: ignored)
        }
        #expect(!quiet())
        #expect(quiet(.function))
        #expect(quiet(.shift, ["com.a"], .shift))
        #expect(!quiet(.shift))
        #expect(!quiet(.function, ["com.a"], .none))
        #expect(quiet([], ["com.a"], .function, ["com.a"]))
        #expect(quiet([], [nil, "com.b"], .function, ["com.b"]))
        #expect(!quiet([], [nil], .function, ["com.b"]))
    }

    @Test func extraFormatIsOfferedOnlyForOtherImageFormats() throws {
        let tmp = TempDir()
        let file = tmp.url.appendingPathComponent("foto.png")
        try png().write(to: file)
        #expect(DragFormat.jpeg.applies(to: file))
        #expect(!DragFormat.png.applies(to: file))
        #expect(!DragFormat.none.applies(to: file))
        #expect(!DragFormat.jpeg.applies(to: tmp.url.appendingPathComponent("nota.txt")))
        #expect(DragFormat.jpeg.convert(file)?.prefix(2) == Data([0xFF, 0xD8]))

        let item = try #require(DragFormat.jpeg.writer(for: .file(file)) as? NSPasteboardItem)
        let pasteboard = board()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        #expect(TrayDrop.files(on: pasteboard).map(\.lastPathComponent) == ["foto.png"])
        #expect(pasteboard.data(forType: .init(UTType.jpeg.identifier))?.prefix(2) == Data([0xFF, 0xD8]))
        #expect(DragFormat.png.writer(for: .file(file)) is NSURL)
    }
}

@Suite @MainActor struct HotkeyGestureTests {
    private final class Log { var events: [String] = [] }

    private func gesture(_ log: Log) -> HotkeyGesture {
        let g = HotkeyGesture()
        g.onTap = { log.events.append("toque") }
        g.onDoubleTap = { log.events.append("duplo") }
        g.onLongPress = { log.events.append("longo") }
        return g
    }

    @Test func doubleAndLongPressesAreRecognized() {
        let log = Log()
        let g = gesture(log)
        g.press(at: 1); g.release(at: 1.05)
        g.press(at: 1.2); g.release(at: 1.25)
        g.press(at: 3); g.press(at: 3.1); g.release(at: 3.9)
        g.press(at: 5); g.release(at: 5.05)
        #expect(log.events == ["toque", "duplo", "longo", "toque"])
    }

    @Test func releasingASystemShortcutLeavesNothingPending() {
        let log = Log()
        let g = gesture(log)
        g.press(at: 1)
        g.cancel()
        g.release(at: 1.05)
        #expect(log.events.isEmpty)
    }

    @Test func historyAndPinningHaveSeparateShortcuts() {
        #expect(ShortcutAction.shotHistory.captureAction == .history)
        #expect(ShortcutAction.shotPin.captureAction == .pinImage)
        let standards = ShortcutAction.allCases.map(\.standard)
        #expect(Set(standards).count == standards.count)
        #expect(!standards.contains { KeyShortcut.reserved.contains($0) })
    }
}

@Suite struct TrayEntriesTests {
    @Test func iPhonePhotoBecomesAFile() throws {
        let tmp = TempDir()
        let pasteboard = board()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setData(NSBitmapImageRep(data: png())!.tiffRepresentation, forType: .tiff)
        let photo = try #require(TrayDrop.captured(on: pasteboard).flatMap { TrayDrop.write(captured: $0, into: tmp.url) })
        #expect(photo.lastPathComponent == "Photo.png")
        pasteboard.clearContents()
        pasteboard.setData(Data("%PDF-1.4".utf8), forType: .pdf)
        #expect(TrayDrop.captured(on: pasteboard).flatMap { TrayDrop.write(captured: $0, into: tmp.url) }?.lastPathComponent == "Scan.pdf")
        pasteboard.clearContents()
        pasteboard.setString("texto", forType: .string)
        #expect(TrayDrop.captured(on: pasteboard) == nil)
        #expect(TrayDrop.isCaptureType(.pdf) && TrayDrop.isCaptureType(.tiff) && !TrayDrop.isCaptureType(.string))
    }

    @Test func sharingProvidesFilesLinksTextAndData() throws {
        let tmp = TempDir()
        let file = NSPasteboardItem()
        file.setString(URL(fileURLWithPath: "/tmp/a.png").absoluteString, forType: .fileURL)
        let link = NSPasteboardItem()
        link.setString("https://exemplo.com/x", forType: .URL)
        link.setString("https://exemplo.com/x", forType: .string)
        let text = NSPasteboardItem()
        text.setString("um texto", forType: .string)
        let image = NSPasteboardItem()
        image.setData(png(), forType: .png)
        image.setString("Gráfico", forType: TrayShare.nameType)
        let result = TrayShare.read([file, link, text, image], into: tmp.url)
        #expect(result.files.map(\.lastPathComponent) == ["a.png"])
        #expect(result.made == 3)
        let names = try FileManager.default.contentsOfDirectory(atPath: tmp.url.path).sorted()
        #expect(names == ["Gráfico.png", "exemplo.com.webloc", "um texto.txt"])
    }

    @Test func onlyShareLinksBypassTheAPI() {
        let id = UUID()
        #expect(TrayShare.id(from: URL(string: "meunotch://share?id=\(id.uuidString)")!) == id)
        for other in ["meunotch://share", "meunotch://share?id=../x", "meunotch://add?id=\(id)", "outro://share?id=\(id)"] {
            #expect(TrayShare.id(from: URL(string: other)!) == nil, "\(other)")
        }
    }

    @Test @MainActor func interruptedCopyDoesNotBecomeAFile() throws {
        let tmp = TempDir()
        let tray = tmp.url.appendingPathComponent("Tray")
        let partial = tray.appendingPathComponent("\(TrayStore.copying)/x/video.mp4")
        try FileManager.default.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("meio".utf8).write(to: partial)
        var trashed: [String] = []
        let store = TrayStore(directory: tray) { trashed.append($0.lastPathComponent); try? FileManager.default.removeItem(at: $0); return $0 }
        #expect(store.items.isEmpty)
        #expect(trashed.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: partial.path))
        let source = tmp.url.appendingPathComponent("nota.txt")
        try Data("inteiro".utf8).write(to: source)
        let done = TrayStore.copyWhole(source, into: tray)
        #expect(done?.lastPathComponent == "nota.txt")
        #expect(!FileManager.default.fileExists(atPath: tray.appendingPathComponent(TrayStore.copying).path))
    }
}

@Suite struct ClosingReviewTests {
    @Test func savingOverALockedFilePreservesTheOriginal() throws {
        let tmp = TempDir()
        let fm = FileManager.default
        let source = tmp.url.appendingPathComponent("captura.png")
        let locked = tmp.url.appendingPathComponent("bloqueado.png")
        try Data("novo".utf8).write(to: source)
        try Data("antigo".utf8).write(to: locked)
        try fm.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: locked.path) }
        #expect(throws: (any Error).self) { try ClipBackup.move(source, to: locked) }
        #expect((try? Data(contentsOf: source)) == Data("novo".utf8))
        #expect((try? Data(contentsOf: locked)) == Data("antigo".utf8))
    }

    @Test func onlyDepartedItemsLeaveResidueToDelete() throws {
        let tmp = TempDir()
        let fm = FileManager.default
        let dead = "Beiral-backup-999999-a", mine = "Beiral-backup-\(getpid())-b", other = "outra-pasta"
        for name in [dead, mine, other] {
            try fm.createDirectory(at: tmp.url.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        ClipBackup.purge(in: tmp.url)
        #expect(Set(try fm.contentsOfDirectory(atPath: tmp.url.path)) == [mine, other])
        ClipBackup.purge(includingOwn: true, in: tmp.url)
        #expect(try fm.contentsOfDirectory(atPath: tmp.url.path) == [other])
    }

    @Test func apiHandlesCaseDifferences() {
        let home = URL(fileURLWithPath: "/Users/pessoa")
        for path in ["/users/pessoa", "/Users/Pessoa", "/Users/pessoa/library/Keychains", "/USERS", "/volumes/Disco"] {
            #expect(!URLCommand.accepts(URL(fileURLWithPath: path), home: home), "\(path)")
        }
        #expect(URLCommand.accepts(URL(fileURLWithPath: "/Users/pessoa/Documents/a.txt"), home: home))
    }

    @Test func resetDoesNotShrinkHistory() {
        for key in [Pref.clipboardSpaceMB, Pref.clipboardKeepImages, Pref.clipboardImageQuality, Pref.clipboardOCR] {
            #expect(Preferences.keptOnReset.contains(key), "\(key)")
        }
    }

    @Test func adoptedShortcutsRetainOwnershipWithPrintou() {
        let adopted = SystemShortcuts.combination(kVK_ANSI_4)
        #expect(!Rival.claims(adopted, action: .shotArea, running: [.printou], adopted: [adopted]))
        #expect(Rival.claims(adopted, action: .shotArea, running: [.printou]))
    }

    @Test func unlockingMergesSelectionsFromBothSides() {
        let a = UUID(), b = UUID()
        var saved = ClipItem(kind: .text, text: "x", digest: "d")
        saved.pinboards = [a]
        saved.title = "antigo"
        var memory = ClipItem(kind: .text, text: "x", digest: "d")
        memory.favorite = true
        memory.pinboards = [b]
        var library = ClipLibrary(items: [saved])
        library.unite(memory)
        #expect(library.items.count == 1)
        #expect(library.items[0].favorite && library.items[0].title == "antigo")
        #expect(library.items[0].pinboards == [a, b])
    }
}
