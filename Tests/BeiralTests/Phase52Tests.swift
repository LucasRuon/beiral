import AppKit
import Testing
@testable import Beiral

/// Shelf with Trash replaced by a test folder.
@MainActor private struct Shelf {
    let dir = TempDir()
    var tray: URL { dir.url.appendingPathComponent("Tray", isDirectory: true) }
    var bin: URL { dir.url.appendingPathComponent("Lixeira", isDirectory: true) }

    func store() -> TrayStore {
        let bin = self.bin
        try! FileManager.default.createDirectory(at: tray, withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        return TrayStore(directory: tray) { url in
            let dst = TrayStore.freeURL(for: url.lastPathComponent, in: bin)
            return (try? FileManager.default.moveItem(at: url, to: dst)) != nil ? dst : nil
        }
    }
    @discardableResult func file(_ name: String) -> URL { dir.write("Tray/\(name)", name) }
    func names(_ store: TrayStore) -> Set<String> { Set(store.items.map(\.name)) }
    func entry(_ store: TrayStore, _ name: String) -> TrayStore.Entry { store.entries.first { $0.items.contains { $0.name == name } }! }
}

@Suite struct TrayContentTests {
    let dir = TempDir()

    @Test func droppedTextIsDeliveredAsText() throws {
        let url = try #require(TrayDrop.write(text: "Comprar pão\ne leite", into: dir.url))
        guard case .text(let text) = TrayContent(url) else { Issue.record("não voltou como texto"); return }
        #expect(text == "Comprar pão\ne leite")
        #expect(TrayContent(url).writer is NSString)
    }

    @Test func droppedLinkIsDeliveredAsALink() throws {
        let link = URL(string: "https://exemplo.com/artigo?a=1")!
        for url in [try #require(TrayDrop.writeLink(link, title: "Artigo", into: dir.url)),
                    try #require(TrayDrop.write(text: " https://exemplo.com/artigo?a=1 ", into: dir.url))] {
            guard case .link(let out) = TrayContent(url) else { Issue.record("não voltou como link"); continue }
            #expect(out == link)
        }
    }

    @Test func droppedFileRemainsAFile() {
        for url in [dir.write("notas.txt", "oi"), dir.write("site.webloc", "x")] {
            guard case .file(let out) = TrayContent(url) else { Issue.record("virou texto ou link"); continue }
            #expect(out == url)
        }
    }

    @Test func boardReadsOnlyTheStartOfTheText() throws {
        let url = try #require(TrayDrop.write(text: String(repeating: "ação ", count: 2000), into: dir.url))
        guard case .text(let head) = TrayFace(url) else { Issue.record("não é texto"); return }
        #expect(head.hasPrefix("ação ação") && head.utf8.count <= 1030)
    }

    @Test func sourceTracksCopyingAndRenaming() throws {
        let url = try #require(TrayDrop.write(text: "segue junto", into: dir.url))
        let copy = dir.url.appendingPathComponent("outra.txt")
        try FileManager.default.copyItem(at: url, to: copy)
        let renamed = try Archive.rename(copy, to: "nova.txt")
        #expect(TrayOrigin.of(renamed) == .text)
    }

    @Test func dragPasteboardProvidesContent() {
        let pb = NSPasteboard(name: NSPasteboard.Name("beiral-teste-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.declareTypes([.string, .rtf], owner: nil)
        pb.setString("título em negrito", forType: .string)
        pb.setData(Data("{\\rtf1 x}".utf8), forType: .rtf)
        #expect(TrayDrop.styledText(on: pb) == "título em negrito")
        // Only an attachment marker: the image is what matters.
        pb.setString("\u{FFFC}", forType: .string)
        #expect(TrayDrop.styledText(on: pb) == nil)
        pb.declareTypes([.string], owner: nil)
        pb.setString("texto puro", forType: .string)
        #expect(TrayDrop.styledText(on: pb) == nil)
    }
}

@Suite struct TrayIndexTests {
    @Test func stackAppearsAtTheNewestItem() {
        var index = TrayIndex()
        index.stack(["c", "a"])
        #expect(index.groups(["a", "b", "c", "d"]) == [["c", "a"], ["b"], ["d"]])
        // Items missing from the folder leave the group.
        #expect(index.groups(["b", "c"]) == [["b"], ["c"]])
    }

    @Test func itemsCanBeStackedPinnedRenamedAndPruned() {
        var index = TrayIndex()
        index.stack(["a", "b"])
        index.pinned = ["c"]
        index.stack(["b", "c"])
        #expect(index.stacks == [["b", "c"]])      // "a" is alone: no longer a stack
        #expect(index.pinned == ["b", "c"])        // pinning one item pins the stack
        index.rename("b", to: "z")
        #expect(index.stacks == [["z", "c"]] && index.pinned == ["z", "c"])
        index.prune(keeping: ["c"])
        #expect(index.stacks.isEmpty && index.pinned == ["c"])
        index.stack(["só"])
        #expect(index.stacks.isEmpty)
    }
}

@Suite @MainActor struct TrayShelfTests {
    private let shelf = Shelf()

    @Test func pinnedItemSurvivesClearingAndReopening() {
        shelf.file("a.txt"); shelf.file("b.txt")
        let store = shelf.store()
        store.togglePin(shelf.entry(store, "a.txt"))
        store.clear()
        #expect(shelf.names(store) == ["a.txt"])
        #expect(shelf.entry(shelf.store(), "a.txt").pinned)
        store.togglePin(shelf.entry(store, "a.txt"))
        store.clear()
        #expect(store.items.isEmpty)
    }

    @Test func restorationIncludesTheBatchAndStack() {
        shelf.file("a.txt"); shelf.file("b.txt"); shelf.file("c.txt")
        let store = shelf.store()
        store.selection = [shelf.entry(store, "a.txt").id, shelf.entry(store, "b.txt").id]
        store.stackSelection()
        #expect(store.entries.count == 2)
        store.clear()
        #expect(store.items.isEmpty && store.canRestore)
        // A name taken in the meantime does not cause an overwrite.
        shelf.file("a.txt")
        store.reload()
        store.restoreLastRemoved()
        #expect(shelf.names(store) == ["a.txt", "a 2.txt", "b.txt", "c.txt"])
        #expect(Set(shelf.entry(store, "b.txt").items.map(\.name)) == ["a 2.txt", "b.txt"])
        #expect(!store.canRestore)
    }

    @Test func restorationPreservesOrder() {
        for name in ["a.txt", "b.txt", "c.txt", "d.txt"] { shelf.file(name) }
        let store = shelf.store()
        let before = store.items.map(\.name)
        store.clear()
        store.restoreLastRemoved()
        #expect(store.items.map(\.name) == before)
    }

    @Test func restoringOneStackItemRestoresTheWholeStack() {
        shelf.file("a.txt"); shelf.file("b.txt")
        let store = shelf.store()
        store.stack(store.items.map(\.url))
        store.togglePin(store.entries[0])
        store.remove(store.items.first { $0.name == "a.txt" }!)
        #expect(!store.entries[0].isStack)
        store.restoreLastRemoved()
        #expect(store.entries.count == 1 && store.entries[0].isStack && store.entries[0].pinned)
    }

    @Test func removingMissingContentClearsTheBoard() {
        shelf.file("a.txt")
        let store = shelf.store()
        try! FileManager.default.removeItem(at: store.items[0].url)
        store.remove(store.items[0])
        #expect(store.items.isEmpty && !store.canRestore)
    }

    @Test func splittingAndRenamingPreserveTheIndex() {
        shelf.file("a.txt"); shelf.file("b.txt")
        let store = shelf.store()
        store.stack(store.items.map(\.url))
        store.togglePin(store.entries[0])
        store.split(store.entries[0])
        #expect(store.entries.count == 2 && store.entries.allSatisfy(\.pinned))
        let a = store.items.first { $0.name == "a.txt" }!
        store.startRenaming(a)
        store.rename(a, to: "z.txt")
        #expect(shelf.entry(store, "z.txt").pinned)
    }

    @Test func draggingASelectedItemIncludesAllSelectedItems() {
        shelf.file("a.txt"); shelf.file("b.txt"); shelf.file("c.txt")
        let store = shelf.store()
        let a = shelf.entry(store, "a.txt")
        #expect(store.dragItems(for: a).map(\.name) == ["a.txt"])
        store.selection = [a.id, shelf.entry(store, "c.txt").id]
        #expect(Set(store.dragItems(for: a).map(\.name)) == ["a.txt", "c.txt"])
        #expect(store.dragItems(for: shelf.entry(store, "b.txt")).map(\.name) == ["b.txt"])
    }

    @Test func interruptedPromiseMovesToTrash() {
        shelf.file(".promised/x/foto.jpg")
        _ = shelf.store()
        #expect(!FileManager.default.fileExists(atPath: shelf.tray.appendingPathComponent(".promised").path))
        #expect((try? FileManager.default.subpathsOfDirectory(atPath: shelf.bin.path))?.contains(".promised/x/foto.jpg") == true)
    }
}

@Suite @MainActor struct FilePromiseTests {
    @Test func batchClosesWhenAllRequestsRespond() {
        var batches: [[String]] = []
        let batch = PromiseBatch(count: 2) { batches.append($0.map(\.lastPathComponent)) }
        batch.received(URL(fileURLWithPath: "/t/b.jpg"), from: 1)
        batch.received(URL(fileURLWithPath: "/t/c.jpg"), from: 1)   // one promise can deliver more than one file
        #expect(batches.isEmpty)
        batch.received(nil, from: 0)                                 // an error does not stall the batch
        batch.received(URL(fileURLWithPath: "/t/d.jpg"), from: 0)   // a late result does not trigger it again
        #expect(batches == [["b.jpg", "c.jpg"]])
    }

    @Test func legacyPromiseWaitsForAllFiles() {
        var batches: [[String]] = []
        let batch = PromiseBatch(count: 1) { batches.append($0.map(\.lastPathComponent)) }
        batch.expect(2, from: 0)
        batch.received(URL(fileURLWithPath: "/t/a.pdf"), from: 0)
        #expect(batches.isEmpty)
        batch.received(URL(fileURLWithPath: "/t/b.pdf"), from: 0)
        #expect(batches == [["a.pdf", "b.pdf"]])
    }

    @Test func receivedFileLeavesPendingStateWithoutOverwriting() throws {
        let dir = TempDir()
        dir.write("Tray/foto.jpg", "antiga")
        let tray = dir.url.appendingPathComponent("Tray")
        let file = try #require(FilePromises.take(dir.write("Tray/.promised/1/foto.jpg", "nova"), into: tray))
        #expect(file.lastPathComponent == "foto 2.jpg")
        #expect(try String(contentsOf: file, encoding: .utf8) == "nova")
        let link = try #require(FilePromises.take(dir.write("Tray/.promised/1/site.webloc", "x"), into: tray))
        #expect(TrayOrigin.of(link) == .link)
    }

    @Test func notchAcceptsFilePromiseOnlyDrags() {
        #expect(FilePromises.dropTypes.map(\.identifier).contains("com.apple.pasteboard.promised-file-url"))
        #expect(TrayDrop.notchTypes.contains(FilePromises.dropTypes[0]))
    }
}
