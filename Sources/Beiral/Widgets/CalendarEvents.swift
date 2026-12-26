import AppKit

/// An event's video call link. Text comes from third-party invitations: accept only `https` links to known services
/// on a path that joins a room.
enum MeetingLink {
    /// Immutable after creation; one shared instance for all events.
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Search the event URL, location, then notes, in that order.
    static func find(_ texts: [String?]) -> URL? {
        guard let detector else { return nil }
        for text in texts.compactMap({ $0 }) {
            for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let url = match.url.map(unwrapped), isMeeting(url) else { continue }
                return url
            }
        }
        return nil
    }

    /// Outlook wraps invitation links in "Safe Links".
    private static func unwrapped(_ url: URL) -> URL {
        guard url.host()?.lowercased().hasSuffix(".safelinks.protection.outlook.com") == true,
              let real = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value,
              let out = URL(string: real) else { return url }
        return out
    }

    static func isMeeting(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user() == nil, url.password() == nil,
              let host = url.host()?.lowercased() else { return false }
        let path = url.path().lowercased()
        switch host {
        case "meet.google.com":
            // Room IDs are `abc-defg-hij`; `/lookup/…` is a room nickname.
            return path.wholeMatch(of: #/\/([a-z]{3}-[a-z]{4}-[a-z]{3}|lookup\/[\w-]+)\/?/#) != nil
        case "teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft":
            return path.hasPrefix("/l/meetup-join/") || path.hasPrefix("/meet/")
        default:
            guard ["zoom.us", "zoomgov.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return false }
            return ["/j/", "/my/", "/w/", "/s/", "/wc/"].contains { path.hasPrefix($0) }
        }
    }
}

/// What the widget shows, based on Calendar settings.
struct EventFilter: Equatable, Sendable {
    /// Unchecked calendars (new calendars appear automatically).
    var hidden: Set<String> = []
    var allDay = true
    /// Today's events that have already ended.
    var past = true
    var multiDay = true

    static var current: EventFilter {
        let d = UserDefaults.standard
        return EventFilter(hidden: Set(d.stringArray(forKey: Pref.calendarHidden) ?? []),
                           allDay: d.bool(forKey: Pref.calendarAllDay),
                           past: d.bool(forKey: Pref.calendarPast),
                           multiDay: d.bool(forKey: Pref.calendarMultiDay))
    }

    func allows(_ e: DayEvent, now: Date, _ cal: Calendar = .current) -> Bool {
        if let id = e.calendarID, hidden.contains(id) { return false }
        if !allDay && e.isAllDay { return false }
        guard let start = e.start, let end = e.end else { return true }
        // One second earlier: an event ending at midnight does not occupy the next day.
        if !multiDay && end > start && !cal.isDate(start, inSameDayAs: end.addingTimeInterval(-1)) { return false }
        // Earlier days appear only because they were requested: the toggle applies to events that ended today.
        if !past && !e.isAllDay && end <= now && cal.isDate(end, inSameDayAs: now) { return false }
        return true
    }
}

/// A day's events, for the list spanning multiple days.
struct DaySection: Identifiable, Equatable {
    let day: Date
    let events: [DayEvent]
    var id: Date { day }

    /// Place each event on its start day (events starting before the range go on the first day).
    static func group(_ events: [DayEvent], from first: Date, _ cal: Calendar = .current) -> [DaySection] {
        Dictionary(grouping: events) { cal.startOfDay(for: max($0.start ?? first, first)) }
            .map { DaySection(day: $0.key, events: $0.value) }
            .sorted { $0.day < $1.day }
    }
}

/// Open the event in Calendar. The `ical://` scheme belongs to Calendar and needs no Automation permission.
enum CalendarApp {
    static func url(for e: DayEvent, calendar: Calendar = .current) -> URL? {
        guard let item = e.itemID?.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_.")))
        else { return nil }
        var path = item
        // Without the date, a recurring event would open its first occurrence.
        if e.isRecurring, let start = e.start {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = e.isAllDay ? calendar.timeZone : TimeZone(identifier: "UTC")
            f.dateFormat = e.isAllDay ? "yyyyMMdd'T'HHmmss" : "yyyyMMdd'T'HHmmss'Z'"
            path = f.string(from: start) + "/" + item
        }
        return URL(string: "ical://ekevent/\(path)?method=show&options=more")
    }

    static func open(_ e: DayEvent) {
        if let url = url(for: e), NSWorkspace.shared.open(url) { return }
        open()
    }

    static func open() {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Calendar.app"),
                                           configuration: NSWorkspace.OpenConfiguration())
    }
}
