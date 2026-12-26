import Foundation
import Testing
@testable import Beiral

@Suite struct ReactionTests {
    private func ev(_ type: Int, _ sender: String, _ target: String = "A", emoji: String? = nil) -> ReactionEvent {
        ReactionEvent(target: target, type: type, emoji: emoji, sender: sender)
    }

    @Test func latestReactionWinsPerPerson() {
        let r = ReactionEvent.summarize([ev(2000, "x"), ev(2001, "x"), ev(2001, ""), ev(2006, "y", emoji: "🔥")])["A"]
        #expect(r == [Reaction(emoji: "👍", count: 2, mine: true), Reaction(emoji: "🔥", count: 1, mine: false)])
    }

    @Test func removalAppliesOnlyToTheCurrentReaction() {
        #expect(ReactionEvent.summarize([ev(2000, "x"), ev(3000, "x")])["A"] == nil)
        // An out-of-order removal arrived for a reaction that had already been replaced.
        #expect(ReactionEvent.summarize([ev(2000, "x"), ev(2003, "x"), ev(3000, "x")])["A"]?.map(\.emoji) == ["😂"])
        #expect(ReactionEvent.summarize([ev(2007, "x")])["A"] == nil)
    }

    @Test func recipientMatchesTheTarget() {
        #expect(ReactionEvent.target(from: "p:0/AB-12") == "AB-12")
        #expect(ReactionEvent.target(from: "p:2/AB-12") == "AB-12")
        #expect(ReactionEvent.target(from: "bp:AB-12") == "AB-12")
        #expect(ReactionEvent.target(from: "AB-12") == "AB-12")
    }
}

@Suite struct AttachmentTests {
    @Test func messageTypesAreRecognized() {
        #expect(MessageAttachment.kind(mime: "image/heic", uti: "public.heic", name: "a.heic") == .image)
        #expect(MessageAttachment.kind(mime: "video/quicktime", uti: "com.apple.quicktime-movie", name: "a.mov") == .video)
        #expect(MessageAttachment.kind(mime: "", uti: "com.apple.coreaudio-format", name: "Audio Message.caf") == .audio)
        #expect(MessageAttachment.kind(mime: "audio/amr", uti: "org.3gpp.adaptive-multi-rate-audio", name: "a.amr") == .audio)
        #expect(MessageAttachment.kind(mime: "application/pdf", uti: "com.adobe.pdf", name: "a.pdf") == .pdf)
        #expect(MessageAttachment.kind(mime: "", uti: "dyn.abc", name: "foto.jpg") == .image)
        #expect(MessageAttachment.kind(mime: "", uti: "", name: "instalar.command") == .file)
    }

    @Test func pathStaysInsideTheMessagesFolder() {
        let base = URL(fileURLWithPath: "/tmp/banco")
        #expect(MessageAttachment.resolve("~/Library/Messages/Attachments/ab/foto.jpg", base: base)?.path == "/tmp/banco/Attachments/ab/foto.jpg")
        #expect(MessageAttachment.resolve("/tmp/banco/x.png", base: base)?.path == "/tmp/banco/x.png")
        #expect(MessageAttachment.resolve("~/Library/Messages/Attachments/../../../../etc/passwd", base: base) == nil)
        #expect(MessageAttachment.resolve("/etc/passwd", base: base) == nil)
        #expect(MessageAttachment.resolve("", base: base) == nil)
    }
}

@Suite struct RecipientTests {
    @Test func valuesAreNormalized() {
        #expect(Recipient.normalize("(11) 98765-4321") == "+5511987654321")
        #expect(Recipient.normalize("011 3456-7890") == "+551134567890")
        #expect(Recipient.normalize("55 11 98765 4321") == "+5511987654321")
        #expect(Recipient.normalize("+1 (415) 555-0100") == "+14155550100")
        #expect(Recipient.normalize("29000") == "29000")
        #expect(Recipient.normalize(" Fulano\u{40}Exemplo.com ") == "fulano\u{40}exemplo.com")
        // No area code, bare name, partial email: the recipient cannot be determined.
        #expect(Recipient.normalize("98765-4321") == nil)
        #expect(Recipient.normalize("Maria") == nil)
        #expect(Recipient.normalize("a@b") == nil)
        #expect(Recipient.normalize("a b\u{40}c.com") == nil)
        #expect(Recipient.normalize("12 1234 5678 9012") == nil)
        #expect(Recipient.normalize("441123456789") == nil)
        #expect(Recipient.normalize("") == nil)
    }

    private func chat(_ id: Int64, _ identifier: String, group: Bool = false) -> ChatSummary {
        ChatSummary(id: id, guid: "g\(id)", identifier: identifier, displayName: "", isGroup: group, service: "iMessage",
                    participants: [identifier], snippet: "x", fromMe: false, date: Date(), unread: 0, lastRowID: id)
    }

    @Test func shortNumberRequiresAConversation() {
        #expect(Recipient.resolve("9876", in: []) == nil)
        #expect(Recipient.resolve("29000", in: [chat(1, "29000")]) == "29000")
        #expect(Recipient.resolve("11 98765-4321", in: []) == "+5511987654321")
    }

    @Test func existingConversationIsFound() {
        let chats = [chat(1, "+5511987654321", group: true), chat(2, "+551187654321"), chat(3, "ana\u{40}x.com"), chat(4, "+5521987654321")]
        #expect(Recipient.existingChat("+5511987654321", in: chats)?.id == 2)     // without the ninth digit, it is the same mobile number
        #expect(Recipient.existingChat("Ana\u{40}X.com".lowercased(), in: chats)?.id == 3)
        #expect(Recipient.existingChat("+5531987654321", in: chats) == nil)       // different area code
    }

    @Test func searchFindsMatches() {
        var index = ContactIndex()
        index.add("+55 11 98765-4321", name: "João Árvore")
        index.add("11987654321", name: "João Árvore")
        index.add("joao\u{40}x.com", name: "João Árvore")
        index.add("+5521999990000", name: "Maria")
        #expect(index.search("joao").map(\.handle) == ["+55 11 98765-4321", "joao\u{40}x.com"])
        #expect(index.search("arvore").count == 2)
        #expect(index.search("(21) 9999").map(\.name) == ["Maria"])
        #expect(index.search("  ").isEmpty)
    }
}

@Suite struct OutgoingTests {
    @Test func scripts() {
        let reply = Outgoing(content: .text("diga \"oi\" \\ tchau"), target: .chat(guid: "iMessage;-;+55")).script
        #expect(reply.contains(#"send "diga \"oi\" \\ tchau" to chat id "iMessage;-;+55""#))
        let new = Outgoing(content: .text("oi"), target: .new(handle: "+5511", service: .SMS)).script
        #expect(new.contains("first account whose service type = SMS"))
        #expect(new.contains(#"send "oi" to participant "+5511" of theAccount"#))
        let file = Outgoing(content: .file(URL(fileURLWithPath: "/tmp/Nota de voz.m4a")), target: .chat(guid: "g")).script
        #expect(file.contains(#"send (POSIX file "/tmp/Nota de voz.m4a") to chat id "g""#))
    }

    @Test func onlyOldRecordingsAreCleaned() throws {
        let t = TempDir()
        let old = t.write("v/Nota de voz 2026-12-20 10.00.00.m4a", "a"), new = t.write("v/Nota de voz 2026-12-20 10.00.01.m4a", "b"), other = t.write("v/musica.m4a", "c")
        for f in [old, other] {
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 86400)], ofItemAtPath: f.path)
        }
        VoiceRecorder.sweep(t.url.appendingPathComponent("v"))
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: new.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }
}
