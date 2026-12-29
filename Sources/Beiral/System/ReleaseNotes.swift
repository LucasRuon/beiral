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
    /// Year, month and day of the release.
    let date: DateComponents
    let items: [Item]
    var id: String { version }

    /// The date as the interface language writes it.
    func dateText(_ language: AppLanguage = .current) -> String {
        let calendar = Calendar(identifier: .gregorian)
        guard let day = calendar.date(from: date) else { return "" }
        return day.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: language.locale, calendar: calendar))
    }

    static let all: [ReleaseNote] = [
        ReleaseNote(version: "1.0.5", date: DateComponents(year: 2026, month: 12, day: 29), items: [
            Item(symbol: "leaf", title: String(localized: "Lighter in the background"),
                 text: String(localized: "Beiral uses less processor while the pointer is away from the notch and while you are not using the Mac.")),
        ]),
        ReleaseNote(version: "1.0.4", date: DateComponents(year: 2026, month: 12, day: 28), items: [
            Item(symbol: "wand.and.rays", title: String(localized: "Smoother notch"),
                 text: String(localized: "The notch opens, closes and changes areas without bouncing. The content stays still while the shape reveals it, and one area fades out before the next one appears.")),
            Item(symbol: "calendar", title: String(localized: "Month changes in Calendar"),
                 text: String(localized: "The days of one month blur into the next.")),
        ]),
        ReleaseNote(version: "1.0.3", date: DateComponents(year: 2026, month: 12, day: 28), items: [
            Item(symbol: "pencil.and.outline", title: String(localized: "Edits are safe when Beiral relaunches"),
                 text: String(localized: "If you edit an image or video while a recording is being saved, Beiral asks again before it quits or relaunches.")),
            Item(symbol: "doc.badge.gearshape", title: String(localized: "Very long file names"),
                 text: String(localized: "Converting files or merging them into a PDF now works when the name is close to the system limit.")),
        ]),
        ReleaseNote(version: "1.0.2", date: DateComponents(year: 2026, month: 12, day: 27), items: [
            Item(symbol: "waveform", title: String(localized: "Safer cleanup of old voice notes"),
                 text: String(localized: "Only old voice note files are deleted. A folder or a link with the same name stays where it is.")),
        ]),
        ReleaseNote(version: "1.0.1", date: DateComponents(year: 2026, month: 12, day: 26), items: [
            Item(symbol: "number", title: String(localized: "Numbers in your language"),
                 text: String(localized: "AI usage costs and token counts use the decimal separator of the interface language.")),
        ]),
        ReleaseNote(version: "1.0.0", date: DateComponents(year: 2026, month: 12, day: 26), items: [
            Item(symbol: "sparkles", title: String(localized: "Welcome to Beiral"),
                 text: String(localized: "Files, notes, history and the day’s activities in a handy area in the notch.")),
            Item(symbol: "play.circle", title: String(localized: "Music in the notch"),
                 text: String(localized: "Artwork, controls and a progress bar for whatever is playing on the Mac.")),
            Item(symbol: "tray.full", title: String(localized: "Shelf and Basket"),
                 text: String(localized: "Keep files, links and text on the Shelf, or shake what you are dragging to open a Basket near the pointer.")),
            Item(symbol: "doc.on.clipboard", title: String(localized: "Clipboard history"),
                 text: String(localized: "Search what you copied and paste it into the app you were in. It stays in memory unless you turn on saving.")),
            Item(symbol: "camera.viewfinder", title: String(localized: "Capture and recording"),
                 text: String(localized: "Screenshots with an editor, scrolling capture, text from the screen and screen recording as video or GIF.")),
            Item(symbol: "message", title: String(localized: "Messages and AI agents"),
                 text: String(localized: "Reply to conversations from the Messages app and follow Claude Code, Codex and other agents from the notch.")),
            Item(symbol: "square.grid.2x2", title: String(localized: "Widgets"),
                 text: String(localized: "Calendar, notes, to-dos, Pomodoro, timers, Mirror, Prompter, Terminal and more.")),
            Item(symbol: "globe", title: String(localized: "English and Portuguese"),
                 text: String(localized: "Beiral follows your Mac’s language, or you can choose one in Settings > General.")),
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
