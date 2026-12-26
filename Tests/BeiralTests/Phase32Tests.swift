import Foundation
import Testing
@testable import Beiral

@Suite struct MutedChatsTests {
    private let chat = MutedChats.Info(identifier: "+5511987654321", guid: "iMessage;-;+5511987654321", groupID: "ABC-1")

    @Test func messagesListIsRead() {
        let later = Date().addingTimeInterval(3600), earlier = Date().addingTimeInterval(-3600)
        #expect(!MutedChats.isMuted(chat, list: [:]))
        #expect(MutedChats.isMuted(chat, list: ["+5511987654321": Date.distantFuture]))
        #expect(MutedChats.isMuted(chat, list: ["abc-1": later]))
        #expect(!MutedChats.isMuted(chat, list: ["+5511987654321": earlier]))     // mute expired
        #expect(!MutedChats.isMuted(chat, list: ["+5511000000000": later]))
        #expect(!MutedChats.isMuted(MutedChats.Info(), list: ["": later]))
    }

    @Test func markerAppearsInProperties() throws {
        let on = try PropertyListSerialization.data(fromPropertyList: ["ignoreAlertsFlag": true], format: .binary, options: 0)
        #expect(MutedChats.flag(properties: on))
        #expect(!MutedChats.flag(properties: Data("lixo".utf8)))
        #expect(!MutedChats.flag(properties: nil))
        #expect(MutedChats.isMuted(MutedChats.Info(flag: true), list: [:]))
    }

    @Test func databaseExcludesMutedChats() throws {
        let f = FakeDB()
        f.chat(1); f.chat(2); f.chat(3)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["ignoreAlertsFlag": true], format: .binary, options: 0)
        f.run("UPDATE chat SET properties = x'\(plist.map { String(format: "%02x", $0) }.joined())' WHERE ROWID = 3")
        f.message(1, "a", ago: 3); f.message(2, "b", ago: 2); f.message(3, "c", ago: 1)
        let db = try f.open()
        let audible = db.audible(try db.incoming(after: 0), muted: ["chat1": Date.distantFuture])
        #expect(audible.map(\.text) == ["b"])
    }
}

@Suite struct MessageNoticeTests {
    @Test func durationIsCalculated() {
        #expect(MessageStyle.duration(5) == 5)
        #expect(MessageStyle.duration(15) == 15)
        #expect(MessageStyle.duration(0) == 10)
        #expect(MessageStyle.duration(999) == 10)
    }

    @Test func quietModeRequiresMessagesInTheForeground() {
        #expect(MessagesStore.isQuiet(front: "com.apple.MobileSMS", enabled: true))
        #expect(!MessagesStore.isQuiet(front: "com.apple.MobileSMS", enabled: false))
        #expect(!MessagesStore.isQuiet(front: "com.apple.Safari", enabled: true))
        #expect(!MessagesStore.isQuiet(front: nil, enabled: true))
    }

    @Test func cardIsCompact() {
        let n = MessageNotice(chat: 7, handle: "a\u{40}x.com", more: 2)
        let card = MessagesStore.activity(title: "Ana", text: "oi", hidden: false, style: .card, notice: n)
        #expect(card.card == .message && card.detail == "oi" && card.target == "7")
        #expect(ActivityLayout.isCard(card, style: .compact) && ActivityLayout.isCard(card, style: .inline))
        let compact = MessagesStore.activity(title: "Ana", text: "oi", hidden: false, style: .compact, notice: n)
        #expect(compact.card == nil && compact.detail == "3 messages")
        #expect(!ActivityLayout.isCard(compact, style: .compact))
        // Hidden text does not leak through either one.
        #expect(MessagesStore.activity(title: "Ana", text: "segredo", hidden: true, style: .card, notice: n).detail == "New message")
    }

    @Test func sidewaysSwipeCloses() {
        var c = SwipeAction.Context(isOpen: false, horizontal: false)
        c.message = true
        #expect(SwipeAction.resolve(.left, c) == .dismissMessage)
        #expect(SwipeAction.resolve(.right, c) == .dismissMessage)
        #expect(SwipeAction.resolve(.down, c) == .open)
        c.isOpen = true
        #expect(SwipeAction.resolve(.left, c) == nil)
    }

    @Test func photosAppearOnlyForResolvedNames() {
        var names = ContactIndex(), photos = ContactPhotos()
        names.add("+5511987654321", name: "Ana")
        names.add("87654321", name: "Bia")                // suffix only: weaker match
        photos.add(Data([1]), name: "Bia", handles: ["87654321"])
        #expect(photos.data(for: "+5511987654321", name: names.name(for: "+5511987654321")!) == nil)
        photos.add(Data([2]), name: "Ana", handles: ["(11) 98765-4321", "ana\u{40}x.com"])
        #expect(photos.data(for: "+5511987654321", name: "Ana") == Data([2]))
        #expect(photos.data(for: "ANA\u{40}x.com", name: "Ana") == Data([2]))
    }
}

@Suite struct AttachmentStagingTests {
    @Test func sameNameCopyLeavesTheOriginalUntouched() throws {
        let t = TempDir()
        let original = t.write("Downloads/relatório final.pdf", "conteúdo")
        let folder = t.url.appendingPathComponent("Anexos")
        let a = try AttachmentStaging.stage(original, into: folder), b = try AttachmentStaging.stage(original, into: folder)
        #expect(a != b && a.lastPathComponent == "relatório final.pdf")
        #expect(try String(contentsOf: a, encoding: .utf8) == "conteúdo")
        #expect(FileManager.default.fileExists(atPath: original.path))
        AttachmentStaging.sweep(folder)                               // recent files remain
        #expect(FileManager.default.fileExists(atPath: a.path))
        AttachmentStaging.sweep(folder, olderThan: -1)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func folderIsExcluded() {
        let t = TempDir()
        #expect(!AttachmentStaging.isSendable(t.url))
        #expect(!AttachmentStaging.isSendable(t.url.appendingPathComponent("nao-existe")))
        #expect(AttachmentStaging.isSendable(t.write("a.txt", "a")))
    }
}
