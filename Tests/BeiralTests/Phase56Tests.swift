import AppKit
import CryptoKit
import Testing
@testable import Beiral

private func textItem(_ text: String, date: Date = Date(), _ change: (inout ClipItem) -> Void = { _ in }) -> ClipItem {
    var item = ClipPasteboard.item(.text(text), app: nil, appName: nil, date: date)
    change(&item)
    return item
}

private func rules(limit: Int = 100, maxBytes: Int = 0, maxAge: TimeInterval? = nil) -> ClipImportRules {
    ClipImportRules(limit: limit, maxImages: 1000, maxAge: maxAge, imageMaxAge: nil, maxBytes: maxBytes)
}

/// Small fake solid-color PNG.
private func png(_ side: Int = 8, gray: CGFloat = 0.5) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    for x in 0..<side { for y in 0..<side { rep.setColor(NSColor(deviceWhite: gray, alpha: 1), atX: x, y: y) } }
    return rep.representation(using: .png, properties: [:])!
}

@Suite struct PinboardTests {
    @Test func legacyCategoryBecomesAPinboardWithoutLoss() throws {
        let board = UUID(), item = UUID()
        // The index as saved by 0.55.
        let old = """
        {"categories":[{"id":"\(board.uuidString)","name":"Trabalho"}],
         "items":[{"id":"\(item.uuidString)","kind":"text","text":"oi","paths":[],"width":0,"height":0,"digest":"d",
                   "date":0,"copies":2,"favorite":false,"category":"\(board.uuidString)"}]}
        """
        let library = try JSONDecoder().decode(ClipLibrary.self, from: Data(old.utf8))
        #expect(library.pinboards.map(\.name) == ["Trabalho"])
        #expect(library.items[0].pinboards == [board])
        #expect(library.items[0].category == nil && library.items[0].pinned && library.items[0].copies == 2)
        // Writes back under the previous name, without the old field.
        let again = try JSONEncoder().encode(library)
        let json = String(decoding: again, as: UTF8.self)
        #expect(json.contains("\"categories\"") && !json.contains("\"category\""))
        #expect(try JSONDecoder().decode(ClipLibrary.self, from: again) == library)
        // Without a chosen color, always uses the same one.
        #expect(ClipPinboard.palette.map(\.hex).contains(library.pinboards[0].hex))
    }

    @Test func itemCanBelongToMultiplePinboards() {
        var library = ClipLibrary()
        let a = library.addPinboard("A")!, b = library.addPinboard("B")!
        #expect(a.color != b.color)
        library.insert(textItem("x"))
        let id = library.items[0].id
        library.pin(id, to: a.id, true)
        library.pin(id, to: b.id, true)
        library.pin(id, to: b.id, true)
        #expect(library.items[0].pinboards == [a.id, b.id])
        #expect(ClipFilter(pinboard: b.id).apply(library.items, pinboards: library.pinboards).count == 1)
        #expect(ClipFilter(query: "pinboard:b").apply(library.items, pinboards: library.pinboards).count == 1)
        #expect(ClipFilter(query: "categoria:a").apply(library.items, pinboards: library.pinboards).count == 1)
        library.clearHistory()
        #expect(library.items.count == 1)
        library.removePinboard(a.id)
        #expect(library.items[0].pinboards == [b.id])
        library.removePinboard(b.id)
        #expect(!library.items[0].pinned && library.items[0].boards == nil)
    }

    @Test func nameIsSearchableAndSurvivesRepeatedCopies() {
        var library = ClipLibrary()
        library.insert(textItem("abc123"))
        let id = library.items[0].id
        library.rename(id, to: "  Senha do Wi-Fi  ")
        #expect(library.items[0].title == "Senha do Wi-Fi")
        #expect(ClipFilter(query: "wi-fi").apply(library.items).count == 1)
        library.insert(textItem("outro"))
        library.insert(textItem("abc123"))
        #expect(library.items[0].id == id && library.items[0].title == "Senha do Wi-Fi")
        library.rename(id, to: "  ")
        #expect(library.items[0].title == nil)
    }

    @Test func editingReplacesTextAndDependentData() {
        var library = ClipLibrary()
        library.insert(textItem("um texto") { $0.richFile = "a.formato"; $0.bytes = 10 })
        let id = library.items[0].id
        library.setText(id, "https://exemplo.com/a")
        #expect(library.items[0].kind == .link && library.items[0].richFile == nil && library.items[0].bytes == nil)
        #expect(library.items[0].digest == ClipPasteboard.digest(.text("https://exemplo.com/a")))
        library.setText(id, "#ff8800")
        #expect(library.items[0].kind == .color)
    }
}

@MainActor
@Suite struct ClipHistoryOrganizeTests {
    let dir = TempDir()
    let suite = testSuiteName()

    private func history(persist: Bool = false) -> (ClipboardHistory, NSPasteboard) {
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: Pref.clipboardHistory)
        defaults.set(true, forKey: Pref.clipboardCapture)
        defaults.set(persist, forKey: Pref.clipboardPersist)
        defaults.set(100, forKey: Pref.clipboardLimit)
        defaults.set(true, forKey: Pref.clipboardOCR)
        let board = NSPasteboard(name: .init("beiral-teste-\(UUID().uuidString)"))
        let history = ClipboardHistory(pasteboard: board,
                                       archive: ClipArchive(dir: dir.url.appendingPathComponent("Clipboard"), keys: MemoryKeys()),
                                       defaults: defaults)
        if persist { history.sync() }
        return (history, board)
    }

    @Test func creatingAndEditingLeaveTheClipboardUntouched() {
        let (history, board) = history()
        let before = board.changeCount
        let made = history.addText("lista de compras")!
        #expect(made.appName == "Beiral" && history.entries.count == 1)
        #expect(history.addText("   ") == nil)
        #expect(history.edit(made.id, text: "lista nova"))
        #expect(history.entries[0].text == "lista nova" && history.entries[0].id == made.id)
        #expect(!history.edit(made.id, text: " "))
        #expect(!history.edit(UUID(), text: "x"))
        let secret = history.addText("4111 1111 1111 1111")!
        #expect(!secret.isEditable && !history.edit(secret.id, text: "outra coisa"))
        #expect(board.changeCount == before)
    }

    @Test func createdSensitiveTextRemainsHiddenIndefinitely() {
        let (history, _) = history()
        let made = history.addText("4111 1111 1111 1111")!
        #expect(made.sensitiveKind == .card && made.expiresAt == nil)
        // Overwriting ordinary text with sensitive data also hides it.
        let plain = history.addText("nada demais")!
        #expect(history.edit(plain.id, text: "5555 5555 5555 4444"))
        #expect(history.entries.first { $0.id == plain.id }?.sensitiveKind == .card)
    }

    @Test func shortcutsDoNotExposeSensitiveItems() {
        let (history, _) = history()
        history.addText("4111 1111 1111 1111")
        history.addText("receita de bolo")
        ClipItemStore.history = { history }
        defer { ClipItemStore.history = { .shared } }
        #expect(ClipItemStore.recent(limit: 10).map(\.text) == ["receita de bolo"])
        #expect(ClipItemStore.search("4111", limit: 10).isEmpty)
        let hidden = history.entries.first { $0.sensitive != nil }!
        #expect(ClipItemStore.item(hidden.id.uuidString) == nil)
        #expect(ClipItemStore.search("bolo", limit: 10).count == 1)
        UserDefaults(suiteName: suite)!.set(false, forKey: Pref.clipboardHistory)
        #expect(ClipItemStore.visible.isEmpty)
    }

    // MARK: - Backup

    @Test func exportAndImportPreserveEverything() async throws {
        let (source, sourceBoard) = history()
        let board = source.addPinboard("Receitas")!
        let text = source.addText("bolo de fubá")!
        source.pin([text], to: board.id, true)
        source.rename(text, to: "Bolo")
        sourceBoard.clearContents()
        source.sync()
        sourceBoard.declareTypes([.string, .rtf], owner: nil)
        sourceBoard.setString("negrito", forType: .string)
        sourceBoard.setData(Data("{\\rtf1 negrito}".utf8), forType: .rtf)
        source.poll(frontmost: (nil, nil))
        sourceBoard.declareTypes([.png], owner: nil)
        sourceBoard.setData(png(), forType: .png)
        source.poll(frontmost: (nil, nil))
        await source.conversion?.value
        source.addText("4111 1111 1111 1111")

        let zip = dir.url.appendingPathComponent("b.zip")
        let done = try await source.exportBackup(to: zip, includeSensitive: false)
        #expect(done.items == 3 && done.skippedSensitive == 1)
        #expect((try FileManager.default.attributesOfItem(atPath: zip.path))[.posixPermissions] as? Int == 0o600)

        let (target, _) = history(persist: true)
        let summary = try await target.importBackup(zip)
        #expect(summary.added == 3 && summary.failed == 0 && summary.outsideLimits == 0)
        #expect(target.library.pinboards.map(\.name) == ["Receitas"])
        let bundle = target.entries.first { $0.text == "bolo de fubá" }!
        #expect(bundle.title == "Bolo" && bundle.pinboards == [target.library.pinboards[0].id] && bundle.id == text.id)
        let rich = target.entries.first { $0.text == "negrito" }!
        #expect(target.rich(rich)?.rtf == Data("{\\rtf1 negrito}".utf8))
        let image = target.entries.first { $0.kind == .image }!
        #expect(image.width == 8 && target.pngData(image) != nil)
        // Again: no duplicates.
        let again = try await target.importBackup(zip)
        #expect(again.added == 0 && again.alreadyPresent == 3 && target.entries.count == 3)
    }

    @Test func existingFileIsReplaced() throws {
        let new = dir.write("novo.zip", "novo"), old = dir.write("destino.zip", "velho")
        try ClipBackup.move(new, to: old)
        #expect(try String(contentsOf: old, encoding: .utf8) == "novo")
        #expect(!FileManager.default.fileExists(atPath: new.path))
    }

    @Test func importRequiresDiskSaving() async {
        let (target, _) = history()
        await #expect(throws: ClipBackupError.needsDisk) { try await target.importBackup(dir.url.appendingPathComponent("x.zip")) }
    }

    /// A manually assembled .zip in the import format.
    private func pranchetaZip(items: String, attachments: [String: Data] = [:], setUp: (URL) throws -> Void = { _ in }) throws -> URL {
        let root = dir.url.appendingPathComponent("\(UUID().uuidString)/Prancheta Backup", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("anexos"), withIntermediateDirectories: true)
        for (name, data) in attachments { try data.write(to: root.appendingPathComponent("anexos/\(name)")) }
        try setUp(root)
        let manifest = """
        {"format":"prancheta-backup","version":1,"exportedAt":"2026-12-20T10:00:00.000Z",
         "pinboards":[{"id":"p0","name":"Links úteis","colorHex":"#32D74B","createdAt":"2026-12-01T10:00:00Z"}],
         "items":[\(items)]}
        """
        try Data(manifest.utf8).write(to: root.appendingPathComponent("manifest.json"))
        let zip = dir.url.appendingPathComponent("\(UUID().uuidString).zip")
        try ClipBackup.ditto(["-c", "-k", "--sequesterRsrc", "--keepParent", root.path, zip.path])
        return zip
    }

    private func entry(_ kind: String, _ text: String, _ extra: String = "") -> String {
        """
        {"uuid":"\(UUID().uuidString)","kind":"\(kind)","text":"\(text)","createdAt":"2026-12-20T10:00:00.123Z",
         "isFavorite":false,"pinboardIDs":[]\(extra)}
        """
    }

    @Test func pranchetaDataIsImported() async throws {
        let link = entry("link", "https://exemplo.com/a", ",\"linkTitle\":\"Exemplo\"").replacingOccurrences(of: "\"pinboardIDs\":[]", with: "\"pinboardIDs\":[\"p0\"]")
        let zip = try pranchetaZip(items: [link, entry("file", "/tmp/a.txt\\n/tmp/b.txt"), entry("image", "", ",\"imageFile\":\"anexos/i\",\"ocrText\":\"nota\"")].joined(separator: ","),
                                   attachments: ["i": png()])
        let (target, _) = history(persist: true)
        let summary = try await target.importBackup(zip)
        #expect(summary.added == 3 && summary.failed == 0)
        #expect(target.library.pinboards[0].name == "Links úteis" && target.library.pinboards[0].hex == "#32D74B")
        #expect(target.entries.first { $0.kind == .link }?.linkTitle == "Exemplo")
        #expect(target.entries.first { $0.kind == .file }?.paths == ["/tmp/a.txt", "/tmp/b.txt"])
        #expect(target.entries.first { $0.kind == .image }?.ocr == "nota")
    }

    @Test func tamperedManifestCannotReadOutsideFiles() async throws {
        let secret = dir.write("segredo", "conteúdo de fora")
        let zip = try pranchetaZip(items: [entry("image", "", ",\"imageFile\":\"anexos/../../segredo\""),
                                           entry("text", "ok", ",\"rtfFile\":\"anexos/link\"")].joined(separator: ",")) { root in
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("anexos/link"), withDestinationURL: secret)
        }
        let (target, _) = history(persist: true)
        let summary = try await target.importBackup(zip)
        #expect(summary.added == 1 && summary.failed == 1)
        #expect(target.entries[0].text == "ok" && target.entries[0].richFile == nil)
    }

    @Test func nonBackupFileIsRejected() async throws {
        let (target, _) = history(persist: true)
        let junk = dir.write("x.zip", "não é zip")
        await #expect(throws: (any Error).self) { try await target.importBackup(junk) }
        #expect(!target.importing && target.entries.isEmpty)
    }
}

@Suite struct ClipImportPlanTests {
    @Test func importedDataNeverRemovesExistingItems() {
        var library = ClipLibrary()
        for i in 0..<3 { library.insert(textItem("meu \(i)", date: Date().addingTimeInterval(Double(i - 100)))) }
        // Newer than my items: without the safeguard, they would push mine out.
        let incoming = (0..<5).map { textItem("deles \($0)", date: Date().addingTimeInterval(Double($0))) }
        let result = library.merge(incoming, pinboards: [], rules: rules(limit: 4))
        #expect(result.added.count == 1 && result.outside.count == 4)
        #expect(library.items.count == 4 && library.items.filter { $0.text.hasPrefix("meu") }.count == 3)
        #expect(library.items[0].text == "deles 4")
    }

    @Test func favoritesAndPinboardItemsExceedTheLimit() {
        var library = ClipLibrary()
        library.insert(textItem("meu"))
        let board = ClipPinboard(name: "P")
        let result = library.merge([textItem("fav") { $0.favorite = true }, textItem("preso") { $0.boards = [board.id] }],
                                   pinboards: [board], rules: rules(limit: 1, maxAge: 1))
        #expect(result.added.count == 2 && result.outside.isEmpty)
    }

    @Test func ageAndSpaceLimitsExcludeItems() {
        var library = ClipLibrary()
        library.insert(textItem("meu") { $0.bytes = 900 })
        let old = textItem("velho", date: Date().addingTimeInterval(-1000))
        let big = textItem("grande") { $0.bytes = 200 }
        let result = library.merge([old, big], pinboards: [], rules: rules(maxBytes: 1000, maxAge: 100))
        #expect(result.added.isEmpty && result.outside.count == 2 && !result.unlimitSpace)
        // A pinned item exceeding the space limit is imported; the cap is disabled instead of deleting mine.
        let pinned = textItem("fixado") { $0.bytes = 200; $0.favorite = true }
        let second = library.merge([pinned], pinboards: [], rules: rules(maxBytes: 1000))
        #expect(second.added.count == 1 && second.unlimitSpace)
    }

    @Test func sameNamePinboardsAreUnified() {
        var library = ClipLibrary()
        let mine = library.addPinboard("Trabalho")!
        library.insert(textItem("x"))
        let theirs = ClipPinboard(name: "trabalho")
        let result = library.merge([textItem("x") { $0.boards = [theirs.id]; $0.title = "X" }], pinboards: [theirs], rules: rules())
        #expect(result.alreadyPresent == 1 && library.pinboards.count == 1)
        #expect(library.items[0].pinboards == [mine.id] && library.items[0].title == "X")
    }
}

@MainActor
@Suite struct TrayIntakeTests {
    let dir = TempDir()

    private func board() -> NSPasteboard { NSPasteboard(name: .init("beiral-teste-\(UUID().uuidString)")) }

    @Test func textAndLinksBecomeShelfItems() async {
        let tray = TrayStore(directory: dir.url, trash: { _ in nil })
        let text = board()
        text.clearContents()
        text.setString("anotação solta", forType: .string)
        await withCheckedContinuation { done in
            #expect(TrayIntake.add(from: text, to: tray) { _ in done.resume() })
        }
        #expect(await TrayIntake.add(text: "https://exemplo.com", to: tray))
        #expect(tray.items.map(\.name).sorted() == ["anotação solta.txt", "exemplo.com.webloc"])
    }

    @Test func hiddenAndEmptyItemsAreExcluded() {
        let tray = TrayStore(directory: dir.url, trash: { _ in nil })
        let secret = board()
        secret.declareTypes([.string, .init("org.nspasteboard.ConcealedType")], owner: nil)
        secret.setString("senha", forType: .string)
        #expect(!TrayIntake.add(from: secret, to: tray))
        let empty = board()
        empty.clearContents()
        #expect(!TrayIntake.add(from: empty, to: tray))
        #expect(tray.items.isEmpty)
    }
}

@MainActor
@Suite struct ClipShareTests {
    @Test func textsAreGroupedAndFilesAreSentIndividually() {
        let dir = TempDir()
        let file = dir.write("a.txt", "x")
        let link = textItem("https://exemplo.com")
        let paths = ClipPasteboard.item(.files([file.path, dir.path("sumiu")]), app: nil, appName: nil)
        #expect(ClipShare.objects([link]).first is NSURL)
        let all = ClipShare.objects([link, textItem("oi"), paths])
        #expect(all.count == 2)
        #expect(all[0] as? String == "https://exemplo.com\noi")
        #expect((all[1] as? URL)?.lastPathComponent == "a.txt")
    }
}
