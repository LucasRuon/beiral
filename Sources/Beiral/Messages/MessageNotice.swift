import Foundation

/// How a new message appears in the closed notch.
enum MessageStyle: String, CaseIterable, Identifiable {
    case card, compact
    var id: String { rawValue }
    var title: String { self == .card ? String(localized: "Card") : String(localized: "Compact") }

    static let durations = [5, 10, 15]

    /// Seconds in the notch: only the three values from Settings.
    static func duration(_ stored: Int) -> TimeInterval { TimeInterval(durations.contains(stored) ? stored : 10) }
}

/// What the message notice needs beyond the title and text.
struct MessageNotice: Equatable {
    let chat: Int64
    /// Sender (phone number or email), for the Contacts photo.
    let handle: String
    var group = false
    var date = Date()
    /// Other messages that arrived together.
    var more = 0
}

/// "Hide Alerts" in Messages: conversations muted there do not trigger notices here.
enum MutedChats {
    static let domain = "com.apple.MobileSMS.CKDNDList"
    static let key = "CKDNDListKey"

    struct Info: Equatable {
        var identifier = ""
        var guid = ""
        var groupID = ""
        /// `ignoreAlertsFlag` in conversation properties (older macOS versions store it there).
        var flag = false
    }

    /// The list stores the identifier (or group ID) and when muting expires.
    static func isMuted(_ chat: Info, list: [String: Any], now: Date = Date()) -> Bool {
        if chat.flag { return true }
        let wanted = Set([chat.identifier, chat.guid, chat.groupID].filter { !$0.isEmpty }.map { $0.lowercased() })
        return list.contains { name, value in
            guard wanted.contains(name.lowercased()) else { return false }
            if let until = value as? Date { return until > now }
            return true
        }
    }

    static func flag(properties: Data?) -> Bool {
        guard let properties,
              let plist = try? PropertyListSerialization.propertyList(from: properties, format: nil) as? [String: Any] else { return false }
        return (plist["ignoreAlertsFlag"] as? Bool) ?? false
    }

    /// Reread on every call (Messages writes when muting is toggled). With a test database, the file is
    /// `silenciadas.plist` beside it.
    static func current() -> [String: Any] {
        if MessagesDB.isTestDatabase {
            let file = URL(fileURLWithPath: MessagesDB.defaultPath).deletingLastPathComponent().appendingPathComponent("silenciadas.plist")
            return (NSDictionary(contentsOf: file) as? [String: Any]) ?? [:]
        }
        CFPreferencesAppSynchronize(domain as CFString)
        return (CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? [String: Any]) ?? [:]
    }
}

/// User-selected attachment. Messages reads only a few folders (a file in Downloads would silently fail): send a
/// copy from Pictures/Beiral, deleted after one day like voice notes.
enum AttachmentStaging {
    static var folder: URL { VoiceRecorder.folder.appendingPathComponent("Anexos", isDirectory: true) }

    /// An existing file that can be sent (not a folder or package).
    static func isSendable(_ url: URL) -> Bool {
        var dir: ObjCBool = false
        return url.isFileURL && FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) && !dir.boolValue
    }

    static func stage(_ url: URL, into folder: URL = folder) throws -> URL {
        // One folder per send: the recipient gets the full filename.
        let dir = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let copy = dir.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.copyItem(at: url.resolvingSymlinksInPath(), to: copy)
        return copy
    }

    static func sweep(_ folder: URL = folder, olderThan age: TimeInterval = 86400) {
        let fm = FileManager.default
        for dir in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            guard UUID(uuidString: dir.lastPathComponent) != nil,
                  let date = (try? dir.resourceValues(forKeys: [.creationDateKey]))?.creationDate,
                  Date().timeIntervalSince(date) > age else { continue }
            try? fm.removeItem(at: dir)
        }
        if (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty == true { try? fm.removeItem(at: folder) }
    }
}
