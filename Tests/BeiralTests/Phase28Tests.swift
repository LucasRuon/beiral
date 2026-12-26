import Foundation
import Testing
@testable import Beiral

private func utc() -> Calendar {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    return cal
}

private let now = utc().date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 14, minute: 0))!

private func event(_ startsIn: TimeInterval, length: TimeInterval = 1800, id: String = "a", meeting: Bool = false,
                   allDay: Bool = false, calendar: String? = "c", declined: Bool = false) -> DayEvent {
    DayEvent(id: 0, title: "E", start: now.addingTimeInterval(startsIn), end: now.addingTimeInterval(startsIn + length),
             isAllDay: allDay, color: nil, calendarID: calendar, itemID: id,
             meeting: meeting ? URL(string: "https://meet.google.com/abc-defg-hij") : nil, declined: declined)
}

@Suite struct MeetingLinkTests {
    @Test(arguments: [
        "https://meet.google.com/abc-defg-hij",
        "https://meet.google.com/lookup/abc123",
        "https://us02web.zoom.us/j/8412345678?pwd=x",
        "https://zoom.us/my/fulano",
        "https://teams.microsoft.com/l/meetup-join/19%3ameeting_x%40thread.v2/0",
        "https://teams.live.com/meet/934512",
    ])
    func accepts(_ link: String) {
        #expect(MeetingLink.find([nil, "Entre em \(link) às 15h"])?.absoluteString == link)
    }

    @Test(arguments: [
        "http://meet.google.com/abc-defg-hij",
        "https://meet.google.com/tel/55119",
        "https://meet.google.com.exemplo.com/abc-defg-hij",
        "https://zoom.us/u/kdabc",
        "https://exemplozoom.us/j/1",
        "https://usuario\u{40}zoom.us/j/1",
        "zoommtg://zoom.us/join?confno=1",
        "https://teams.microsoft.com/dl/launcher",
        "https://exemplo.com/?u=https://meet.google.com/abc-defg-hij",
    ])
    func rejects(_ link: String) {
        #expect(MeetingLink.find([link]) == nil)
    }

    @Test func urlFirstAndSafeLinksUnwrapped() {
        let wrapped = "https://nam01.safelinks.protection.outlook.com/?url=https%3A%2F%2Fzoom.us%2Fj%2F99&data=x"
        #expect(MeetingLink.find([nil, wrapped])?.absoluteString == "https://zoom.us/j/99")
        #expect(MeetingLink.find(["https://zoom.us/j/1", "https://zoom.us/j/2"])?.absoluteString == "https://zoom.us/j/1")
    }
}

@Suite struct CountdownTests {
    let config = Countdown.Config()

    @Test func countsOnlyInsideTheLead() {
        #expect(Countdown.phase([event(16 * 60)], now: now, config) == nil)
        #expect(Countdown.phase([event(15 * 60)], now: now, config) == .soon(event(15 * 60)))
        #expect(Countdown.phase([event(600, id: "b"), event(300)], now: now, config) == .soon(event(300)))
    }

    @Test func skipsAllDayDeclinedHiddenAndNonMeetings() {
        #expect(Countdown.phase([event(60, allDay: true), event(60, declined: true)], now: now, config) == nil)
        var c = config
        c.hidden = ["c"]
        #expect(Countdown.phase([event(60)], now: now, c) == nil)
        c = config
        c.onlyMeetings = true
        #expect(Countdown.phase([event(60)], now: now, c) == nil)
        #expect(Countdown.phase([event(60, meeting: true)], now: now, c) != nil)
    }

    @Test func startShowsJoinThenElapsedOnlyWhenAsked() {
        let meeting = event(-10, meeting: true)
        #expect(Countdown.phase([meeting], now: now, config) == .join(meeting))
        #expect(Countdown.phase([meeting], now: now, config, handled: [Countdown.key(meeting)]) == nil)
        #expect(Countdown.phase([event(-10)], now: now, config) == .started(event(-10)))
        #expect(Countdown.phase([event(-6 * 60, meeting: true)], now: now, config) == nil)
        var c = config
        c.elapsed = true
        #expect(Countdown.phase([event(-6 * 60, meeting: true)], now: now, c) == .running(event(-6 * 60, meeting: true)))
        // The next event, already in its advance notice period, takes priority over one merely in progress.
        #expect(Countdown.phase([event(-6 * 60), event(120, id: "b")], now: now, c) == .soon(event(120, id: "b")))
        // Finished: disappears.
        #expect(Countdown.phase([event(-3600, length: 3000)], now: now, c) == nil)
    }

    @Test func wakesWhenTheTextChanges() {
        #expect(Countdown.delay([event(14 * 60 + 20)], now: now, config) == 20)   // "15 min" → "14 min"
        #expect(Countdown.delay([event(45)], now: now, config) == 1)
        #expect(Countdown.delay([event(20 * 60)], now: now, config) == 300)
        #expect(Countdown.delay([event(15 * 60 + 40)], now: now, config) == 40)   // enters the advance notice period
        #expect(Countdown.delay([], now: now, config) == 300)
    }

    @Test func keepsCountingAfterTheJoinCardIsDismissed() {
        let joined = event(-20, meeting: true), next = event(9 * 60 + 40, id: "b")
        let handled: Set = [Countdown.key(joined)]
        #expect(Countdown.delay([joined, next], now: now, config, handled: handled) == 40)
        var c = config
        c.elapsed = true
        #expect(Countdown.delay([joined], now: now, c, handled: handled) == 40)   // "0 min ago" → "1 min ago"
    }

    @Test func rowIdentityFollowsTheOccurrenceNotThePosition() {
        #expect(event(0).occurrence != event(86400).occurrence)
        #expect(event(0).occurrence != event(0, id: "b").occurrence)
    }

    @Test func texts() {
        #expect(Countdown.left(14 * 60 + 20) == "15 min")
        #expect(Countdown.left(60) == "1:00")
        #expect(Countdown.left(45) == "0:45")
        #expect(Countdown.gone(5 * 60 + 30) == "5 min ago")
        #expect(Countdown.gone(65 * 60) == "1h 5m ago")
        // Portuguese pads the minutes ("há 1 h 05"); the sentence itself comes from the table.
        #expect(Countdown.gone(65 * 60, language: .portuguese) == "1h 05m ago")
    }
}

@Suite struct EventFilterTests {
    let cal = utc()

    @Test func hiddenAllDayPastAndMultiDay() {
        var f = EventFilter()
        #expect(f.allows(event(-3600), now: now, cal))
        f.past = false
        #expect(!f.allows(event(-3600), now: now, cal))
        #expect(f.allows(event(-60), now: now, cal))              // in progress
        #expect(f.allows(event(-86400 - 3600), now: now, cal))    // from yesterday: explicitly requested
        f.hidden = ["c"]
        #expect(!f.allows(event(60), now: now, cal))
        #expect(f.allows(event(60, calendar: "d"), now: now, cal))
        f = EventFilter(allDay: false, multiDay: false)
        #expect(!f.allows(event(60, allDay: true), now: now, cal))
        #expect(!f.allows(event(0, length: 86400), now: now, cal))
        // Ends at midnight: belongs to a single day.
        #expect(f.allows(event(8 * 3600, length: 2 * 3600), now: now, cal))
    }

    @Test func groupsByDayAndClampsWhatStartedBefore() {
        let first = cal.startOfDay(for: now)
        let sections = DaySection.group([event(-2 * 86400, length: 3 * 86400, id: "longo"), event(60), event(86400, id: "amanha")], from: first, cal)
        #expect(sections.map(\.day) == [first, cal.date(byAdding: .day, value: 1, to: first)!])
        #expect(sections[0].events.map(\.itemID) == ["longo", "a"])
    }

    @Test func calendarAppLink() {
        #expect(CalendarApp.url(for: event(0, id: "AB:12/3"), calendar: cal)?.absoluteString
                == "ical://ekevent/AB%3A12%2F3?method=show&options=more")
        var repeated = event(0, id: "x")
        repeated.isRecurring = true
        #expect(CalendarApp.url(for: repeated, calendar: cal)?.absoluteString
                == "ical://ekevent/20261223T140000Z/x?method=show&options=more")
    }
}
