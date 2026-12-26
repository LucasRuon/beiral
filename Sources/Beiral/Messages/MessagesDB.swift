import Foundation
import SQLite3

struct ChatSummary: Identifiable, Equatable {
    let id: Int64
    let guid: String
    let identifier: String
    let displayName: String
    let isGroup: Bool
    let service: String
    var participants: [String]
    var snippet: String
    var fromMe: Bool
    var date: Date
    var unread: Int
    var lastRowID: Int64
}

struct ChatMessage: Identifiable, Equatable {
    let id: Int64
    let text: String
    let fromMe: Bool
    let date: Date
    /// Identificador de quem enviou (telefone ou e-mail), útil em grupos.
    let sender: String?
    var guid = ""
    var attachments: [MessageAttachment] = []
    var reactions: [Reaction] = []
    var replyTo: ReplyQuote? = nil
    /// Saiu daqui e o Mensagens registrou erro de entrega.
    var failed = false
}

extension ChatMessage {
    fileprivate func with(text: String) -> ChatMessage {
        ChatMessage(id: id, text: text, fromMe: fromMe, date: date, sender: sender, guid: guid,
                    attachments: attachments, reactions: reactions, replyTo: replyTo, failed: failed)
    }
}

/// Mensagem recém-chegada, para virar Live Activity.
struct IncomingMessage {
    let rowID: Int64
    let chatGuid: String
    let chatID: Int64
    let text: String
    let sender: String
    var date = Date()
}

/// Leitura somente leitura do banco do app Mensagens (`~/Library/Messages/chat.db`).
/// Exige "Acesso total ao disco" para o Beiral; sem ele, `open` falha e a interface pede a permissão.
final class MessagesDB: @unchecked Sendable {
    /// `BEIRAL_MESSAGES_DB` (só com BEIRAL_DEBUG=1) aponta para um banco de teste com dados de mentira.
    static let defaultPath: String = {
        let env = ProcessInfo.processInfo.environment
        if env["BEIRAL_DEBUG"] != nil, let p = env["BEIRAL_MESSAGES_DB"] { return p }
        return NSHomeDirectory() + "/Library/Messages/chat.db"
    }()

    /// Banco de mentira em uso: nada é enviado nem gravado fora da pasta dele.
    static let isTestDatabase = defaultPath != NSHomeDirectory() + "/Library/Messages/chat.db"

    enum Failure: Error { case denied, sql(String) }

    private let path: String
    private var db: OpaquePointer?
    /// Stands for a message whose only content is an attachment with nothing to show.
    var attachmentPlaceholder = String(localized: "Attachment")
    /// Última mensagem já vista no notch, por conversa (o app Mensagens só marca como lida quando você lê nele).
    /// Só é usado na fila do `MessagesStore`.
    var seen: [Int64: Int64] = [:]

    init(path: String = MessagesDB.defaultPath) { self.path = path }

    deinit { if let db { sqlite3_close(db) } }

    func open() throws {
        if db != nil { return }
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw Failure.denied
        }
        sqlite3_busy_timeout(handle, 1000)
        // O erro de permissão só aparece na primeira leitura de verdade.
        var st: OpaquePointer?
        if sqlite3_prepare_v2(handle, "SELECT MAX(ROWID) FROM message", -1, &st, nil) != SQLITE_OK {
            sqlite3_finalize(st); sqlite3_close(handle)
            throw Failure.denied
        }
        sqlite3_finalize(st)
        db = handle
    }

    func close() { if let db { sqlite3_close(db) }; db = nil }

    // MARK: Consultas

    /// Pasta do banco: os anexos ficam em `Attachments/` dentro dela.
    private var base: URL { URL(fileURLWithPath: path).deletingLastPathComponent() }

    func maxRowID() throws -> Int64 {
        try query("SELECT COALESCE(MAX(ROWID),0) FROM message") { sqlite3_column_int64($0, 0) }.first ?? 0
    }

    private static let chatColumns = "c.ROWID, c.guid, c.chat_identifier, COALESCE(c.display_name,''), c.style, COALESCE(c.service_name,'')"
    private static let visible = "m.associated_message_type = 0 AND m.item_type = 0 AND m.is_system_message = 0"

    /// Tem o que mostrar: texto, corpo rico ou anexo.
    private static let hasContent = "(COALESCE(m.text,'') <> '' OR m.attributedBody IS NOT NULL OR m.cache_has_attachments = 1)"

    /// Conversas mais recentes, da mais nova para a mais antiga.
    /// A última mensagem é procurada conversa por conversa (pelo índice de `chat_message_join`), então um grupo
    /// movimentado não empurra as outras para fora da lista.
    func conversations(limit: Int = 100) throws -> [ChatSummary] {
        // Conversations whose last item is just an attachment: their line is described from the message itself.
        var attachmentOnly: Set<Int64> = []
        var result: [ChatSummary] = try query("""
            SELECT \(Self.chatColumns), m.ROWID, m.text, m.attributedBody, m.is_from_me, m.date, m.cache_has_attachments,
                   (SELECT MAX(j.message_id) FROM chat_message_join j WHERE j.chat_id = c.ROWID)
            FROM chat c
            JOIN message m ON m.ROWID = (
                SELECT j.message_id FROM chat_message_join j JOIN message m ON m.ROWID = j.message_id
                WHERE j.chat_id = c.ROWID AND \(Self.visible) AND \(Self.hasContent)
                ORDER BY j.message_date DESC, j.message_id DESC LIMIT 1)
            ORDER BY m.date DESC, m.ROWID DESC LIMIT ?
            """, bind: { sqlite3_bind_int64($0, 1, Int64(limit)) }) { st in
            let text = Self.text(st, 7, 8)
            let onlyAttachment = text.isEmpty && sqlite3_column_int(st, 11) != 0
            if onlyAttachment { attachmentOnly.insert(sqlite3_column_int64(st, 0)) }
            return ChatSummary(
                id: sqlite3_column_int64(st, 0), guid: Self.str(st, 1), identifier: Self.str(st, 2), displayName: Self.str(st, 3),
                isGroup: sqlite3_column_int(st, 4) == 43, service: Self.str(st, 5), participants: [],
                snippet: onlyAttachment ? attachmentPlaceholder : text,
                fromMe: sqlite3_column_int(st, 9) != 0, date: Self.date(sqlite3_column_int64(st, 10)),
                unread: 0, lastRowID: sqlite3_column_int64(st, 12))
        }
        guard !result.isEmpty else { return [] }
        // Só anexo: diz o que é ("Foto", "Áudio").
        for i in result.indices where attachmentOnly.contains(result[i].id) {
            if let last = try messages(chat: result[i].id, limit: 1).last { result[i].snippet = Self.summary(last.text, last.attachments, placeholder: attachmentPlaceholder) }
        }
        // Raro: o corpo rico da última mensagem não tem texto legível. Usa a anterior que tiver.
        for i in result.indices where result[i].snippet.isEmpty {
            guard let last = try messages(chat: result[i].id, limit: 20).last else { continue }
            result[i].snippet = Self.summary(last.text, last.attachments, placeholder: attachmentPlaceholder); result[i].fromMe = last.fromMe; result[i].date = last.date
        }
        result.removeAll { $0.snippet.isEmpty }
        let index = Dictionary(uniqueKeysWithValues: result.enumerated().map { ($1.id, $0) })

        // Não lidas dos últimos 7 dias que ainda não foram vistas no notch.
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        let unread: [(chat: Int64, row: Int64, date: Date)] = try query("""
            SELECT j.chat_id, m.ROWID, m.date FROM message m JOIN chat_message_join j ON j.message_id = m.ROWID
            WHERE m.is_read = 0 AND m.is_from_me = 0 AND \(Self.visible) AND \(Self.hasContent)
            """) { (sqlite3_column_int64($0, 0), sqlite3_column_int64($0, 1), Self.date(sqlite3_column_int64($0, 2))) }
        for u in unread where u.date > cutoff && u.row > (seen[u.chat] ?? 0) {
            if let i = index[u.chat] { result[i].unread += 1 }
        }

        // Participantes (para o título de conversas sem nome e para resolver contatos).
        let ids = result.map { String($0.id) }.joined(separator: ",")
        let parts: [(Int64, String)] = try query("""
            SELECT chj.chat_id, h.id FROM chat_handle_join chj JOIN handle h ON h.ROWID = chj.handle_id
            WHERE chj.chat_id IN (\(ids)) ORDER BY chj.chat_id, h.ROWID
            """) { (sqlite3_column_int64($0, 0), Self.str($0, 1)) }
        for (chat, handle) in parts {
            if let i = index[chat] { result[i].participants.append(handle) }
        }
        return result
    }

    /// Últimas mensagens de uma conversa, em ordem cronológica, com anexos, reações e a que cada uma responde.
    func messages(chat: Int64, limit: Int = 60) throws -> [ChatMessage] {
        var files: Set<Int64> = []
        var replies: [Int64: String] = [:]
        var oldest = Int64.max
        var rows: [ChatMessage] = try query("""
            SELECT m.ROWID, m.text, m.attributedBody, m.is_from_me, m.date, m.cache_has_attachments, h.id,
                   m.guid, m.thread_originator_guid, m.error, j.message_date
            FROM message m
            JOIN chat_message_join j ON j.message_id = m.ROWID
            LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE j.chat_id = ? AND \(Self.visible)
            ORDER BY j.message_date DESC, j.message_id DESC LIMIT \(limit)
            """, bind: { sqlite3_bind_int64($0, 1, chat) }) { st in
            let id = sqlite3_column_int64(st, 0)
            let text = Self.text(st, 1, 2)
            if sqlite3_column_int(st, 5) != 0 { files.insert(id) } else if text.isEmpty { return nil }
            let origin = Self.str(st, 8)
            if !origin.isEmpty { replies[id] = origin }
            oldest = min(oldest, sqlite3_column_int64(st, 10))
            let fromMe = sqlite3_column_int(st, 3) != 0
            return ChatMessage(id: id, text: text, fromMe: fromMe, date: Self.date(sqlite3_column_int64(st, 4)),
                               sender: sqlite3_column_type(st, 6) == SQLITE_NULL ? nil : Self.str(st, 6),
                               guid: Self.str(st, 7), failed: fromMe && sqlite3_column_int(st, 9) != 0)
        }
        rows.reverse()
        guard !rows.isEmpty else { return [] }

        let attached = try attachments(of: files)
        let quotes = try quotes(Set(replies.values))
        // Reações só podem ser posteriores à mensagem: não precisa varrer a conversa inteira.
        let reactions = ReactionEvent.summarize(try reactionEvents(chat: chat, since: oldest))
        for i in rows.indices {
            let id = rows[i].id
            rows[i].attachments = attached[id] ?? []
            // Só havia anexo escondido (prévia de link) ou ele sumiu do banco.
            if rows[i].text.isEmpty, rows[i].attachments.isEmpty { rows[i] = rows[i].with(text: attachmentPlaceholder) }
            rows[i].reactions = reactions[rows[i].guid] ?? []
            if let origin = replies[id] { rows[i].replyTo = quotes[origin] }
        }
        return rows
    }

    /// Anexos visíveis das mensagens pedidas. Os escondidos e as prévias de link ficam de fora.
    private func attachments(of ids: Set<Int64>) throws -> [Int64: [MessageAttachment]] {
        guard !ids.isEmpty else { return [:] }
        let base = self.base, placeholder = attachmentPlaceholder
        let rows: [(Int64, MessageAttachment)] = try query("""
            SELECT j.message_id, a.ROWID, COALESCE(a.filename,''), COALESCE(a.transfer_name,''), COALESCE(a.mime_type,''),
                   COALESCE(a.uti,'')
            FROM message_attachment_join j JOIN attachment a ON a.ROWID = j.attachment_id
            WHERE j.message_id IN (\(ids.map(String.init).joined(separator: ","))) AND COALESCE(a.hide_attachment,0) = 0
            ORDER BY j.message_id, a.ROWID
            """) { st in
            let filename = Self.str(st, 2)
            var name = Self.str(st, 3)
            if name.isEmpty { name = (filename as NSString).lastPathComponent }
            if name.hasSuffix(".pluginPayloadAttachment") { return nil }
            return (sqlite3_column_int64(st, 0),
                    MessageAttachment(id: sqlite3_column_int64(st, 1), url: MessageAttachment.resolve(filename, base: base),
                                      name: name.isEmpty ? placeholder : name,
                                      kind: MessageAttachment.kind(mime: Self.str(st, 4), uti: Self.str(st, 5), name: name)))
        }
        return rows.reduce(into: [:]) { $0[$1.0, default: []].append($1.1) }
    }

    private func reactionEvents(chat: Int64, since: Int64) throws -> [ReactionEvent] {
        try query("""
            SELECT m.associated_message_guid, m.associated_message_type, m.associated_message_emoji, m.is_from_me, COALESCE(h.id,'?')
            FROM chat_message_join j JOIN message m ON m.ROWID = j.message_id
            LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE j.chat_id = ? AND j.message_date >= ? AND m.associated_message_type BETWEEN 2000 AND 3999
            ORDER BY j.message_date, j.message_id
            """, bind: { sqlite3_bind_int64($0, 1, chat); sqlite3_bind_int64($0, 2, since) }) { st in
            ReactionEvent(target: ReactionEvent.target(from: Self.str(st, 0)), type: Int(sqlite3_column_int(st, 1)),
                          emoji: sqlite3_column_type(st, 2) == SQLITE_NULL ? nil : Self.str(st, 2),
                          sender: sqlite3_column_int(st, 3) != 0 ? "" : Self.str(st, 4))
        }
    }

    /// As mensagens respondidas, que podem ser bem mais antigas que o trecho mostrado.
    private func quotes(_ guids: Set<String>) throws -> [String: ReplyQuote] {
        guard !guids.isEmpty else { return [:] }
        var files: [Int64: String] = [:]
        let marks = guids.map { _ in "?" }.joined(separator: ",")
        let rows: [(String, Int64, ReplyQuote)] = try query("""
            SELECT m.guid, m.ROWID, m.text, m.attributedBody, m.is_from_me, m.cache_has_attachments, h.id
            FROM message m LEFT JOIN handle h ON h.ROWID = m.handle_id WHERE m.guid IN (\(marks))
            """, bind: { st in
            for (i, g) in guids.enumerated() { sqlite3_bind_text(st, Int32(i + 1), g, -1, Self.transient) }
        }) { st in
            let text = Self.text(st, 2, 3)
            if text.isEmpty, sqlite3_column_int(st, 5) != 0 { files[sqlite3_column_int64(st, 1)] = Self.str(st, 0) }
            return (Self.str(st, 0), sqlite3_column_int64(st, 1),
                    ReplyQuote(text: text, fromMe: sqlite3_column_int(st, 4) != 0,
                               sender: sqlite3_column_type(st, 6) == SQLITE_NULL ? nil : Self.str(st, 6)))
        }
        let attached = try attachments(of: Set(files.keys))
        return Dictionary(rows.map { guid, id, q in
            (guid, q.text.isEmpty ? ReplyQuote(text: Self.summary("", attached[id] ?? [], placeholder: attachmentPlaceholder), fromMe: q.fromMe, sender: q.sender) : q)
        }, uniquingKeysWith: { a, _ in a })
    }

    /// O que representa a mensagem numa linha só.
    static func summary(_ text: String, _ attachments: [MessageAttachment],
                        placeholder: String = String(localized: "Attachment")) -> String {
        if !text.isEmpty, !(text == placeholder && !attachments.isEmpty) { return text }
        guard let first = attachments.first else { return placeholder }
        return attachments.count > 1 ? String(localized: "\(attachments.count) attachments") : first.kind.label
    }

    /// O que identifica a conversa na lista de silenciadas do app Mensagens.
    func muteInfo(chat: Int64) throws -> MutedChats.Info {
        try query("SELECT chat_identifier, guid, group_id, properties FROM chat WHERE ROWID = ?",
                  bind: { sqlite3_bind_int64($0, 1, chat) }) { st in
            var data: Data?
            if sqlite3_column_type(st, 3) == SQLITE_BLOB, let p = sqlite3_column_blob(st, 3) {
                data = Data(bytes: p, count: Int(sqlite3_column_bytes(st, 3)))
            }
            return MutedChats.Info(identifier: Self.str(st, 0), guid: Self.str(st, 1), groupID: Self.str(st, 2),
                                   flag: MutedChats.flag(properties: data))
        }.first ?? MutedChats.Info()
    }

    /// Tira as das conversas com "Ocultar Alertas". Se não der para conferir, a mensagem avisa como antes.
    func audible(_ messages: [IncomingMessage], muted list: [String: Any]) -> [IncomingMessage] {
        var cache: [Int64: Bool] = [:]
        return messages.filter { m in
            if let muted = cache[m.chatID] { return !muted }
            let muted = (try? muteInfo(chat: m.chatID)).map { MutedChats.isMuted($0, list: list) } ?? false
            cache[m.chatID] = muted
            return !muted
        }
    }

    /// Mensagens recebidas depois de `rowID`.
    func incoming(after rowID: Int64) throws -> [IncomingMessage] {
        var files: Set<Int64> = []
        let rows: [IncomingMessage] = try query("""
            SELECT m.ROWID, c.guid, c.ROWID, m.text, m.attributedBody, m.cache_has_attachments, COALESCE(h.id,''), m.date
            FROM message m
            JOIN chat_message_join j ON j.message_id = m.ROWID
            JOIN chat c ON c.ROWID = j.chat_id
            LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE m.ROWID > ? AND m.is_from_me = 0 AND \(Self.visible)
            ORDER BY m.ROWID
            """, bind: { sqlite3_bind_int64($0, 1, rowID) }) { st in
            let text = Self.text(st, 3, 4)
            if sqlite3_column_int(st, 5) != 0 { if text.isEmpty { files.insert(sqlite3_column_int64(st, 0)) } }
            else if text.isEmpty { return nil }
            return IncomingMessage(rowID: sqlite3_column_int64(st, 0), chatGuid: Self.str(st, 1),
                                   chatID: sqlite3_column_int64(st, 2), text: text, sender: Self.str(st, 6),
                                   date: Self.date(sqlite3_column_int64(st, 7)))
        }
        let attached = try attachments(of: files)
        return rows.map { m in
            m.text.isEmpty ? IncomingMessage(rowID: m.rowID, chatGuid: m.chatGuid, chatID: m.chatID,
                                             text: Self.summary("", attached[m.rowID] ?? [], placeholder: attachmentPlaceholder), sender: m.sender, date: m.date) : m
        }
    }

    // MARK: SQLite

    private func query<T>(_ sql: String, bind: ((OpaquePointer) -> Void)? = nil, row: (OpaquePointer) -> T?) throws -> [T] {
        guard let db else { throw Failure.denied }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else {
            throw Failure.sql(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(st) }
        bind?(st)
        var out: [T] = []
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_ROW { if let v = row(st) { out.append(v) } }
            else if rc == SQLITE_DONE { break }
            else { throw Failure.sql(String(cString: sqlite3_errmsg(db))) }
        }
        return out
    }

    /// SQLite copia o texto na hora (SQLITE_TRANSIENT).
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static func str(_ st: OpaquePointer, _ i: Int32) -> String {
        sqlite3_column_text(st, i).map { String(cString: $0) } ?? ""
    }

    /// Texto da mensagem: coluna `text` ou, quando vazia (macOS recente), o corpo em `attributedBody`.
    private static func text(_ st: OpaquePointer, _ textCol: Int32, _ bodyCol: Int32) -> String {
        var t = str(st, textCol)
        if t.isEmpty, sqlite3_column_type(st, bodyCol) == SQLITE_BLOB, let p = sqlite3_column_blob(st, bodyCol) {
            let data = Data(bytes: p, count: Int(sqlite3_column_bytes(st, bodyCol)))
            t = decodeAttributedBody(data) ?? ""
        }
        // U+FFFC marca onde há um anexo no meio do texto.
        return t.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Datas do Messages: nanossegundos desde 2001-01-01.
    private static func date(_ raw: Int64) -> Date {
        let seconds = raw > 10_000_000_000 ? Double(raw) / 1_000_000_000 : Double(raw)
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    /// Extrai a string de um NSAttributedString serializado (typedstream): depois de "NSString" vem
    /// um marcador `+` e o tamanho (1 byte, ou 0x81 + 2 bytes, ou 0x82 + 4 bytes) e depois o UTF-8.
    static func decodeAttributedBody(_ data: Data) -> String? {
        let b = [UInt8](data)
        let marker = Array("NSString".utf8)
        guard b.count > marker.count else { return nil }
        var start: Int?
        for i in 0...(b.count - marker.count) where b[i] == marker[0] && Array(b[i..<i + marker.count]) == marker {
            start = i + marker.count; break
        }
        guard var i = start else { return nil }
        let limit = min(b.count, i + 10)
        while i < limit, b[i] != 0x2B { i += 1 }
        guard i < limit else { return nil }
        i += 1
        guard i < b.count else { return nil }
        var len = Int(b[i]); i += 1
        if len == 0x81 {
            guard i + 2 <= b.count else { return nil }
            len = Int(b[i]) | Int(b[i + 1]) << 8; i += 2
        } else if len == 0x82 {
            guard i + 4 <= b.count else { return nil }
            len = Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24; i += 4
        }
        guard len > 0, i + len <= b.count else { return nil }
        return String(decoding: b[i..<i + len], as: UTF8.self)
    }
}
