import Foundation

/// Service used for a new conversation.
enum SendService: String, CaseIterable, Identifiable {
    case iMessage, SMS
    var id: String { rawValue }
}

/// The contents of "To:", ready for Messages.
enum Recipient {
    /// Lowercase email or phone number with "+country code". Without a country code, a 10- or 11-digit number is
    /// treated as Brazilian with an area code. `nil` if the recipient cannot be determined (bare name, number without
    /// area code).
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
        // Short service number.
        if (3...6).contains(digits.count) { return digits }
        if digits.hasPrefix("0") { digits.removeFirst() }
        switch digits.count {
        case 10, 11: return "+55" + digits
        case 12 where digits.hasPrefix("55"), 13 where digits.hasPrefix("55"): return "+" + digits
        default: return nil
        }
    }

    /// A recipient that can be messaged. Short numbers are valid only for existing conversations: "9876" could just be
    /// the start of a phone number.
    static func resolve(_ input: String, in chats: [ChatSummary]) -> String? {
        guard let handle = normalize(input) else { return nil }
        let short = !handle.contains("@") && !handle.hasPrefix("+")
        return short && existingChat(handle, in: chats) == nil ? nil : handle
    }

    /// The existing one-to-one conversation with this person (full number, not just the ending).
    static func existingChat(_ handle: String, in chats: [ChatSummary]) -> ChatSummary? {
        chats.first { chat in
            guard !chat.isGroup else { return false }
            if handle.contains("@") { return chat.identifier.caseInsensitiveCompare(handle) == .orderedSame }
            guard let a = PhoneNumber(handle), let b = PhoneNumber(chat.identifier) else { return chat.identifier == handle }
            return a.match(b) >= 2
        }
    }
}

/// Send through Messages (AppleScript). Text or file, to an existing conversation or a new recipient.
struct Outgoing: Equatable {
    /// `attachment` is a user file copied before sending; `file` is already in a folder Messages can read.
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

    /// `nil` = Messages accepted the send. With a test database, nothing is sent: the script is only recorded beside
    /// it.
    func run() -> String? {
        if case .attachment(let url) = content {
            AttachmentStaging.sweep()
            guard let copy = try? AttachmentStaging.stage(url) else { return String(localized: "Couldn’t read the chosen file.") }
            let error = Outgoing(content: .file(copy), target: target).run()
            // Not sent: no reason to keep the copy.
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
