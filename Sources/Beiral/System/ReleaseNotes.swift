import Foundation

/// User-facing changes in each version. The first entry is this app's version
/// (a test compares it with Info.plist).
struct ReleaseNote: Identifiable, Equatable {
    struct Item: Identifiable, Equatable {
        let symbol: String
        let title: String
        let text: String
        var id: String { title }
    }
    let version: String
    let date: String
    let items: [Item]
    var id: String { version }

    static let all: [ReleaseNote] = [
        ReleaseNote(version: "1.0.0", date: "25/12/2026", items: [
            Item(symbol: "sparkles", title: String(localized: "Welcome to Beiral"),
                 text: String(localized: "Files, notes, history and the day’s activities in a handy area in the notch.")),
        ]),
    ]

    /// Unseen versions: newer than `lastSeen` (without a saved value, only the current version).
    static func unseen(since lastSeen: String?, in notes: [ReleaseNote] = all) -> [ReleaseNote] {
        guard let lastSeen else { return Array(notes.prefix(1)) }
        return notes.filter { AppVersion.isNewer($0.version, than: lastSeen) }
    }
}

enum AppVersion {
    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// Compare numbers individually ("0.10" is newer than "0.9"; "1.0" equals "1.0.0").
    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] { s.split(separator: ".").map { Int($0) ?? 0 } }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}

/// What to open automatically at launch.
enum LaunchScreen: Equatable {
    case tour, news, nothing

    /// First launch on this Mac: the guide. New version for existing users: show what's new once.
    static func pick(isFirstRun: Bool, lastSeen: String?, current: String) -> LaunchScreen {
        if isFirstRun { return .tour }
        guard let lastSeen else { return .news }
        return AppVersion.isNewer(current, than: lastSeen) ? .news : .nothing
    }
}
