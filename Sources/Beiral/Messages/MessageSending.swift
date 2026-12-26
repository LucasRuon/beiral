import Foundation

/// Por onde sai uma conversa nova.
enum SendService: String, CaseIterable, Identifiable {
    case iMessage, SMS
    var id: String { rawValue }
}

/// O que foi digitado em "Para:", pronto para o app Mensagens.
enum Recipient {
    /// E-mail em minúsculas ou telefone com "+código do país". Sem código, um número de 10 ou 11 dígitos é
    /// tratado como brasileiro com DDD. `nil` quando não dá para saber para quem vai (nome solto, número sem DDD).
    static func normalize(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("@") {
            let parts = text.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."), !parts[1].hasSuffix("."),
                  !text.contains(where: \.isWhitespace) else { return nil }
            return text.lowercased()
        }
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber || " ()-+.\u{00A0}".contains($0) }) else { return nil }
        var digits = text.filter(\.isNumber)
        if text.hasPrefix("+") { return (8...15).contains(digits.count) ? "+" + digits : nil }
        // Número curto de serviço.
        if (3...6).contains(digits.count) { return digits }
        if digits.hasPrefix("0") { digits.removeFirst() }
        switch digits.count {
        case 10, 11: return "+55" + digits
        case 12 where digits.hasPrefix("55"), 13 where digits.hasPrefix("55"): return "+" + digits
        default: return nil
        }
    }

    /// O destinatário a quem dá para enviar. Um número curto só vale com conversa existente: "9876" pode ser
    /// só o começo de um telefone.
    static func resolve(_ input: String, in chats: [ChatSummary]) -> String? {
        guard let handle = normalize(input) else { return nil }
        let short = !handle.contains("@") && !handle.hasPrefix("+")
        return short && existingChat(handle, in: chats) == nil ? nil : handle
    }

    /// A conversa individual que já existe com esta pessoa (o número completo, não só o final).
    static func existingChat(_ handle: String, in chats: [ChatSummary]) -> ChatSummary? {
        chats.first { chat in
            guard !chat.isGroup else { return false }
            if handle.contains("@") { return chat.identifier.caseInsensitiveCompare(handle) == .orderedSame }
            guard let a = PhoneNumber(handle), let b = PhoneNumber(chat.identifier) else { return chat.identifier == handle }
            return a.match(b) >= 2
        }
    }
}

/// Envio pelo app Mensagens (AppleScript). Texto ou arquivo, para uma conversa que existe ou um destinatário novo.
struct Outgoing: Equatable {
    /// `attachment` é um arquivo seu, copiado antes de sair; `file` já está numa pasta que o Mensagens lê.
    enum Content: Equatable { case text(String), file(URL), attachment(URL) }
    enum Target: Equatable { case chat(guid: String), new(handle: String, service: SendService) }
    let content: Content
    let target: Target

    var script: String {
        func lit(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let what = switch content {
        case .text(let t): lit(t)
        case .file(let url), .attachment(let url): "(POSIX file \(lit(url.path)))"
        }
        let to: [String] = switch target {
        case .chat(let guid):
            ["send \(what) to chat id \(lit(guid))"]
        case .new(let handle, let service):
            ["set theAccount to first account whose service type = \(service.rawValue)",
             "send \(what) to participant \(lit(handle)) of theAccount"]
        }
        return "tell application \"Messages\"\n" + to.map { "    " + $0 + "\n" }.joined() + "end tell"
    }

    /// `nil` = o Mensagens aceitou. Com um banco de teste nada é enviado: o script só é anotado ao lado dele.
    func run() -> String? {
        if case .attachment(let url) = content {
            AttachmentStaging.sweep()
            guard let copy = try? AttachmentStaging.stage(url) else { return String(localized: "Couldn’t read the chosen file.") }
            let error = Outgoing(content: .file(copy), target: target).run()
            // Não saiu: a cópia não tem por que ficar.
            if error != nil { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
            return error
        }
        if MessagesDB.isTestDatabase {
            let log = URL(fileURLWithPath: MessagesDB.defaultPath).deletingLastPathComponent().appendingPathComponent("envios.log")
            let old = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            try? (old + script + "\n\n").write(to: log, atomically: true, encoding: .utf8)
            return nil
        }
        guard let script = NSAppleScript(source: script) else { return String(localized: "Couldn’t prepare the message.") }
        var info: NSDictionary?
        script.executeAndReturnError(&info)
        guard let info else { return nil }
        let code = (info[NSAppleScript.errorNumber] as? Int) ?? 0
        if code == -1743 { return String(localized: "Allow Beiral to control the Messages app in System Settings > Privacy & Security > Automation.") }
        return (info[NSAppleScript.errorMessage] as? String) ?? String(localized: "Couldn’t send.")
    }
}
