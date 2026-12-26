import AppKit
import Carbon.HIToolbox
import Testing
@testable import Beiral

/// Sem `register`: o domínio de registro vale para o processo inteiro e mudaria o que os outros testes leem.
private func freshDefaults() -> UserDefaults { UserDefaults(suiteName: testSuiteName())! }

private func url(_ text: String) -> URL { URL(string: text)! }

@Suite struct Phase62URLTests {
    @Test func namesFromHereAndFromPrintou() {
        #expect(URLCommand(url("meunotch://area")) == .capture(.area))
        #expect(URLCommand(url("meunotch://captureArea")) == .capture(.area))
        #expect(URLCommand(url("meunotch://recordScreen")) == .capture(.record))
        #expect(URLCommand(url("meunotch://openCaptureHistory")) == .capture(.history))
        #expect(URLCommand(url("meunotch://pinClipboard")) == .capture(.pinClipboard))
        #expect(URLCommand(url("meunotch://closeAllPins")) == .closePins)
        #expect(URLCommand(url("meunotch://captureAreaCopy")) == .captureArea(AfterCapture(copy: true)))
        #expect(URLCommand(url("MEUNOTCH:settings")) == .settings)
        #expect(URLCommand(url("BEIRAL:settings")) == .settings)
        for action in CaptureAction.allCases {
            #expect(URLCommand(url("meunotch://\(action.rawValue)")) != nil)
        }
    }

    @Test func trayCommands() {
        #expect(URLCommand(url("meunotch://toggle")) == .toggleTray)
        #expect(URLCommand(url("meunotch://add?text=Oi%20a%C3%AD")) == .addText("Oi aí"))
        #expect(URLCommand(url("meunotch://add?url=https://exemplo.com")) == .addLink(url("https://exemplo.com")))
        #expect(URLCommand(url("meunotch://add?path=/p/a&path=/p/b"), exists: { $0.path == "/p/b" })
                == .addFiles([URL(fileURLWithPath: "/p/b")]))
    }

    @Test func refusesSensitivePaths() {
        let home = URL(fileURLWithPath: "/Users/alguem")
        for path in ["/", "/Users", "/Users/alguem", "/Library", "/Volumes/Disco", "/Users/alguem/.ssh",
                     "/Users/alguem/.ssh/id_ed25519", "/Users/alguem/Library/Keychains", "/Users/alguem/Documents/.env",
                     "/Users/alguem/Documents/.."] {
            #expect(!URLCommand.accepts(URL(fileURLWithPath: path), home: home), "\(path)")
        }
        for path in ["/Users/alguem/Documents/contrato.pdf", "/Users/alguem/Pictures", "/Volumes/Disco/foto.png"] {
            #expect(URLCommand.accepts(URL(fileURLWithPath: path), home: home), "\(path)")
        }
    }

    @Test func rejectsTheRest() {
        #expect(URLCommand(url("printou://captureArea")) == nil)
        #expect(URLCommand(url("meunotch://apagarTudo")) == nil)
        #expect(URLCommand(url("meunotch://add")) == nil)
        #expect(URLCommand(url("meunotch://add?url=file:///etc/passwd")) == nil)
        #expect(URLCommand(url("meunotch://add?path=/nao/existe"), exists: { _ in false }) == nil)
    }

    @MainActor @Test func offFromTheFactory() {
        #expect(Preferences.factory[Pref.urlAPI] as? Bool == false)
    }
}

/// Um macOS de mentira: guarda o dicionário na memória.
private final class FakeHotKeys: @unchecked Sendable {
    var all: [String: Any]
    var accepts = true
    init(_ all: [String: Any] = [:]) { self.all = all }
    var store: SystemHotKeyStore {
        SystemHotKeyStore(read: { self.all }, write: { new in
            if self.accepts { self.all = new }
            return self.accepts
        })
    }
    func enabled(_ id: String) -> Bool? { (all[id] as? [String: Any])?["enabled"] as? Bool }
}

@MainActor
@Suite struct Phase62SystemShortcutTests {
    @Test func adoptAndGiveBack() {
        // ⇧⌘4 já desligado por quem usa, e um atalho de copiar que não é para tocar.
        let mac = FakeHotKeys(["30": ["enabled": false, "value": ["parameters": [52, 21, 1_179_648], "type": "standard"]],
                               "31": ["enabled": true]])
        let d = freshDefaults()
        d.set("", forKey: ShortcutAction.shotAllInOne.prefKey)
        d.set(false, forKey: Pref.captureShortcuts)
        #expect(SystemShortcuts.adopt(d, system: mac.store))
        #expect(SystemShortcuts.isAdopted(d))
        #expect(mac.enabled("28") == false && mac.enabled("30") == false && mac.enabled("184") == false)
        #expect(mac.enabled("31") == true)
        #expect(ShortcutAction.shotFullscreen.current(d) == KeyShortcut(code: kVK_ANSI_3, modifiers: shiftKey | cmdKey))
        #expect(ShortcutAction.shotArea.current(d) == KeyShortcut(code: kVK_ANSI_4, modifiers: shiftKey | cmdKey))
        #expect(ShortcutAction.shotAllInOne.current(d) == KeyShortcut(code: kVK_ANSI_5, modifiers: shiftKey | cmdKey))
        #expect(d.bool(forKey: Pref.captureShortcuts))
        // Pedir de novo não sobrescreve a volta.
        #expect(!SystemShortcuts.adopt(d, system: mac.store))

        #expect(SystemShortcuts.giveBack(d, system: mac.store))
        #expect(!SystemShortcuts.isAdopted(d))
        #expect(mac.enabled("28") == true && mac.enabled("30") == false && mac.enabled("184") == true)
        #expect(ShortcutAction.shotArea.current(d) == ShortcutAction.shotArea.standard)
        #expect(ShortcutAction.shotAllInOne.current(d) == nil)
        #expect(!d.bool(forKey: Pref.captureShortcuts))
    }

    @Test func refusedWriteChangesNothing() {
        let mac = FakeHotKeys()
        mac.accepts = false
        let d = freshDefaults()
        #expect(!SystemShortcuts.adopt(d, system: mac.store))
        #expect(!SystemShortcuts.isAdopted(d))
        #expect(ShortcutAction.shotArea.current(d) == ShortcutAction.shotArea.standard)
    }

    @Test func keepsWhatWasChangedAfterwards() {
        let mac = FakeHotKeys()
        let d = freshDefaults()
        #expect(SystemShortcuts.adopt(d, system: mac.store))
        let chosen = KeyShortcut(code: kVK_ANSI_A, modifiers: controlKey | optionKey)
        d.set(chosen.stored, forKey: ShortcutAction.shotArea.prefKey)
        #expect(SystemShortcuts.giveBack(d, system: mac.store))
        #expect(ShortcutAction.shotArea.current(d) == chosen)
    }
}

@Suite struct Phase62HistoryTests {
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return c
    }()

    private func entry(_ name: String, day: Int) -> CaptureHistory.Entry {
        CaptureHistory.Entry(url: URL(fileURLWithPath: "/tmp/\(name)"),
                             date: calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: 12))!,
                             temporary: false)
    }

    @Test func searchByNameDateAndKind() {
        let all = [entry("Relatório.png", day: 24), entry("Demo.mp4", day: 23), entry("Laço.gif", day: 2)]
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 20))!
        func names(_ query: String, _ filter: CaptureHistory.Filter = .all) -> [String] {
            CaptureHistory.filtered(all, query: query, filter: filter, now: now, calendar: calendar,
                                    region: Locale(identifier: "pt_BR")).map(\.url.lastPathComponent)
        }
        #expect(names("") == ["Relatório.png", "Demo.mp4", "Laço.gif"])
        #expect(names("relatorio") == ["Relatório.png"])
        #expect(names("ontem") == ["Demo.mp4"])
        #expect(names("hoje png") == ["Relatório.png"])
        #expect(names("02/12") == ["Laço.gif"])
        #expect(names("December", .video) == ["Demo.mp4"])
        #expect(names("", .image) == ["Relatório.png"])
        #expect(names("nada") == [])
    }

    @MainActor @Test func clearKeepsSavedFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("phase62-\(UUID().uuidString)")
        let temporary = root.appendingPathComponent("temporaria")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let saved = root.appendingPathComponent("salva.png"), loose = temporary.appendingPathComponent("solta.png")
        try Data([1]).write(to: saved)
        try Data([1]).write(to: loose)
        let d = freshDefaults()
        CaptureRecents.add(saved, d)
        CaptureRecents.add(loose, d)
        let entries = CaptureHistory.entries(CaptureRecents.list(d), temporaryFolder: temporary)
        #expect(entries.map(\.temporary) == [true, false])
        CaptureHistory.clear(d, temporaryFolder: temporary)
        #expect(CaptureRecents.list(d).isEmpty)
        #expect(FileManager.default.fileExists(atPath: saved.path))
        #expect(!FileManager.default.fileExists(atPath: loose.path))
    }
}

@Suite struct Phase62PinTests {
    @Test func fitsInTheScreenWithoutGrowing() {
        let screen = CGSize(width: 1000, height: 800)
        #expect(PinWindow.fittedSize(pixels: CGSize(width: 400, height: 200), scale: 2, in: screen) == CGSize(width: 200, height: 100))
        #expect(PinWindow.fittedSize(pixels: CGSize(width: 4000, height: 1000), scale: 2, in: screen) == CGSize(width: 600, height: 150))
        #expect(PinWindow.fittedSize(pixels: CGSize(width: 10, height: 10), scale: 2, in: screen) == CGSize(width: 24, height: 24))
    }

    @Test func pinNeedsAFileAndAPermission() {
        #expect(AfterCapture(copy: true, pin: true).needsFile)
        #expect(CaptureAction.pinArea.needsPermission && !CaptureAction.pinArea.isShot)
        #expect(!CaptureAction.pinImage.needsPermission && !CaptureAction.history.needsPermission)
    }
}
