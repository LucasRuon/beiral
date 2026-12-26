import AppKit
import Testing
@testable import Beiral

@Suite struct PastePlanTests {
    @Test func pasteTargetsOnlyThePreviouslyForegroundApp() {
        #expect(PastePlan.make(trusted: true, target: 10, frontmost: 10, ownPID: 1) == .paste(10))
        // Do not paste if the previous target is unknown or another app is now in front.
        #expect(PastePlan.make(trusted: true, target: nil, frontmost: 10, ownPID: 1) == .noTarget)
        #expect(PastePlan.make(trusted: true, target: nil, frontmost: nil, ownPID: 1) == .noTarget)
        #expect(PastePlan.make(trusted: true, target: 10, frontmost: 11, ownPID: 1) == .noTarget)
        #expect(PastePlan.make(trusted: true, target: 10, frontmost: nil, ownPID: 1) == .noTarget)
        // Never into Beiral itself.
        #expect(PastePlan.make(trusted: true, target: 1, frontmost: 1, ownPID: 1) == .noTarget)
        #expect(PastePlan.make(trusted: false, target: 10, frontmost: 10, ownPID: 1) == .needsPermission)
    }

    @Test func operationWaitsForFocusToReturn() {
        func decide(_ focused: pid_t?, front: pid_t? = 10, target: pid_t? = 10, same: Bool = true, ms: Int = 0) -> FocusHandoff.Decision {
            FocusHandoff.decide(focusedPID: focused, ownPID: 1, targetPID: target, frontmostPID: front,
                                clipboardUnchanged: same, elapsed: .milliseconds(ms))
        }
        #expect(decide(10) == .send)
        #expect(decide(1) == .wait)
        #expect(decide(1, ms: 200) == .cancel)
        #expect(decide(nil) == .wait)
        #expect(decide(nil, ms: 200) == .send)
        #expect(decide(nil, front: 11, ms: 200) == .cancel)
        #expect(decide(12) == .cancel)
        #expect(decide(10, front: 12) == .cancel)
        #expect(decide(10, target: nil) == .cancel)
        #expect(decide(10, same: false) == .cancel)
    }

    @Test func vKeyFollowsTheKeyboardLayout() {
        #expect(PasteKey.keyCode(translate: { $0 == 9 ? "v" : "x" }) == 9)
        // Dvorak: the V position types K.
        #expect(PasteKey.keyCode(translate: { $0 == 9 ? "k" : $0 == 47 ? "v" : "x" }) == 47)
        #expect(PasteKey.keyCode(translate: { _ in nil }) == nil)
    }
}

@Suite struct ClipSelectionTests {
    private let ids = (0..<5).map { _ in UUID() }

    @Test func selectionOrderIsPreserved() {
        var s = ClipSelection()
        s.toggle(ids[3], current: ids[0])
        #expect(s.ids == [ids[0], ids[3]])
        s.toggle(ids[1], current: ids[0])
        #expect(s.number(of: ids[1]) == 3)
        s.toggle(ids[0], current: nil)
        #expect(s.ids == [ids[3], ids[1]])
        s.toggle(ids[3], current: nil)
        #expect(!s.isActive)   // a single item is not a multiple selection
    }

    @Test func removingThePenultimateItemRestoresTheRemainingItem() {
        var s = ClipSelection()
        #expect(s.toggle(ids[1], current: ids[0]) == nil)
        #expect(s.toggle(ids[1], current: ids[0]) == ids[0])
        #expect(!s.isActive)
    }

    @Test func stackQueueIsExemptFromTheLimit() {
        var lib = ClipLibrary()
        for t in ["a", "b", "c"] { lib.insert(ClipPasteboard.item(.text(t), app: nil, appName: nil)) }
        lib.prune(limit: 1, maxImages: 8, maxAge: nil, held: [lib.items[2].id])
        #expect(lib.items.map(\.text) == ["c", "a"])
    }

    @Test func intervalIsCalculated() {
        var s = ClipSelection()
        s.extend(to: ids[3], in: ids, current: ids[1])
        #expect(s.ids == Array(ids[1...3]))
        // The anchor stays; backward selection follows the gesture's order.
        s.extend(to: ids[0], in: ids, current: ids[3])
        #expect(s.ids == [ids[1], ids[0]])
        s.all(ids)
        #expect(s.ids == ids)
        s.keep([ids[2], ids[4]])
        #expect(s.ids == [ids[2], ids[4]])
        s.keep([ids[4]])
        #expect(!s.isActive)
    }
}

/// History with its own test folder, key, preferences, and clipboard.
@MainActor
private final class Bench {
    let tmp = TempDir()
    let keys = MemoryKeys()
    let suite = testSuiteName()
    let board = NSPasteboard(name: .init("beiral-test-\(UUID().uuidString)"))
    let defaults: UserDefaults
    let history: ClipboardHistory

    init(persist: Bool = false) {
        defaults = UserDefaults(suiteName: suite)!
        // Without `register(defaults:)`: the registration domain is process-wide.
        defaults.set(true, forKey: Pref.clipboardHistory)
        defaults.set(true, forKey: Pref.clipboardCapture)
        defaults.set(100, forKey: Pref.clipboardLimit)
        defaults.set(persist, forKey: Pref.clipboardPersist)
        history = ClipboardHistory(pasteboard: board, archive: ClipArchive(dir: tmp.url.appendingPathComponent("Clipboard"), keys: keys), defaults: defaults)
        history.start()
    }

    deinit {
        board.releaseGlobally()
        defaults.removePersistentDomain(forName: suite)
    }

    /// Like an app copying.
    func copy(_ text: String, rtf: Data? = nil, html: Data? = nil) {
        board.clearContents()
        board.setString(text, forType: .string)
        if let rtf { board.setData(rtf, forType: .rtf) }
        if let html { board.setData(html, forType: .html) }
        history.poll(frontmost: ("com.exemplo.editor", "Editor"))
    }

    var text: String? { board.string(forType: .string) }
}

private let rtf = Data(#"{\rtf1\ansi \b negrito}"#.utf8)
private let html = Data("<b>negrito-MARCA</b>".utf8)

@MainActor
@Suite struct ClipRichTests {
    @Test func formattingIsStoredAndRestored() {
        let bench = Bench()
        bench.copy("negrito", rtf: rtf, html: html)
        let item = bench.history.entries[0]
        #expect(item.richFile != nil)
        bench.copy("outro")
        #expect(bench.history.copy(item))
        #expect(bench.board.data(forType: .rtf) == rtf)
        #expect(bench.board.data(forType: .html) == html)
        #expect(bench.history.copy(item, plain: true))
        #expect(bench.text == "negrito")
        #expect(bench.board.data(forType: .rtf) == nil && bench.board.data(forType: .html) == nil)
    }

    @Test func alwaysPlainTextAppliesToEveryCopy() {
        let bench = Bench()
        bench.copy("negrito", rtf: rtf)
        bench.defaults.set(true, forKey: Pref.clipboardPlainText)
        #expect(bench.history.copy(bench.history.entries[0]))
        #expect(bench.board.data(forType: .rtf) == nil && bench.text == "negrito")
    }

    @Test func bulkDeletionSparesPinnedItems() {
        let bench = Bench()
        bench.copy("um")
        bench.copy("dois")
        bench.history.toggleFavorite(bench.history.entries[1])
        #expect(bench.history.removeLoose(bench.history.entries) == 1)
        #expect(bench.history.entries.map(\.text) == ["um"])
    }

    @Test func recopyingUsesTheNewFormatting() {
        let bench = Bench()
        bench.copy("a", rtf: rtf)
        bench.copy("a", html: html)
        #expect(bench.history.entries.count == 1)
        #expect(bench.history.rich(bench.history.entries[0]) == ClipRich(rtf: nil, html: html))
        bench.copy("a")
        #expect(bench.history.entries[0].richFile == nil)
    }

    @Test func encryptedContentIsDeletedWithTheItem() throws {
        let bench = Bench(persist: true)
        bench.copy("negrito", html: html)
        let item = bench.history.entries[0]
        let file = bench.tmp.url.appendingPathComponent("Clipboard/imagens-cifradas/\(item.richFile!)")
        let sealed = try Data(contentsOf: file)
        #expect(sealed.range(of: Data("MARCA".utf8)) == nil)
        #expect(bench.history.rich(item)?.html == html)
        // Disabling "save" moves formatting to memory.
        bench.defaults.set(false, forKey: Pref.clipboardPersist)
        bench.history.sync()
        #expect(bench.history.rich(item)?.html == html)
        bench.history.remove(item)
        #expect(bench.history.rich(item) == nil)
    }

    @Test func multipleItemsAreHandledAtOnce() throws {
        let bench = Bench()
        let file = bench.tmp.write("a.txt", "x")
        bench.copy("um", rtf: rtf)
        bench.copy("https://exemplo.com")
        bench.board.clearContents()
        bench.board.writeObjects([file as NSURL])
        bench.history.poll(frontmost: ("com.apple.finder", "Finder"))
        let items = bench.history.entries   // file, link, text
        #expect(bench.history.copy([items[2], items[1], items[0]]))
        let urls = bench.board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(urls?.map(\.lastPathComponent) == ["a.txt"])
        #expect(bench.board.pasteboardItems?.compactMap { $0.string(forType: .string) }.first == "um\nhttps://exemplo.com")
        // The app's own write does not create a new item.
        bench.history.poll(frontmost: ("com.exemplo.editor", "Editor"))
        #expect(bench.history.entries.count == 3)
    }

    @Test func timedPauseExcludesCopiedContent() {
        let bench = Bench()
        bench.history.pause(for: 60)
        #expect(!bench.history.recording && bench.history.pausedUntil != nil)
        bench.copy("durante a pausa")
        bench.history.unpause()
        bench.history.poll(frontmost: ("com.exemplo.editor", "Editor"))
        #expect(bench.history.entries.isEmpty)
        bench.copy("depois")
        #expect(bench.history.entries.map(\.text) == ["depois"])
        bench.defaults.set(Date().timeIntervalSince1970 - 1, forKey: Pref.clipboardPausedUntil)
        #expect(bench.history.recording)   // deadline expired
        bench.history.pause(for: nil)
        #expect(!bench.history.recording && bench.history.pausedUntil == nil)
    }
}

@MainActor
@Suite struct ClipStackTests {
    private func settle() async { try? await Task.sleep(for: .milliseconds(60)) }

    @Test func itemsPasteOneAtATimeInOrder() async {
        let bench = Bench()
        let stack = ClipStackController(history: bench.history, showsPanel: false)
        stack.activate()
        bench.copy("um")
        bench.copy("dois")
        bench.copy("três")
        // The clipboard always holds the first item, and history keeps its order.
        #expect(bench.text == "um")
        #expect(stack.items.map(\.text) == ["um", "dois", "três"])
        #expect(bench.history.entries.map(\.text) == ["três", "dois", "um"])
        stack.sawPaste(delay: 0)
        stack.sawPaste(delay: 0)   // repeated before switching: does not skip
        await settle()
        #expect(bench.text == "dois")
        stack.sawPaste(delay: 0)
        await settle()
        stack.sawPaste(delay: 0)
        await settle()
        #expect(!stack.isActive && stack.items.isEmpty)
    }

    @Test func pastingDifferentContentDoesNotAdvance() async {
        let bench = Bench()
        let stack = ClipStackController(history: bench.history, showsPanel: false)
        stack.activate()
        bench.copy("um")
        bench.copy("dois")
        // A password from a password manager neither enters history nor advances the queue.
        bench.board.clearContents()
        bench.board.setString("segredo", forType: .string)
        bench.board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        bench.history.poll(frontmost: ("com.exemplo.senhas", "Senhas"))
        stack.sawPaste(delay: 0)
        await settle()
        #expect(stack.items.map(\.text) == ["um", "dois"])
        stack.reload()
        #expect(bench.text == "um")
    }

    @Test func removingTheFirstItemPreservesExternallyCopiedContent() async {
        let bench = Bench()
        let stack = ClipStackController(history: bench.history, showsPanel: false)
        stack.activate()
        bench.copy("um")
        bench.copy("dois")
        // No history timer: under heavy system load, it read the "secret" before the check.
        bench.defaults.set(false, forKey: Pref.clipboardCapture)
        bench.history.sync()
        bench.board.clearContents()
        bench.board.setString("segredo", forType: .string)
        bench.history.remove(stack.items[0])
        await settle()
        #expect(bench.text == "segredo" && stack.items.map(\.text) == ["dois"])
        stack.deactivate()
    }

    @Test func itemsCanBeRemovedAndDisabled() async {
        let bench = Bench()
        bench.copy("um")
        bench.copy("dois")
        let stack = ClipStackController(history: bench.history, showsPanel: false)
        stack.add([bench.history.entries[1], bench.history.entries[0]])
        #expect(bench.text == "um")
        stack.remove(stack.items[0].id)
        #expect(bench.text == "dois")
        // Removing an item from history removes it from the queue.
        bench.history.remove(bench.history.entries[0])
        await settle()
        #expect(stack.items.isEmpty)
        stack.deactivate()
        bench.copy("três")
        #expect(stack.items.isEmpty && bench.text == "três")
    }
}
