import AppKit
import Testing
@testable import Beiral

private func item(_ text: String, date: Date = Date()) -> ClipItem {
    ClipPasteboard.item(.text(text), app: "com.exemplo.editor", appName: "Editor", date: date)
}

@Suite struct ClipLibraryTests {
    @Test func copiedTextTypesAreRecognized() {
        #expect(ClipKind.of("https://exemplo.com/a?b=1") == .link)
        #expect(ClipKind.of("mailto:a\u{40}b.com") == .link)
        #expect(ClipKind.of("veja https://exemplo.com") == .text)
        #expect(ClipKind.of("nota: importante") == .text)
        #expect(ClipKind.of("#FF5A6A") == .color)
        #expect(ClipKind.of("#fff") == .color)
        #expect(ClipKind.of("rgb(255, 90, 106)") == .color)
        #expect(ClipKind.of("#123") == .text)   // task number
        #expect(ClipKind.of("rgb(999, 0, 0)") == .text)
        #expect(RGBA("#000000")?.isDark == true)
        #expect(RGBA("#FFFFFF80")?.a == 128.0 / 255)
    }

    @Test func recopyingMovesToFrontWithoutDuplicates() {
        var lib = ClipLibrary()
        lib.insert(item("a"))
        lib.insert(item("b"))
        let id = lib.items[1].id
        lib.update(id) { $0.favorite = true }
        lib.insert(item("a"))
        #expect(lib.items.map(\.text) == ["a", "b"])
        #expect(lib.items[0].id == id)
        #expect(lib.items[0].favorite && lib.items[0].copies == 2)
    }

    @Test func countAndAgeLimitsSparePinnedItems() {
        let now = Date()
        var lib = ClipLibrary()
        lib.insert(item("velho fixado", date: now - 90 * 86_400))
        lib.insert(item("velho", date: now - 90 * 86_400))
        for n in 1...5 { lib.insert(item("\(n)", date: now)) }
        lib.update(lib.items.last!.id) { $0.favorite = true }
        lib.prune(limit: 3, maxImages: 8, maxAge: 30 * 86_400, now: now)
        #expect(lib.items.map(\.text) == ["5", "4", "3", "velho fixado"])
        lib.prune(limit: 0, maxImages: 8, maxAge: nil, now: now)
        #expect(lib.items.count == 4)
        lib.clearHistory()
        #expect(lib.items.map(\.text) == ["velho fixado"])
    }

    @Test func categoriesAreAvailable() {
        var lib = ClipLibrary()
        let c = lib.addPinboard(" Trabalho ")!
        #expect(lib.addPinboard("trabalho")?.id == c.id)
        #expect(lib.addPinboard("  ") == nil)
        lib.insert(item("x"))
        lib.update(lib.items[0].id) { $0.pinboards = [c.id] }
        lib.clearHistory()
        #expect(lib.items.count == 1)
        lib.removePinboard(c.id)
        #expect(lib.items[0].pinboards.isEmpty && lib.pinboards.isEmpty)
    }

    @Test func filtersCombineCorrectly() {
        var lib = ClipLibrary()
        lib.insert(item("Reunião adiada"))
        lib.insert(item("https://exemplo.com"))
        lib.insert(ClipPasteboard.item(.files(["/tmp/relatorio.pdf"]), app: nil, appName: "Finder"))
        #expect(ClipFilter(query: "reuniao").apply(lib.items).count == 1)
        #expect(ClipFilter(query: "relatorio").apply(lib.items).map(\.kind) == [.file])
        #expect(ClipFilter(query: "finder").apply(lib.items).count == 1)
        #expect(ClipFilter(kind: .link).apply(lib.items).count == 1)
        #expect(ClipFilter(favorites: true).apply(lib.items).isEmpty)
    }
}

@Suite struct ClipArchiveTests {
    private func mode(_ url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0
    }

    @Test func userOnlyDataCanBeSavedAndReadBack() throws {
        let tmp = TempDir()
        let keys = MemoryKeys()
        let archive = ClipArchive(dir: tmp.url.appendingPathComponent("Clipboard"), keys: keys)
        var lib = ClipLibrary()
        lib.insert(item("segredo"))
        lib.addPinboard("A")
        _ = try archive.open()
        #expect(archive.save(lib))
        #expect(archive.save(lib))   // overwrite
        #expect(archive.saveImage(Data([1, 2, 3]), as: "a.png"))
        #expect(try archive.open().items.map(\.text) == ["segredo"])
        #expect(try archive.open().pinboards.map(\.name) == ["A"])
        #expect(mode(archive.dir) == 0o700)
        #expect(mode(archive.dir.appendingPathComponent("historico.cifrado")) == 0o600)
        #expect(mode(archive.dir.appendingPathComponent("imagens-cifradas/a.png")) == 0o600)
        archive.sweep(keeping: [])
        #expect(archive.image("a.png") == nil)
        archive.destroy()
        #expect(!FileManager.default.fileExists(atPath: archive.dir.path))
    }
}

@Suite @MainActor final class ClipCaptureTests {
    private let tmp = TempDir()
    private let pasteboard = NSPasteboard.withUniqueName()
    private let suite = testSuiteName()
    private let keys = MemoryKeys()
    private let defaults: UserDefaults
    private let history: ClipboardHistory
    private var archive: ClipArchive { ClipArchive(dir: tmp.url.appendingPathComponent("Clipboard"), keys: keys) }
    private var saved: ClipLibrary? {
        let archive = archive
        guard FileManager.default.fileExists(atPath: archive.dir.path) else { return nil }
        return try? archive.open()
    }

    init() {
        defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: Pref.clipboardHistory)
        defaults.set(true, forKey: Pref.clipboardCapture)
        defaults.set(["com.apple.Passwords"], forKey: Pref.clipboardIgnored)
        history = ClipboardHistory(pasteboard: pasteboard, archive: ClipArchive(dir: tmp.url.appendingPathComponent("Clipboard"), keys: keys),
                                   defaults: defaults)
    }

    deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }

    private func copy(_ text: String, extra: [String] = [], app: String = "com.exemplo.editor") {
        pasteboard.declareTypes([.string] + extra.map { .init($0) }, owner: nil)
        pasteboard.setString(text, forType: .string)
        history.poll(frontmost: (app, "App"))
    }

    @Test func sensitiveContentAndIgnoredAppsAreNotStored() {
        history.sync()
        copy("normal")
        copy("senha1", extra: ["org.nspasteboard.ConcealedType"])
        copy("senha2", extra: ["org.nspasteboard.TransientType"])
        copy("senha3", app: "com.apple.Passwords")
        // Switched apps just after copying: the ignored app still counts on the next poll.
        copy("de novo no editor")
        #expect(history.entries.map(\.text) == ["normal"])
        copy("agora sim")
        #expect(history.entries.map(\.text) == ["agora sim", "normal"])
    }

    @Test func copyingAppDeclaresTheContent() {
        history.sync()
        pasteboard.declareTypes([.string, .init("org.nspasteboard.source")], owner: nil)
        pasteboard.setString("x", forType: .string)
        pasteboard.setString("com.apple.Passwords", forType: .init("org.nspasteboard.source"))
        history.poll(frontmost: ("com.exemplo.editor", "App"))
        #expect(history.entries.isEmpty)
    }

    @Test func diskStorageRequiresEnabledSetting() {
        history.sync()
        copy("um")
        DelayedSaver.shared.flush()
        #expect(saved == nil)
        defaults.set(true, forKey: Pref.clipboardPersist)
        history.sync()
        DelayedSaver.shared.flush()
        #expect(saved?.items.map(\.text) == ["um"])
        // Disabling history keeps saved data; disabling "save" deletes the file.
        defaults.set(false, forKey: Pref.clipboardHistory)
        history.sync()
        #expect(history.entries.count == 1)
        defaults.set(false, forKey: Pref.clipboardPersist)
        history.sync()
        #expect(!FileManager.default.fileExists(atPath: archive.dir.path))
        #expect(history.entries.isEmpty)
    }

    @Test func imageFollowsSwitchesBetweenMemoryAndDisk() {
        history.sync()
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 3, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        pasteboard.clearContents()
        pasteboard.setData(rep.representation(using: .png, properties: [:])!, forType: .png)
        history.poll(frontmost: ("com.exemplo.editor", "App"))
        let image = history.entries.first!
        #expect(image.kind == .image && image.width == 4 && image.height == 3)
        defaults.set(true, forKey: Pref.clipboardPersist)
        history.sync()
        let onDisk = archive
        #expect((try? onDisk.open()) != nil && onDisk.image(image.imageFile!) != nil)
        defaults.set(false, forKey: Pref.clipboardPersist)
        history.sync()
        #expect(history.imageData(image) != nil)
        #expect(history.thumbnail(image) != nil)
    }

    @Test func tiffConvertsToPNGOffTheMainThread() async {
        history.sync()
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 5, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        pasteboard.clearContents()
        pasteboard.setData(rep.tiffRepresentation!, forType: .tiff)
        history.poll(frontmost: ("com.exemplo.editor", "App"))
        await history.conversion?.value
        #expect(history.entries.map { [$0.width, $0.height] } == [[5, 2]])
        // Clear during conversion: the image does not return.
        history.clearAll()
        pasteboard.clearContents()
        pasteboard.setData(rep.tiffRepresentation!, forType: .tiff)
        history.poll(frontmost: ("com.exemplo.editor", "App"))
        history.clearAll()
        await history.conversion?.value
        #expect(history.entries.isEmpty)
    }

    @Test @MainActor func selectionFollowsTheItemRatherThanItsPosition() {
        let state = ClipShelfState()
        var list = ["a", "b", "c"].map { ClipPasteboard.item(.text($0), app: nil, appName: nil) }
        state.select(1, in: list)
        list.insert(ClipPasteboard.item(.text("novo"), app: nil, appName: nil), at: 0)
        #expect(state.selection(in: list) == 2)
        list.remove(at: 2)
        #expect(state.selection(in: list) == 1)
        #expect(state.selection(in: []) == 0)
    }

    @Test func clearingDeletesTheUnreadableIndexBackup() {
        defaults.set(true, forKey: Pref.clipboardPersist)
        history.sync()
        let backup = archive.dir.appendingPathComponent("historico.corrompido.cifrado")
        try? FileManager.default.createDirectory(at: archive.dir, withIntermediateDirectories: true)
        try? Data("velho".utf8).write(to: backup)
        history.clearHistory()
        #expect(!FileManager.default.fileExists(atPath: backup.path))
    }

    @Test func copyingBackDoesNotDuplicate() {
        history.sync()
        copy("a")
        copy("b")
        #expect(history.copy(history.entries[1]))
        history.poll(frontmost: ("com.exemplo.editor", "App"))
        #expect(history.entries.map(\.text) == ["a", "b"])
        #expect(pasteboard.string(forType: .string) == "a")
    }

    @Test func filesAndMissingFilesAreHandled() {
        history.sync()
        let file = tmp.write("nota.txt", "oi")
        pasteboard.clearContents()
        pasteboard.writeObjects([file as NSURL])
        history.poll(frontmost: ("com.apple.finder", "Finder"))
        let entry = history.entries.first!
        #expect(entry.kind == .file && entry.fileNames == "nota.txt")
        try? FileManager.default.removeItem(at: file)
        pasteboard.clearContents()
        pasteboard.setString("fica", forType: .string)
        #expect(!history.copy(entry))
        #expect(pasteboard.string(forType: .string) == "fica")
    }

    @Test func textOverridesImageExceptWhenItIsTheImageAddress() {
        let png = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            .representation(using: .png, properties: [:])!
        for (text, isImage) in [("parágrafo do editor", false), ("https://exemplo.com/foto.png", true)] {
            pasteboard.declareTypes([.string, .png], owner: nil)
            pasteboard.setString(text, forType: .string)
            pasteboard.setData(png, forType: .png)
            if case .image = ClipPasteboard.read(pasteboard) { #expect(isImage) } else { #expect(!isImage) }
        }
    }

    @Test func usersWithDisabledWidgetsKeepHistoryDisabled() {
        let name = testSuiteName()
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        d.set(false, forKey: WidgetKind.clipboard.prefKey)
        Preferences.migrateClipboard(d)
        #expect(d.object(forKey: Pref.clipboardHistory) as? Bool == false)
        d.set(true, forKey: Pref.clipboardHistory)
        Preferences.migrateClipboard(d)
        #expect(d.bool(forKey: Pref.clipboardHistory))
    }
}
