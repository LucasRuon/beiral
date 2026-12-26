import CryptoKit
import Security
import Foundation
import Testing
@testable import Beiral

/// Renaming copies all data from the old app without moving or overwriting anything.
@MainActor @Suite struct Phase65Tests {
    private final class Box {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("beiral-65-\(UUID().uuidString)", isDirectory: true)
        let oldDomain = "beiral.teste.antigo.\(UUID().uuidString)"
        let newDomain = "beiral.teste.novo.\(UUID().uuidString)"
        lazy var defaults = UserDefaults(suiteName: newDomain)!
        init() { try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        deinit {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: oldDomain)
            UserDefaults.standard.removePersistentDomain(forName: newDomain)
        }
        func url(_ path: String) -> URL { root.appendingPathComponent(path) }
        func write(_ path: String, _ text: String) {
            try? FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try? text.write(to: url(path), atomically: true, encoding: .utf8)
        }
        func read(_ path: String) -> String? { try? String(contentsOf: url(path), encoding: .utf8) }
        var rename: Rename {
            Rename(support: .init(old: url("as/MeuNotch"), new: url("as/Beiral")),
                   caches: .init(old: url("cache/MeuNotch"), new: url("cache/Beiral")),
                   pictures: .init(old: url("fotos/MeuNotch"), new: url("fotos/Beiral")),
                   oldDomain: oldDomain, defaults: defaults)
        }
    }

    @Test func dataPreferencesAndPathsAreCopiedWithoutChangingLegacyData() throws {
        let box = Box()
        box.write("as/MeuNotch/notes.json", "[\"nota\"]")
        box.write("as/MeuNotch/Tray/a.txt", "arquivo")
        TrayOrigin.text.mark(box.url("as/MeuNotch/Tray/a.txt"))
        box.write("fotos/MeuNotch/foto.png", "png")
        let pocket = box.url("as/MeuNotch/Pockets/p/x.txt").path
        box.write("as/MeuNotch/Pockets/pockets.json", #"[{"paths":["\#(pocket)","/fora/y.txt"]}]"#)
        let shot = box.url("fotos/MeuNotch/foto.png").path
        UserDefaults.standard.setPersistentDomain([Pref.captureRecent: [shot, "/fora/z.png"], "openDelay": 0.5], forName: box.oldDomain)

        let rename = box.rename
        #expect(rename.isPending)
        try rename.migrate()

        #expect(box.read("as/Beiral/notes.json") == "[\"nota\"]" && box.read("as/MeuNotch/notes.json") == "[\"nota\"]")
        #expect(TrayOrigin.of(box.url("as/Beiral/Tray/a.txt")) == .text)
        #expect(box.read("fotos/Beiral/foto.png") == "png" && box.read("fotos/MeuNotch/foto.png") == "png")
        let pockets = try #require(box.read("as/Beiral/Pockets/pockets.json"))
        #expect(pockets.contains(box.url("as/Beiral/Pockets/p/x.txt").path) && pockets.contains("/fora/y.txt"))
        #expect(box.defaults.stringArray(forKey: Pref.captureRecent) == [box.url("fotos/Beiral/foto.png").path, "/fora/z.png"])
        #expect(box.defaults.double(forKey: "openDelay") == 0.5)
        #expect(box.defaults.bool(forKey: Rename.noticePending))
        #expect(!rename.isPending)
    }

    @Test func existingFilesAreNotOverwrittenAndSocketsAreSkipped() throws {
        let box = Box()
        box.write("as/MeuNotch/notes.json", "antigo")
        box.write("as/MeuNotch/Tray/velho.txt", "v")
        box.write("as/Beiral/notes.json", "novo")
        box.write("as/Beiral/Tray/novo.txt", "n")
        #expect(mkfifo(box.url("as/MeuNotch/agent.fila").path, 0o600) == 0)
        try FileManager.default.createSymbolicLink(at: box.url("as/MeuNotch/atalho"), withDestinationURL: box.url("as/MeuNotch/Tray"))
        box.defaults.set("meu", forKey: "style")
        UserDefaults.standard.setPersistentDomain(["style": "antigo"], forName: box.oldDomain)
        try box.rename.migrate()
        #expect(box.read("as/Beiral/notes.json") == "novo")
        #expect(box.read("as/Beiral/Tray/velho.txt") == "v" && box.read("as/Beiral/Tray/novo.txt") == "n")
        #expect(box.defaults.string(forKey: "style") == "meu")
    }

    @Test func chosenCaptureFolderStaysInPlace() throws {
        let box = Box()
        box.write("fotos/MeuNotch/foto.png", "png")
        UserDefaults.standard.setPersistentDomain([Pref.captureFolder: "/outra/pasta"], forName: box.oldDomain)
        try box.rename.migrate()
        #expect(!FileManager.default.fileExists(atPath: box.url("fotos/Beiral").path))
        #expect(box.defaults.string(forKey: Pref.captureFolder) == "/outra/pasta")
    }

    @Test func failedCopyIsNotMarkedComplete() throws {
        let box = Box()
        box.write("as/MeuNotch/segredo.json", "x")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: box.url("as/MeuNotch/segredo.json").path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: box.url("as/MeuNotch/segredo.json").path) }
        #expect(throws: (any Error).self) { try box.rename.migrate() }
        #expect(!box.defaults.bool(forKey: Rename.done))
    }

    /// A failed attempt (or one interrupted midway) leaves no stale data for the next attempt.
    @Test func failedAttemptRetriesWithCurrentData() throws {
        let box = Box()
        box.write("as/MeuNotch/notes.json", "semana passada")
        box.write("fotos/MeuNotch/foto.png", "png")
        box.write("as/Beiral/ja-existia.txt", "fica")
        let photo = box.url("fotos/MeuNotch/foto.png").path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: photo)
        #expect(throws: (any Error).self) { try box.rename.migrate() }
        #expect(box.read("as/Beiral/notes.json") == nil && box.read("as/Beiral/ja-existia.txt") == "fica")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: photo)
        // Left over from an interrupted shutdown: recorded but never completed.
        box.write("as/Beiral/notes.json", "sobra")
        box.defaults.set([box.url("as/Beiral/notes.json").path], forKey: Rename.journal)
        box.write("as/MeuNotch/notes.json", "hoje")
        try box.rename.migrate()
        #expect(box.read("as/Beiral/notes.json") == "hoje" && box.read("as/Beiral/ja-existia.txt") == "fica")
        #expect(box.defaults.stringArray(forKey: Rename.journal) == nil)
    }

    @Test func lockedFilesAndLongNamesAreHandled() throws {
        let box = Box()
        let long = String(repeating: "n", count: 250)
        box.write("as/MeuNotch/\(long)", "comprido")
        box.write("as/MeuNotch/travado.txt", "travado")
        var locked = box.url("as/MeuNotch/travado.txt"), copy = box.url("as/Beiral/travado.txt")
        var values = URLResourceValues()
        values.isUserImmutable = true
        try locked.setResourceValues(values)
        defer {
            values.isUserImmutable = false
            try? locked.setResourceValues(values)
            try? copy.setResourceValues(values)
        }
        try box.rename.migrate()
        #expect(box.read("as/Beiral/\(long)") == "comprido" && box.read("as/Beiral/travado.txt") == "travado")
        copy.removeAllCachedResourceValues()
        #expect(try copy.resourceValues(forKeys: [.isUserImmutableKey]).isUserImmutable == true)
    }

    @Test func legacyPathChangesOnlyAfterTheCopyExists() {
        let box = Box()
        box.write("fotos/Beiral/a.png", "a")
        let folders = [box.rename.pictures]
        #expect(Rename.relocated(box.url("fotos/MeuNotch/a.png").path, folders) == box.url("fotos/Beiral/a.png").path)
        #expect(Rename.relocated(box.url("fotos/MeuNotch/b.png").path, folders) == box.url("fotos/MeuNotch/b.png").path)
    }

    @Test func nothingIsImportedWhenEmpty() {
        #expect(!Box().rename.isPending)
    }

    @Test func testsNeverReachRealData() {
        #expect(Rename.current(environment: ["BEIRAL_DEBUG": "1", "BEIRAL_DATA_DIR": "/tmp/x"]) == nil)
        let fake = Rename.current(environment: ["BEIRAL_DEBUG": "1", "BEIRAL_DATA_DIR": "/tmp/x",
                                                "BEIRAL_LEGACY_DIR": "/tmp/y", "BEIRAL_LEGACY_DOMAIN": "teste"])
        #expect(fake?.support.old.path == "/tmp/y/support" && fake?.oldDomain == "teste")
        #expect(fake?.doneKey != Rename.done)
    }

    @Test func legacyScriptsCallTheNewScripts() throws {
        let box = Box()
        box.write("as/MeuNotch/agent-hook.sh", "#!/bin/sh\necho antigo")
        box.write("as/Beiral/agent-hook.sh", "#!/bin/sh\necho antigo")
        box.rename.forwardScripts()
        let old = try #require(box.read("as/MeuNotch/agent-hook.sh"))
        #expect(old.contains(box.url("as/Beiral/agent-hook.sh").path))
        #expect(box.read("as/Beiral/agent-hook.sh")?.contains("Application Support/Beiral/agent.sock") == true)
        // Without the new script, the hook exits successfully and returns the required JSON.
        try FileManager.default.removeItem(at: box.url("as/Beiral/agent-hook.sh"))
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [box.url("as/MeuNotch/agent-hook.sh").path, "cursor", "3", "stop"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == "{}\n")
    }

    @Test func legacyHookPathIsCountedAndUpdated() throws {
        let box = Box()
        let config = box.url("settings.json").path
        let oldScript = box.url("MeuNotch/agent-hook.sh").path, newScript = box.url("Beiral/agent-hook.sh").path
        try HookInstaller.install(.claude, config: config, script: oldScript)
        #expect(HookInstaller.isInstalled(.claude, config: config))
        #expect(HookInstaller.isOutdated(.claude, config: config, script: newScript))
        try HookInstaller.install(.claude, config: config, script: newScript)
        let text = try String(contentsOfFile: config, encoding: .utf8)
        #expect(!text.contains("MeuNotch/agent-hook.sh") && !HookInstaller.isOutdated(.claude, config: config, script: newScript))
        try HookInstaller.uninstall(.claude, config: config)
        #expect(!HookInstaller.isInstalled(.claude, config: config))
    }

    @Test func legacyStatuslineDoesNotChainToItself() throws {
        let box = Box()
        let config = box.url("settings.json").path
        box.write("settings.json", #"{"statusLine":{"type":"command","command":"minha-barra"}}"#)
        let oldScript = box.url("MeuNotch/statusline.sh").path, newScript = box.url("Beiral/statusline.sh").path
        try HookInstaller.installStatusline(config: config, script: oldScript)
        try FileManager.default.createDirectory(at: box.url("Beiral"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: box.url("MeuNotch/statusline-next"), to: box.url("Beiral/statusline-next"))
        try FileManager.default.copyItem(at: box.url("MeuNotch/statusline-original.json"), to: box.url("Beiral/statusline-original.json"))
        #expect(HookInstaller.statuslineInstalled(config: config, script: newScript))
        try HookInstaller.installStatusline(config: config, script: newScript)
        #expect(box.read("Beiral/statusline-next") == "minha-barra")
        try HookInstaller.uninstallStatusline(config: config, script: newScript)
        #expect(box.read("settings.json")?.contains("minha-barra") == true)
    }

    @Test func legacyLinksAndProjectsRemainValid() throws {
        for text in ["beiral://show", "meunotch://show"] {
            #expect(URLCommand(try #require(URL(string: text))) == .showTray)
        }
        #expect(AppDelegate.isForCapture(URL(fileURLWithPath: "/a.beiral")))
        #expect(AppDelegate.isForCapture(URL(fileURLWithPath: "/a.meunotch")))
    }

    @Test func legacyPDFMenuBecomesTheNewMenu() throws {
        let box = Box()
        for name in ["MeuNotch.app", "Beiral.app", "PDF Services"] {
            try FileManager.default.createDirectory(at: box.url(name), withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(at: box.url("PDF Services/MeuNotch"), withDestinationURL: box.url("MeuNotch.app"))
        let service = PDFService(folder: box.url("PDF Services"), app: box.url("Beiral.app"), bundleID: "com.lucasruon.Beiral")
        Rename.renamePDFService(service)
        #expect(service.state == .installed)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: box.url("PDF Services/MeuNotch").path)) == nil)
    }

    /// Test keys use a dedicated account and are deleted afterward.
    @Test func legacyKeyIsCopiedWithoutBeingDeleted() {
        let account = "chave-teste-65-\(UUID().uuidString)"
        var old = KeychainKeyStore(account: account)
        old.service = "beiral.teste.antigo"
        old.legacyService = nil
        var new = KeychainKeyStore(account: account)
        new.service = "beiral.teste.novo"
        new.legacyService = old.service
        defer { old.delete(); new.delete() }
        guard case .notFound = new.read() else { Issue.record("deveria estar vazio"); return }
        let key = SymmetricKey(size: .bits256)
        #expect(old.add(key) == errSecSuccess)
        guard case .found(let copied) = new.read(), case .found(let kept) = old.read() else { Issue.record("sem a chave"); return }
        #expect(copied == key && kept == key)
        var alone = new
        alone.legacyService = nil
        guard case .found = alone.read() else { Issue.record("não foi gravada no serviço novo"); return }
    }
}
