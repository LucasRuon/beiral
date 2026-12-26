import Foundation
import Testing
@testable import Beiral

@Suite struct NookLayoutTests {
    @Test func parseUsesDefaultsOnlyWhenNothingWasSaved() {
        #expect(NookLayout.parse(nil) == NookLayout.defaults)
        #expect(NookLayout.parse([]) == [])   // intentionally emptied
        #expect(NookLayout.parse(["pulse", "sumiu", "media", "pulse"]) == [.pulse, .media])
    }

    @Test func notchFollowsTheRowBetweenTheLimits() {
        let row: [NookItem] = [.media, .calendar, .todos, .pomodoro]
        #expect(NookLayout.width(of: row) == 20 * NookLayout.cell + 3 * NookLayout.spacing)
        #expect(NookLayout.notchWidth(for: row, limit: 1464) == NookLayout.width(of: row) + NookLayout.margins)
        #expect(NookLayout.notchWidth(for: row, limit: 900) == 900)
        #expect(NookLayout.notchWidth(for: [.mirror], limit: 1464) == NookLayout.minNotchWidth)
    }

    @Test func narrowRowStretchesToFillTheNotch() {
        let row: [NookItem] = [.media, .mirror]
        let s = NookLayout.stretch(for: row, available: 596)
        #expect(abs(row.reduce(0) { $0 + $1.width * s } + NookLayout.spacing - 596) < 0.001)
        #expect(NookLayout.stretch(for: [.media, .calendar, .todos, .pomodoro], available: 596) == 1)
        #expect(NookLayout.stretch(for: [], available: 596) == 1)
    }

    @Test func moveKeepsHiddenItemsWhereTheyAre() {
        let all: [NookItem] = [.media, .notes, .calendar, .todos]
        let visible: (NookItem) -> Bool = { $0 != .notes }
        #expect(NookLayout.move(.todos, to: 0, in: all, visible: visible) == [.todos, .media, .notes, .calendar])
        #expect(NookLayout.move(.media, to: 2, in: all, visible: visible) == [.notes, .calendar, .todos, .media])
        #expect(NookLayout.move(.media, to: 1, in: all, visible: visible) == [.notes, .calendar, .media, .todos])
        #expect(NookLayout.move(.pulse, to: 0, in: all, visible: visible) == all)
    }
}

@MainActor @Suite struct NookStoreTests {
    private func defaults() -> UserDefaults {
        let name = testSuiteName()
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        for k in WidgetKind.allCases { d.set(true, forKey: k.prefKey) }
        d.set(NookLayout.previousDefaults.map(\.rawValue), forKey: Pref.nookItems)
        return d
    }

    @Test func existingUserKeepsEveryEnabledWidgetReachable() {
        let d = defaults()
        let store = NookStore(defaults: d)
        #expect(store.visible == NookLayout.previousDefaults)
        #expect(Set(store.outside) == Set(WidgetKind.allCases).subtracting([.calendar, .todos, .pomodoro]))
    }

    @Test func orderAndChoiceSurviveReopening() {
        let d = defaults()
        let store = NookStore(defaults: d)
        store.add(.pulse)
        store.remove(.calendar)
        store.move(.pulse, to: 0)
        store.dividers = false
        let again = NookStore(defaults: d)
        #expect(again.visible == [.pulse, .media, .todos, .pomodoro])
        #expect(!again.dividers)
        // When the Calendar area is enabled, it is accessible there rather than in Widgets.
        #expect(!again.outside.contains(.calendar))
        d.set(false, forKey: Pref.calendarArea)
        #expect(again.outside.contains(.calendar))
        again.restoreDefaults()
        #expect(again.visible == NookLayout.defaults && again.dividers)
    }

    @Test func disabledWidgetIsHiddenAndAddingTurnsItOn() {
        let d = defaults()
        d.set(false, forKey: WidgetKind.todos.prefKey)
        let store = NookStore(defaults: d)
        #expect(store.visible == [.media, .calendar, .pomodoro])
        #expect(!store.outside.contains(.todos))
        #expect(store.missing.contains(.todos))
        store.add(.todos)
        #expect(d.bool(forKey: WidgetKind.todos.prefKey))
        #expect(store.visible.last == .todos)
    }

    @Test func weekStartsOnTheCalendarFirstWeekday() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        cal.firstWeekday = 1
        let wednesday = cal.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 15))!
        let week = CalendarWidget.week(of: wednesday, cal)
        #expect(week.map { cal.component(.day, from: $0) } == [20, 21, 22, 23, 24, 25, 26])
        cal.firstWeekday = 2
        #expect(cal.component(.day, from: CalendarWidget.week(of: wednesday, cal)[0]) == 21)
    }
}
