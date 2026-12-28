import AppKit
import CryptoKit
import Testing
@testable import Beiral

private let marker = "MARCA-conhecida-7391"

/// All files in a folder containing the marker in plaintext.
private func plaintext(_ dir: URL, _ needle: String = marker) -> [String] {
    let files = (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
    return files.filter { (try? Data(contentsOf: $0))?.range(of: Data(needle.utf8)) != nil }.map(\.lastPathComponent)
}

private func library(_ texts: String...) -> ClipLibrary {
    var lib = ClipLibrary()
    for t in texts { lib.insert(ClipPasteboard.item(.text(t), app: "com.exemplo.editor", appName: "Editor")) }
    return lib
}

private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

/// Writes history in the old plaintext format.
private func writePlain(_ lib: ClipLibrary, in dir: URL, images: [String: Data] = [:]) throws {
    try FileManager.default.createDirectory(at: dir.appendingPathComponent("imagens"), withIntermediateDirectories: true)
    try JSONEncoder().encode(lib).write(to: dir.appendingPathComponent("historico.json"))
    for (name, data) in images { try data.write(to: dir.appendingPathComponent("imagens/\(name)")) }
}

@Suite struct ClipSealedArchiveTests {
    private let tmp = TempDir()
    private let keys = MemoryKeys()
    private var dir: URL { tmp.url.appendingPathComponent("Clipboard") }
    private var archive: ClipArchive { ClipArchive(dir: dir, keys: keys) }

    @Test func noPlaintextRemainsOnDisk() throws {
        let archive = archive
        _ = try archive.open()
        #expect(archive.save(library(marker)))
        #expect(archive.saveImage(Data(marker.utf8), as: "a.png"))
        #expect(plaintext(tmp.url).isEmpty)
        #expect(archive.image("a.png") == Data(marker.utf8))
        #expect(try self.archive.open().items.map(\.text) == [marker])
        #expect(keys.added == 1)
    }

    @Test func legacyDataMigratesBeforeDeletion() throws {
        var old = library("comum", marker)
        old.addPinboard("Trabalho")
        try writePlain(old, in: dir, images: ["i.png": Data(marker.utf8)])
        try Data(marker.utf8).write(to: dir.appendingPathComponent("historico.json.tmp"))
        try Data("lixo \(marker)".utf8).write(to: dir.appendingPathComponent("historico.corrompido.json"))
        let archive = archive
        let got = try archive.open()
        #expect(got.items.map(\.text) == [marker, "comum"])
        #expect(got.pinboards.map(\.name) == ["Trabalho"])
        #expect(archive.image("i.png") == Data(marker.utf8))
        #expect(!exists(dir.appendingPathComponent("historico.json")))
        #expect(!exists(dir.appendingPathComponent("imagens")))
        #expect(plaintext(tmp.url).isEmpty)
    }

    @Test func failedMigrationPreservesLegacyData() throws {
        try writePlain(library(marker), in: dir, images: ["i.png": Data("x".utf8)])
        keys.key = SymmetricKey(size: .bits256)
        // A folder in place of the new file causes the write to fail.
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("imagens-cifradas/i.png/dentro"), withIntermediateDirectories: true)
        #expect(throws: ClipArchive.Problem.writeFailed) { try archive.open() }
        #expect(exists(dir.appendingPathComponent("historico.json")))
        #expect(exists(dir.appendingPathComponent("imagens/i.png")))
    }

    @Test func unreadableLegacyDataIsEncryptedAndPreserved() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{quebrado \(marker)".utf8).write(to: dir.appendingPathComponent("historico.json"))
        #expect(try archive.open() == ClipLibrary())
        #expect(plaintext(tmp.url).isEmpty)
        let kept = try Data(contentsOf: dir.appendingPathComponent("historico.ilegivel.cifrado"))
        #expect(ClipSealer.open(kept, key: keys.key!) == Data("{quebrado \(marker)".utf8))
    }

    @Test func imagesFromAnUnreadableIndexRemain() throws {
        try writePlain(library("a"), in: dir, images: ["i.png": Data([1])])
        try Data("{truncado".utf8).write(to: dir.appendingPathComponent("historico.json"))
        let archive = archive
        _ = try archive.open()
        archive.sweep(keeping: [])
        #expect(archive.image("i.png") == Data([1]))
        archive.removeBackups()
        archive.sweep(keeping: [])
        #expect(archive.image("i.png") == nil)
    }

    @Test func missingOrReplacedKeyChangesNothing() throws {
        let first = archive
        _ = try first.open()
        first.save(library(marker))
        first.saveImage(Data([1]), as: "a.png")
        let before = try Data(contentsOf: dir.appendingPathComponent("historico.cifrado"))
        let right = keys.key

        keys.key = nil
        let locked = archive
        #expect(throws: ClipArchive.Problem.keyMissing) { try locked.open() }
        #expect(keys.added == 1)   // no new key written over it
        #expect(!locked.save(library("outro")))
        #expect(!locked.saveImage(Data([2]), as: "b.png"))
        locked.sweep(keeping: [])
        locked.removeBackups()

        keys.key = SymmetricKey(size: .bits256)
        #expect(throws: ClipArchive.Problem.keyWrong) { try archive.open() }
        keys.readStatus = -128
        #expect(throws: ClipArchive.Problem.keyUnavailable(-128)) { try archive.open() }

        keys.readStatus = nil
        keys.key = right
        #expect(try Data(contentsOf: dir.appendingPathComponent("historico.cifrado")) == before)
        #expect(exists(dir.appendingPathComponent("imagens-cifradas/a.png")))
        #expect(try archive.open().items.map(\.text) == [marker])
    }

    @Test func corruptedDataGetsABackup() throws {
        let first = archive
        _ = try first.open()
        first.save(library("antes"))
        let index = dir.appendingPathComponent("historico.cifrado")
        let key = keys.key!
        try ClipSealer.seal(Data("não é json".utf8), key: key)!.write(to: index)
        #expect(try archive.open() == ClipLibrary())
        #expect(exists(dir.appendingPathComponent("historico.corrompido.cifrado")))
    }

    @Test func testAccountNeverUsesTheHistoryAccount() {
        #expect(KeychainKeyStore.account(for: [:]) == "chave")
        #expect(KeychainKeyStore.account(for: ["BEIRAL_DATA_DIR": "/tmp/x"]) == "chave")
        #expect(KeychainKeyStore.account(for: ["BEIRAL_DEBUG": "1", "BEIRAL_DATA_DIR": "/tmp/x"]).hasPrefix("chave-teste-"))
    }
}

@Suite @MainActor final class ClipPrivacyTests {
    private let tmp = TempDir()
    private let pasteboard = NSPasteboard.withUniqueName()
    private let suite = testSuiteName()
    private let keys = MemoryKeys()
    private let defaults: UserDefaults
    private var dir: URL { tmp.url.appendingPathComponent("Clipboard") }
    private lazy var history = make()

    init() {
        defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: Pref.clipboardHistory)
        defaults.set(true, forKey: Pref.clipboardCapture)
    }

    deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }

    private func make() -> ClipboardHistory {
        ClipboardHistory(pasteboard: pasteboard, archive: ClipArchive(dir: dir, keys: keys), defaults: defaults)
    }

    private func copy(_ text: String, in history: ClipboardHistory) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        history.poll(frontmost: ("com.exemplo.editor", "Editor"))
    }

    @Test func copiedContentIsStoredOnlyEncrypted() throws {
        defaults.set(true, forKey: Pref.clipboardPersist)
        history.start()
        copy(marker, in: history)
        DelayedSaver.shared.flush()
        #expect(history.entries.map(\.text) == [marker])
        #expect(exists(dir.appendingPathComponent("historico.cifrado")))
        #expect(plaintext(tmp.url).isEmpty)
    }

    @Test func missingKeyKeepsDataInMemoryAndSavedDataUnchanged() throws {
        defaults.set(true, forKey: Pref.clipboardPersist)
        let first = ClipArchive(dir: dir, keys: keys)
        _ = try first.open()
        first.save(library("guardado"))
        let index = dir.appendingPathComponent("historico.cifrado")
        let before = try Data(contentsOf: index)
        keys.key = nil
        history.start()
        #expect(history.locked == .keyMissing)
        copy("novo", in: history)
        history.clearAll()
        copy("outro", in: history)
        DelayedSaver.shared.flush()
        #expect(history.entries.map(\.text) == ["outro"])
        #expect(try Data(contentsOf: index) == before)

        var trashed: [String] = []
        history.trash = { trashed.append($0.lastPathComponent); try FileManager.default.removeItem(at: $0) }
        history.startOver()
        DelayedSaver.shared.flush()
        #expect(trashed == ["historico.cifrado"])
        #expect(history.locked == nil)
        #expect(try ClipArchive(dir: dir, keys: keys).open().items.map(\.text) == ["outro"])
    }

    @Test func sensitiveContentFollowsTheSetting() {
        history.sync()
        copy("529.982.247-25", in: history)
        let cpf = history.entries[0]
        #expect(cpf.sensitiveKind == .cpf && cpf.shownText == "•••.•••.•••-25")
        #expect(cpf.expiresAt.map { abs($0.timeIntervalSinceNow - 300) < 5 } == true)
        #expect(ClipFilter(query: "529").apply(history.entries).isEmpty)
        #expect(ClipFilter(query: "cpf").apply(history.entries).count == 1)

        defaults.set(SensitiveAction.mask.rawValue, forKey: Pref.clipboardSensitiveAction)
        copy("4111 1111 1111 1111", in: history)
        #expect(history.entries[0].sensitiveKind == .card && history.entries[0].expiresAt == nil)

        defaults.set(SensitiveAction.skip.rawValue, forKey: Pref.clipboardSensitiveAction)
        copy("Segredo#2026xy", in: history)
        #expect(history.entries.count == 2)
        defaults.set(false, forKey: Pref.clipboardDetectPasswords)
        copy("Segredo#2026xy", in: history)
        #expect(history.entries[0].sensitive == nil)
        defaults.set(false, forKey: Pref.clipboardSensitive)
        copy("11.222.333/0001-81", in: history)
        #expect(history.entries[0].sensitive == nil)
    }

    @Test func disablingWhileLockedMovesToTrash() throws {
        defaults.set(true, forKey: Pref.clipboardPersist)
        let first = ClipArchive(dir: dir, keys: keys)
        _ = try first.open()
        first.save(library("guardado"))
        keys.readStatus = -128
        history.start()
        var trashed: [String] = []
        let kept = tmp.url.appendingPathComponent("lixeira")
        history.trash = { trashed.append($0.lastPathComponent); try FileManager.default.moveItem(at: $0, to: kept) }
        // Key access denied: starting over would not help and changes nothing.
        history.startOver()
        #expect(trashed.isEmpty)
        defaults.set(false, forKey: Pref.clipboardPersist)
        history.sync()
        #expect(trashed == ["Clipboard"])
        #expect(exists(kept.appendingPathComponent("historico.cifrado")))
    }

    @Test func passwordRemainsHiddenIndefinitely() {
        history.sync()
        copy("iPhone15Pro", in: history)
        #expect(history.entries[0].sensitiveKind == .password && history.entries[0].expiresAt == nil)
    }

    @Test func expirationDeletesEverythingExceptPinnedItems() {
        var lib = library("a", "b")
        lib.items[0].expiresAt = Date(timeIntervalSinceNow: -1)
        lib.items[1].expiresAt = Date(timeIntervalSinceNow: -1)
        lib.update(lib.items[1].id) { $0.favorite = true }
        #expect(lib.items[1].expiresAt == nil)
        lib.prune(limit: 0, maxImages: 8, maxAge: nil)
        #expect(lib.items.map(\.text) == ["a"])
    }

    @Test func timerErasesOnTime() async throws {
        defaults.set(1, forKey: Pref.clipboardSensitiveSeconds)
        history.sync()
        copy("529.982.247-25", in: history)
        #expect(history.entries.count == 1)
        let due = try #require(history.entries.first?.expiresAt)
        #expect(abs(due.timeIntervalSinceNow - 1) < 1)
        // The timer fires after 1 s, but the main thread it needs is shared with the whole suite: wait for it, up to 15 s.
        for _ in 0..<150 where !history.entries.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        #expect(history.entries.isEmpty)
    }

    @Test func contentSavedBeforeDetectionGetsAPermanentMask() throws {
        try writePlain(library("529.982.247-25"), in: dir)
        let got = try ClipArchive(dir: dir, keys: keys).open()
        #expect(got.items[0].sensitiveKind == .cpf && got.items[0].expiresAt == nil)
    }

    @Test func linkIsCleaned() {
        history.sync()
        copy("https://loja.com/p?id=7&utm_source=x", in: history)
        #expect(history.entries[0].text == "https://loja.com/p?id=7&utm_source=x")
        #expect(history.copyCleanLink(history.entries[0]))
        #expect(pasteboard.string(forType: .string) == "https://loja.com/p?id=7")
        history.poll(frontmost: ("com.exemplo.editor", "Editor"))
        #expect(history.entries.count == 1)

        defaults.set(true, forKey: Pref.clipboardCleanLinks)
        copy("https://site.com/?fbclid=abc", in: history)
        #expect(history.entries[0].text == "https://site.com/")
        #expect(pasteboard.string(forType: .string) == "https://site.com/")
        // Text that is not just a link stays as received.
        copy("veja https://site.com/?fbclid=abc", in: history)
        #expect(pasteboard.string(forType: .string) == "veja https://site.com/?fbclid=abc")
    }

    @Test func legacyHistoryDecodesWithoutNewFields() throws {
        let json = #"{"items":[{"id":"8E1F2C3A-0000-4000-8000-000000000001","kind":"text","text":"x","paths":[],"width":0,"height":0,"digest":"d","date":0,"copies":1,"favorite":false}],"categories":[]}"#
        let lib = try JSONDecoder().decode(ClipLibrary.self, from: Data(json.utf8))
        #expect(lib.items[0].sensitive == nil && lib.items[0].expiresAt == nil)
    }
}

@Suite struct SensitiveDetectorTests {
    @Test(arguments: [
        ("DistpXGg3CTQ#1", SensitiveKind.password), ("qONMNqz1", .password),
        ("11.222.333/0001-81", .cnpj), ("12.ABC.345/01DE-35", .cnpj), ("52998224725", .cpf),
        ("4111 1111 1111 1111", .card), ("5555-5555-5555-4444", .card),
        ("sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789", .apiKey), ("ghp_abcdefghijklmnopqrstuvwxyz0123456789AB", .apiKey),
        ("AKIAIOSFODNN7EXAMPLE", .apiKey), ("Authorization: Bearer abcdefghijklmnopqrstuvwxyz123456", .apiKey),
        ("aB3dE5fG7hJ9kL1mN3pQ5rS7tU9vW1xY3zA5", .apiKey),
        ("segue a chave: sk-proj-abcdefghijklmnopqrstuvwxyz123 valeu", .apiKey),
    ]) func sensitiveContentIsRecognized(_ text: String, _ kind: SensitiveKind) {
        #expect(SensitiveDetector.detect(text) == kind)
    }

    @Test(arguments: [
        "João 4:46–54", "distribuidor.acesso\u{40}teste.com.", "Prancheta.xcodeproj", "com.lucasruon.Prancheta", "R$1.234,56",
        "12/10/2026", "111.111.111-11", "529.982.247-26", "11.222.333/0001-82", "4111 1111 1111 1112",
        "3f2a9c1e8b7d6a5f4e3d2c1b0a9f8e7d6c5b4a39", "550e8400-e29b-41d4-a716-446655440000",
        "https://www.apple.com/br/macbook-air/", "/Users/alguem/Developer/Prancheta", "useState",
        String(repeating: "texto longo com CPF 529.982.247-25 no meio. ", count: 10),
    ]) func ignoredItemsAreSkipped(_ text: String) {
        #expect(SensitiveDetector.detect(text) == nil)
    }
}

@Suite struct LinkCleanerTests {
    @Test(arguments: [
        ("https://loja.com/produto?utm_source=insta&utm_medium=bio", "https://loja.com/produto"),
        ("https://loja.com/busca?q=tenis&utm_source=google&cor=azul", "https://loja.com/busca?q=tenis&cor=azul"),
        ("https://site.com/p?id=7&UTM_Source=x#secao", "https://site.com/p?id=7#secao"),
        ("https://youtu.be/dQw4w9WgXcQ?si=AbC123", "https://youtu.be/dQw4w9WgXcQ"),
        ("https://l.facebook.com/l.php?u=https%3A%2F%2Floja.com%2Fpromo%3Futm_source%3Dfb&h=AT0", "https://loja.com/promo"),
        ("https://www.google.com/url?q=https://site.com/artigo&sa=D", "https://site.com/artigo"),
    ]) func contentIsCleaned(_ input: String, _ expected: String) {
        #expect(LinkCleaner.clean(input) == expected)
    }

    @Test(arguments: [
        "https://site.com/p?id=7&ref=menu", "https://www.amazon.com.br/dp/B0?tag=afiliado-20",
        "https://site.com/p?si=1", "https://site.com/sem-parametros", "texto qualquer",
    ]) func existingContentIsUntouched(_ input: String) {
        #expect(LinkCleaner.clean(input) == nil)
    }
}

/// The real Keychain, with a test account deleted at the end.
@Suite struct KeychainKeyStoreTests {
    @Test func savedDataCanBeReadBack() {
        let store = KeychainKeyStore(account: "chave-teste-swift-\(UUID().uuidString)")
        defer { store.delete() }
        guard case .notFound = store.read() else { Issue.record("a conta nova já existia"); return }
        let key = SymmetricKey(size: .bits256)
        #expect(store.add(key) == errSecSuccess)
        guard case .found(let read) = store.read() else { Issue.record("não leu"); return }
        #expect(ClipSealer.keyID(read) == ClipSealer.keyID(key))
    }
}
