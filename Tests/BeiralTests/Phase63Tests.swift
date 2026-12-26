import AppKit
import Carbon.HIToolbox
import Testing
@testable import Beiral

/// Write defaults individually: `register` applies process-wide and would affect other tests.
private func prefs() -> UserDefaults {
    let d = UserDefaults(suiteName: testSuiteName())!
    for key in [Pref.workspaceShortcuts, Pref.clipboardShortcut, Pref.clipboardHistory, Pref.clipboardStackShortcut,
                Pref.pocketShortcut, Pref.captureShortcuts] { d.set(true, forKey: key) }
    for widget in WidgetKind.allCases { d.set(true, forKey: widget.prefKey) }
    return d
}

@Suite struct ModuleTests {
    @Test func allOriginalFeaturesAreEnabledByDefault() {
        let d = prefs()
        for module in AppModule.allCases { #expect(module.isOn(d)) }
        for key in [Pref.trayModule, Pref.captureModule] {
            #expect(Preferences.factory[key] as? Bool == true)
            #expect(Preferences.keptOnReset.contains(key))
        }
    }

    @Test func disabledModuleHasNoAreaOrShortcut() {
        let cases: [(AppModule, Workspace, [ShortcutAction])] = [
            (.tray, .tray, [.tray, .pocket]),
            (.capture, .capture, [.capture, .shotArea, .shotRecord, .shotDesktopIcons]),
            (.messages, .messages, [.messages]),
            (.agents, .agents, [.agents]),
        ]
        for (module, workspace, actions) in cases {
            let d = prefs()
            #expect(workspace.isAvailable(d))
            for action in actions { #expect(action.isEnabled(d), "\(action)") }
            d.set(false, forKey: module.prefKey)
            #expect(!workspace.isAvailable(d))
            for action in actions { #expect(!action.isEnabled(d), "\(action)") }
        }
        let d = prefs()
        d.set(false, forKey: Pref.clipboardHistory)
        #expect(!ShortcutAction.clipboard.isEnabled(d) && !ShortcutAction.stack.isEnabled(d))
        #expect(Workspace.nook.isAvailable(d) && Workspace.widgets.isAvailable(d))
    }

    @Test @MainActor func moduleWidgetsDisappearButKeepTheirPosition() {
        let d = prefs()
        let store = NookStore(defaults: d)
        store.add(.tray)
        store.add(.clipboard)
        let all = store.visible
        #expect(all.contains(.tray) && all.contains(.clipboard))
        d.set(false, forKey: Pref.trayModule)
        d.set(false, forKey: Pref.clipboardHistory)
        #expect(!store.visible.contains(.tray) && !store.visible.contains(.clipboard))
        #expect(!store.outside.contains(.clipboard))
        d.set(true, forKey: Pref.trayModule)
        d.set(true, forKey: Pref.clipboardHistory)
        #expect(store.visible == all)
    }

    @Test func linksIdentifyTheirModule() {
        func module(_ link: String) -> AppModule? { URLCommand(URL(string: link)!)?.module }
        #expect(module("meunotch://show") == .tray)
        #expect(module("meunotch://add?text=oi") == .tray)
        #expect(module("meunotch://captureArea") == .capture)
        #expect(module("meunotch://stopRecording") == .capture)
        #expect(module("meunotch://settings") == nil)
    }
}

@Suite struct RivalTests {
    @Test func moduleIsRecognizedByIdentifier() {
        #expect(Rival.running(in: []).isEmpty)
        #expect(Rival.running(in: ["com.apple.finder", "com.lucasruon.Prancheta", "app.printou.Printou"]) == [.prancheta, .printou])
        #expect(Rival.running(in: ["io.github.lucasruon.ledge", "io.github.lucasruon.entalhe.prototipo"]) == [.ledge, .entalhe])
    }

    @Test func openAppShortcutIsNotContested() {
        let shiftCommandV = KeyShortcut(code: kVK_ANSI_V, modifiers: shiftKey | cmdKey)
        let controlOptionSpace = KeyShortcut(code: kVK_Space, modifiers: controlKey | optionKey)
        let ours = ShortcutAction.clipboard.standard
        #expect(Rival.claims(shiftCommandV, action: .clipboard, running: [.prancheta]))
        #expect(!Rival.claims(shiftCommandV, action: .clipboard, running: [.printou, .ledge]))
        #expect(!Rival.claims(ours, action: .clipboard, running: Rival.allCases))
        #expect(Rival.claims(controlOptionSpace, action: .pocket, running: [.ledge]))
        // When a competing capture app is running, it owns every capture shortcut, including customized ones.
        #expect(Rival.claims(ours, action: .shotArea, running: [.printou]))
        #expect(!Rival.claims(ShortcutAction.shotArea.standard, action: .shotArea, running: []))
    }
}

@Suite @MainActor final class ModuleClipboardTests {
    private let tmp = TempDir()
    private let pasteboard = NSPasteboard.withUniqueName()
    private let suite = testSuiteName()
    private let defaults: UserDefaults
    private lazy var history = ClipboardHistory(pasteboard: pasteboard,
                                                archive: ClipArchive(dir: tmp.url.appendingPathComponent("Clipboard"), keys: MemoryKeys()),
                                                defaults: defaults)

    init() {
        defaults = UserDefaults(suiteName: suite)!
        for key in [Pref.clipboardHistory, Pref.clipboardCapture, Pref.clipboardPersist] { defaults.set(true, forKey: key) }
        defaults.set(100, forKey: Pref.clipboardLimit)
        defaults.set(ClipRetention.week.rawValue, forKey: Pref.clipboardKeep)
    }

    deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }

    private func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        history.poll(frontmost: ("com.exemplo.editor", "Editor"))
    }

    @Test func disabledServiceLeavesNoClockOrWatcher() {
        history.start()
        copy("texto comum de teste")
        copy("sk-proj-abcdefghijklmnopqrstuvwxyz0123456789ABCD")
        #expect(history.entries.count == 2)
        #expect(history.entries.contains { $0.expiresAt != nil })
        #expect(history.hasLiveTimers && history.watchesApps)
        history.pause(for: 3600)

        defaults.set(false, forKey: Pref.clipboardHistory)
        history.sync()
        #expect(!history.hasLiveTimers && !history.watchesApps)
        // Entries with an expiration were removed immediately; the rest remain stored.
        #expect(history.entries.map(\.text) == ["texto comum de teste"])

        defaults.set(true, forKey: Pref.clipboardHistory)
        history.unpause()
        history.sync()
        #expect(history.hasLiveTimers && history.watchesApps)
        #expect(history.entries.map(\.text) == ["texto comum de teste"])
    }
}

@Suite @MainActor struct TrayKeyboardTests {
    @Test func shelfKeysPerformTheirActions() {
        func key(_ code: Int, _ flags: NSEvent.ModifierFlags = [], _ chars: String? = nil) -> TrayKey? {
            TrayKey.from(keyCode: UInt16(code), flags: flags, characters: chars)
        }
        #expect(key(kVK_Space) == .quickLook)
        #expect(key(kVK_Return) == .open)
        #expect(key(kVK_Delete) == .delete)
        #expect(key(kVK_Delete, .command) == .delete)
        #expect(key(kVK_Escape) == .clearSelection)
        #expect(key(kVK_ANSI_C, .command, "c") == .copy)
        #expect(key(kVK_ANSI_V, .command, "v") == .paste)
        #expect(key(kVK_ANSI_A, .command, "a") == .selectAll)
        #expect(key(kVK_ANSI_Z, .command, "z") == .restore)
        #expect(key(kVK_RightArrow) == .move(1, extend: false))
        #expect(key(kVK_UpArrow, .shift) == .move(-1, extend: true))
        // Other apps' shortcuts are excluded.
        #expect(key(kVK_ANSI_C, [.command, .shift], "c") == nil)
        #expect(key(kVK_Space, .control) == nil)
        #expect(key(kVK_ANSI_C, [], "c") == nil)
    }

    @Test func arrowKeysStayWithinBounds() {
        #expect(TrayKey.step(from: nil, by: 1, count: 3) == 0)
        #expect(TrayKey.step(from: nil, by: -1, count: 3) == 2)
        #expect(TrayKey.step(from: 2, by: 1, count: 3) == 2)
        #expect(TrayKey.step(from: 0, by: -1, count: 3) == 0)
        #expect(TrayKey.step(from: nil, by: 1, count: 0) == nil)
    }

    @Test func selectionNavigationAndDeletionWork() {
        let dir = TempDir(), trash = TempDir()
        dir.write("a.txt", "a"); dir.write("b.txt", "b")
        let store = TrayStore(directory: dir.url) { url in
            let target = trash.url.appendingPathComponent(url.lastPathComponent)
            return (try? FileManager.default.moveItem(at: url, to: target)) != nil ? target : nil
        }
        store.reload()
        #expect(store.items.count == 2)
        // Without a selection, file operations do nothing.
        #expect(!TrayKeyboard.perform(.delete, store: store))
        #expect(!TrayKeyboard.perform(.open, store: store))
        #expect(TrayKeyboard.perform(.selectAll, store: store))
        #expect(store.selection.count == 2)
        #expect(TrayKeyboard.perform(.clearSelection, store: store))
        #expect(TrayKeyboard.perform(.move(1, extend: false), store: store))
        #expect(store.selection.count == 1)
        #expect(TrayKeyboard.perform(.delete, store: store))
        #expect(store.items.count == 1)
        #expect(TrayKeyboard.perform(.restore, store: store))
        #expect(store.items.count == 2)
    }

    @Test func filesCanBeCopiedAndMovedToAFolder() throws {
        let from = TempDir(), to = TempDir()
        let file = from.write("nota.txt", "um")
        to.write("nota.txt", "já existia")
        #expect(TrayFiles.transfer([file], to: to.url, move: false) == 1)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try String(contentsOf: to.url.appendingPathComponent("nota 2.txt"), encoding: .utf8) == "um")
        #expect(TrayFiles.transfer([file], to: to.url, move: true) == 1)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try String(contentsOf: to.url.appendingPathComponent("nota.txt"), encoding: .utf8) == "já existia")
        #expect(TrayFiles.transfer([file], to: to.url, move: true) == 0)
    }

    @Test func finderShortcutLeadsToTheOriginal() throws {
        let dir = TempDir()
        let original = dir.write("original.txt", "conteúdo")
        let alias = dir.url.appendingPathComponent("atalho")
        let data = try original.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(data, to: alias)
        #expect(TrayStore.resolvingAlias(alias).resolvingSymlinksInPath() == original.resolvingSymlinksInPath())
        #expect(TrayStore.resolvingAlias(original) == original)
    }

    @Test func twoConsecutiveCopiesAreHandled() {
        let watcher = TrayDoubleCopy()
        var doubles = 0
        watcher.onDoubleCopy = { doubles += 1 }
        watcher.tick(count: 1, now: 10)
        watcher.tick(count: 1, now: 10.1)
        #expect(doubles == 0)
        watcher.tick(count: 2, now: 10.4)
        #expect(doubles == 1)
        // The third copy does not extend the previous pair, and copies far apart in time do not count.
        watcher.tick(count: 3, now: 10.5)
        watcher.tick(count: 4, now: 12)
        #expect(doubles == 1)
    }

    @Test func appWritesDoNotCountAsCopies() {
        let watcher = TrayDoubleCopy()
        var doubles = 0
        watcher.onDoubleCopy = { doubles += 1 }
        let before = TrayDoubleCopy.ownWrite
        defer { TrayDoubleCopy.ownWrite = before }
        TrayDoubleCopy.ownWrite = 8
        watcher.tick(count: 7, now: 20)
        watcher.tick(count: 8, now: 20.2)   // the cleaned link, rewritten by history
        watcher.tick(count: 9, now: 20.4)
        #expect(doubles == 0)
        watcher.tick(count: 10, now: 20.6)
        #expect(doubles == 1)
    }

    @Test func repeatedCopiesAreWatchedOnlyWhenEnabled() {
        let d = prefs()
        let watcher = TrayDoubleCopy()
        watcher.sync(d)
        #expect(!watcher.isRunning)
        d.set(true, forKey: Pref.trayDoubleCopy)
        watcher.sync(d)
        #expect(watcher.isRunning)
        d.set(false, forKey: Pref.trayModule)
        watcher.sync(d)
        #expect(!watcher.isRunning)
    }
}

@Suite struct TrayEntryTests {
    @Test func imagesGoToCaptureAndOtherContentIsRouted() {
        for name in ["foto.png", "foto.HEIC", "video.mp4", "clipe.mov", "projeto.meunotch", "antigo.printou"] {
            #expect(AppDelegate.isForCapture(URL(fileURLWithPath: "/tmp/\(name)")), "\(name)")
        }
        for name in ["documento.pdf", "musica.mp3", "pasta", "nota.txt"] {
            #expect(!AppDelegate.isForCapture(URL(fileURLWithPath: "/tmp/\(name)")), "\(name)")
        }
    }

    @Test func pdfServiceChangesOnlyOwnedContent() throws {
        let tmp = TempDir()
        let app = tmp.url.appendingPathComponent("Beiral.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let service = PDFService(folder: tmp.url.appendingPathComponent("PDF Services"), app: app, bundleID: "com.exemplo.app")
        #expect(service.state == .notInstalled)
        try service.install()
        #expect(service.state == .installed)
        // The target copy is gone: the broken shortcut still belongs to us.
        try FileManager.default.removeItem(at: app)
        let moved = tmp.url.appendingPathComponent("Outro/Beiral.app")
        try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
        let after = PDFService(folder: service.folder, app: moved, bundleID: "com.exemplo.app")
        #expect(after.state == .outdated)
        try after.install()
        #expect(after.state == .installed)
        try after.remove()
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try service.install()
        try service.remove()
        #expect(service.state == .notInstalled)

        tmp.write("PDF Services/Beiral", "de outra coisa")
        #expect(service.state == .conflict)
        #expect(throws: (any Error).self) { try service.install() }
        #expect(throws: (any Error).self) { try service.remove() }
        #expect(FileManager.default.fileExists(atPath: service.link.path))
    }

    @Test @MainActor func menuMasksSensitiveContent() {
        var item = ClipItem(kind: .text, text: "primeira linha\nsegunda", digest: "a")
        #expect(ModuleMenus.title(item) == "primeira linha")
        item.text = "sk-proj-abcdefghijklmnopqrstuvwxyz0123456789ABCD"
        item.sensitive = SensitiveKind.apiKey.rawValue
        #expect(!ModuleMenus.title(item).contains("abcdefghijklmnop"))
        item.sensitive = nil
        item.text = String(repeating: "x", count: 80)
        #expect(ModuleMenus.title(item).count == 45)
    }
}
