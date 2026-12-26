import Foundation
import SQLite3
import Testing
@testable import Beiral

/// Fake database with the `chat.db` columns read by the app.
final class FakeDB {
    let dir = TempDir()
    private var db: OpaquePointer?
    private var next: Int64 = 1
    var path: String { dir.path("chat.db") }

    init() {
        sqlite3_open(path, &db)
        run("""
            CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, chat_identifier TEXT, display_name TEXT, style INTEGER, service_name TEXT, group_id TEXT, properties BLOB);
            CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
            CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
            CREATE TABLE message (ROWID INTEGER PRIMARY KEY, text TEXT, attributedBody BLOB, is_from_me INTEGER DEFAULT 0, date INTEGER,
              is_read INTEGER DEFAULT 0, cache_has_attachments INTEGER DEFAULT 0, handle_id INTEGER DEFAULT 0,
              associated_message_type INTEGER DEFAULT 0, item_type INTEGER DEFAULT 0, is_system_message INTEGER DEFAULT 0,
              guid TEXT, thread_originator_guid TEXT, associated_message_guid TEXT, associated_message_emoji TEXT,
              error INTEGER DEFAULT 0);
            CREATE TABLE attachment (ROWID INTEGER PRIMARY KEY, filename TEXT, transfer_name TEXT, mime_type TEXT, uti TEXT,
              hide_attachment INTEGER DEFAULT 0);
            CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
            CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER, message_date INTEGER, PRIMARY KEY (chat_id, message_id));
            CREATE INDEX i1 ON chat_message_join(chat_id, message_date, message_id);
            BEGIN;
            """)
    }
    deinit { sqlite3_close(db) }

    func run(_ sql: String) {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK { Issue.record("SQL: \(err.map { String(cString: $0) } ?? "?")") }
    }
    func chat(_ id: Int64, group: Bool = false, handles: [String] = []) {
        run("INSERT INTO chat (ROWID, guid, chat_identifier, display_name, style, service_name) VALUES (\(id), 'guid-\(id)', 'chat\(id)', '', \(group ? 43 : 45), 'iMessage')")
        for h in handles {
            run("INSERT INTO handle(id) VALUES ('\(h)'); INSERT INTO chat_handle_join VALUES (\(id), last_insert_rowid())")
        }
    }
    @discardableResult
    func message(_ chat: Int64, _ text: String?, ago: TimeInterval, fromMe: Bool = false, read: Bool = true,
                 attachment: Bool = false, body: Data? = nil, reaction: Bool = false) -> Int64 {
        let id = next; next += 1
        let date = Int64((Date().timeIntervalSinceReferenceDate - ago) * 1_000_000_000)
        let t = text.map { "'\($0)'" } ?? "NULL"
        let b = body.map { "x'" + $0.map { String(format: "%02x", $0) }.joined() + "'" } ?? "NULL"
        run("""
            INSERT INTO message(ROWID,text,attributedBody,is_from_me,date,is_read,cache_has_attachments,associated_message_type,guid)
            VALUES (\(id),\(t),\(b),\(fromMe ? 1 : 0),\(date),\(read ? 1 : 0),\(attachment ? 1 : 0),\(reaction ? 2000 : 0),'G\(id)');
            INSERT INTO chat_message_join VALUES (\(chat),\(id),\(date));
            """)
        return id
    }
    func attach(_ message: Int64, _ name: String, mime: String, uti: String = "", hidden: Bool = false) {
        run("""
            INSERT INTO attachment(filename,transfer_name,mime_type,uti,hide_attachment)
            VALUES ('~/Library/Messages/Attachments/\(name)','\(name)','\(mime)','\(uti)',\(hidden ? 1 : 0));
            INSERT INTO message_attachment_join VALUES (\(message), last_insert_rowid());
            UPDATE message SET cache_has_attachments = 1 WHERE ROWID = \(message);
            """)
    }
    func open() throws -> MessagesDB {
        run("COMMIT")
        let d = MessagesDB(path: path)
        try d.open()
        return d
    }
}

@Suite struct MessagesDBTests {
    @Test func activeGroupDoesNotHideOtherConversations() throws {
        let f = FakeDB()
        f.chat(1, handles: ["+5511987654321"]); f.chat(2, group: true, handles: ["a\u{40}x.com", "b\u{40}x.com"])
        f.message(1, "oi", ago: 5000, read: false)
        for i in 0..<1200 { f.message(2, "m\(i)", ago: 4000 - Double(i)) }
        let chats = try f.open().conversations()
        #expect(chats.map(\.id) == [2, 1])
        #expect(chats[0].snippet == "m1199")
        #expect(chats[0].isGroup && chats[0].participants == ["a\u{40}x.com", "b\u{40}x.com"])
        #expect(chats[1].unread == 1)
        #expect(chats[1].participants == ["+5511987654321"])
    }

    @Test func sortingUsesDateRatherThanDatabaseArrivalOrder() throws {
        let f = FakeDB()
        f.chat(1); f.chat(2)
        f.message(1, "nova", ago: 10)
        f.message(2, "recente", ago: 100)
        // Synced from iCloud later, but old.
        let last = f.message(1, "antiga", ago: 90_000)
        let db = try f.open()
        let chats = try db.conversations()
        #expect(chats.map(\.id) == [1, 2])
        #expect(chats[0].snippet == "nova")
        #expect(chats[0].lastRowID == last)
        #expect(try db.messages(chat: 1).map(\.text) == ["antiga", "nova"])
    }

    @Test func unreadCountsIgnoreOldViewsAndReactions() throws {
        let f = FakeDB()
        f.chat(1)
        f.message(1, "velha", ago: 8 * 86400, read: false)
        let a = f.message(1, "a", ago: 300, read: false)
        f.message(1, "b", ago: 200, read: false)
        f.message(1, "Gostou", ago: 100, read: false, reaction: true)
        f.message(1, "minha", ago: 50, fromMe: true, read: false)
        let db = try f.open()
        #expect(try db.conversations()[0].unread == 2)
        db.seen[1] = a
        let c = try db.conversations()[0]
        #expect(c.unread == 1)
        #expect(c.snippet == "minha" && c.fromMe)
    }

    @Test func attachmentAndUnreadableBodyAreHandled() throws {
        let f = FakeDB()
        f.chat(1); f.chat(2); f.chat(3)
        f.message(1, nil, ago: 10, attachment: true)
        f.message(2, "legível", ago: 30)
        f.message(2, nil, ago: 20, body: Data([1, 2, 3]))
        f.message(3, nil, ago: 5, body: Data([1, 2, 3]))
        let chats = try f.open().conversations()
        #expect(chats.map(\.id) == [1, 2])
        #expect(chats.map(\.snippet) == ["Attachment", "legível"])
    }

    @Test func attachmentsReactionsRepliesAndFailuresAreHandled() throws {
        let f = FakeDB()
        f.chat(1); f.chat(2)
        let photo = f.message(1, nil, ago: 500)
        f.attach(photo, "foto.jpg", mime: "image/jpeg")
        f.attach(photo, "escondido.jpg", mime: "image/jpeg", hidden: true)
        let link = f.message(1, "https://exemplo.com", ago: 400)
        f.attach(link, "x.pluginPayloadAttachment", mime: "")
        let answer = f.message(1, "respondendo", ago: 300)
        f.run("UPDATE message SET thread_originator_guid = 'G\(photo)' WHERE ROWID = \(answer)")
        let failed = f.message(1, "não foi", ago: 200, fromMe: true)
        f.run("UPDATE message SET error = 22 WHERE ROWID = \(failed)")
        let love = f.message(1, "Amou uma foto", ago: 100, reaction: true)
        f.run("UPDATE message SET associated_message_guid = 'p:0/G\(photo)' WHERE ROWID = \(love)")
        // A voice note is the other conversation's last message, followed by a reaction.
        let voice = f.message(2, nil, ago: 60)
        f.attach(voice, "Audio Message.caf", mime: "", uti: "com.apple.coreaudio-format")
        f.message(2, "Gostou", ago: 50, reaction: true)

        let db = try f.open()
        let m = try db.messages(chat: 1)
        #expect(m.map(\.text) == ["", "https://exemplo.com", "respondendo", "não foi"])
        #expect(m[0].attachments.map(\.name) == ["foto.jpg"])
        #expect(m[0].attachments[0].kind == .image)
        #expect(m[0].attachments[0].url?.path == f.dir.path("Attachments/foto.jpg"))
        #expect(m[0].reactions == [Reaction(emoji: "❤️", count: 1, mine: false)])
        #expect(m[1].attachments.isEmpty)
        #expect(m[2].replyTo == ReplyQuote(text: "Photo", fromMe: false, sender: nil))
        #expect(m[3].failed && !m[2].failed)
        #expect(try db.conversations().map(\.snippet) == ["Audio", "não foi"])
        #expect(try db.incoming(after: 0).first?.text == "Photo")
    }

    @Test func incomingMessagesFollowARow() throws {
        let f = FakeDB()
        f.chat(1)
        let a = f.message(1, "a", ago: 30)
        f.message(1, "minha", ago: 20, fromMe: true)
        f.message(1, "b", ago: 10)
        let db = try f.open()
        #expect(try db.incoming(after: a).map(\.text) == ["b"])
        #expect(try db.maxRowID() == 3)
    }

    @Test func listLimitIsApplied() throws {
        let f = FakeDB()
        for i in 1...12 { f.chat(Int64(i)); f.message(Int64(i), "x", ago: Double(i)) }
        #expect(try f.open().conversations(limit: 5).map(\.id) == [1, 2, 3, 4, 5])
    }

    @Test func missingDatabaseIsDenied() {
        #expect(throws: MessagesDB.Failure.self) { try MessagesDB(path: "/nao/existe.db").open() }
    }

    @Test func richBodyIsDecoded() {
        func body(_ s: String) -> Data {
            let u = Data(s.utf8)
            var d = Data("streamtyped..NSString".utf8) + Data([0x01, 0x94, 0x84, 0x01, 0x2B])
            if u.count < 0x81 { d.append(UInt8(u.count)) } else { d.append(contentsOf: [0x81, UInt8(u.count & 0xFF), UInt8(u.count >> 8)]) }
            return d + u + Data([0x86])
        }
        #expect(MessagesDB.decodeAttributedBody(body("Olá 👋")) == "Olá 👋")
        let long = String(repeating: "ação ", count: 200)
        #expect(MessagesDB.decodeAttributedBody(body(long)) == long)
        #expect(MessagesDB.decodeAttributedBody(Data("NSString".utf8)) == nil)
        #expect(MessagesDB.decodeAttributedBody(body("cortado").dropLast(5)) == nil)
        #expect(MessagesDB.decodeAttributedBody(Data()) == nil)
    }
}

/// Read-only check of the real database, counts only: BEIRAL_BENCH=1 swift test --filter MessagesReal
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BEIRAL_BENCH"] != nil)) struct MessagesRealTests {
    @Test func realDatabaseIsReadable() throws {
        let db = MessagesDB()
        try db.open()
        for limit in [100, 10_000] {
            let t = Date()
            let chats = try db.conversations(limit: limit)
            print("limit \(limit): \(chats.count) conversations, \(chats.reduce(0) { $0 + $1.unread }) unread, \(Date().timeIntervalSince(t)) s")
            #expect(zip(chats, chats.dropFirst()).allSatisfy { $0.date >= $1.date })
            #expect(chats.allSatisfy { !$0.snippet.isEmpty && !$0.participants.isEmpty })
        }
        var files = 0, found = 0, reactions = 0, quotes = 0
        let t = Date()
        for chat in try db.conversations(limit: 10_000) {
            for m in try db.messages(chat: chat.id) {
                files += m.attachments.count
                found += m.attachments.filter { $0.url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }.count
                reactions += m.reactions.count
                quotes += m.replyTo == nil ? 0 : 1
            }
        }
        print("attachments: \(files) (\(found) on disk), reactions: \(reactions), replies: \(quotes), \(Date().timeIntervalSince(t)) s")
    }
}
