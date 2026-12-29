import EventKit
import SwiftUI

/// An event copied from EventKit (EventKit objects stay on the queue that read them).
struct DayEvent: Identifiable, Equatable, Sendable {
    let id: Int
    let title: String
    let start: Date?
    let end: Date?
    let isAllDay: Bool
    let color: CGColor?
    var calendarID: String? = nil
    /// `calendarItemIdentifier`: what Calendar recognizes in the link, shared across the entire series.
    var itemID: String? = nil
    var meeting: URL? = nil
    var isRecurring = false
    var canDelete = false
    var hasGuests = false
    /// Canceled, or you declined the invitation.
    var declined = false
}

extension DayEvent {
    /// List row identity: `id` is only the query position; the "Delete" confirmation must not transfer to another event
    /// when the day changes or the calendar syncs.
    var occurrence: String { Countdown.key(self) }

    /// Only fields read by the filter: month dots need neither guests nor the URL.
    init(light e: EKEvent) {
        self.init(id: 0, title: "", start: e.startDate, end: e.endDate, isAllDay: e.isAllDay, color: nil,
                  calendarID: e.calendar?.calendarIdentifier)
    }

    init(_ e: EKEvent, id: Int) {
        let me = e.attendees?.first(where: \.isCurrentUser)
        self.init(id: id, title: e.title ?? String(localized: "Untitled"), start: e.startDate, end: e.endDate, isAllDay: e.isAllDay,
                  color: e.calendar?.cgColor, calendarID: e.calendar?.calendarIdentifier, itemID: e.calendarItemIdentifier,
                  meeting: MeetingLink.find([e.url?.absoluteString, e.location, e.notes]),
                  isRecurring: e.hasRecurrenceRules || e.isDetached,
                  canDelete: e.calendar?.allowsContentModifications ?? false,
                  hasGuests: e.attendees?.contains { !$0.isCurrentUser } ?? false,
                  declined: e.status == .canceled || me?.participantStatus == .declined)
    }
}

/// A Mac calendar, for choosing which calendars appear in Settings.
struct CalendarSource: Identifiable, Equatable {
    let id: String
    let title: String
    let account: String
    let color: CGColor?
}

/// A reminder for the day, copied from EventKit.
struct DayReminder: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let due: Date?
    let hasTime: Bool
    var done: Bool
    let color: CGColor?
}

/// A calendar (or Reminders list) that accepts new items.
struct CalendarChoice: Identifiable, Equatable {
    let id: String
    let title: String
}

/// macOS Calendar events and Reminders (EventKit) for the selected day.
@MainActor
final class CalendarService: ObservableObject {
    static let shared = CalendarService()

    enum Access { case unknown, granted, denied }
    @Published private(set) var access: Access = .unknown
    @Published private(set) var events: [DayEvent] = []
    /// Days with events in the displayed month (for the dots).
    @Published private(set) var busyDays: Set<Int> = []
    @Published private(set) var reminderAccess: Access = .unknown
    @Published private(set) var reminders: [DayReminder] = []
    /// Just completed: keep them in the list until the day changes so an accidental click can be undone.
    private var justDone: [String: DayReminder] = [:]

    private let store = EKEventStore()
    /// EventKit queries are synchronous and may be slow with many calendars: never run on the main thread.
    private let queue = DispatchQueue(label: "beiral.calendar", qos: .userInitiated)
    private var request = 0
    private var observer: NSObjectProtocol?
    private var day = Calendar.current.startOfDay(for: Date())
    private var month = Date()

    private init() {
        refreshAccess()
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    private func refreshAccess() {
        access = Self.access(EKEventStore.authorizationStatus(for: .event))
        reminderAccess = Self.access(EKEventStore.authorizationStatus(for: .reminder))
    }

    private static func access(_ status: EKAuthorizationStatus) -> Access {
        switch status {
        case .fullAccess: .granted
        case .notDetermined: .unknown
        default: .denied
        }
    }

    func requestReminderAccess() {
        store.requestFullAccessToReminders { granted, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // The macOS prompt takes focus from the notch; the list arrives here once it is answered.
                    self.reminderAccess = granted ? .granted : .denied
                    if granted { self.reload() }
                }
            }
        }
    }

    func requestAccess() {
        store.requestFullAccessToEvents { granted, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.access = granted ? .granted : .denied
                    if granted { self.reload(); EventCountdownService.shared.sync() }
                }
            }
        }
    }

    func show(day: Date, month: Date) {
        if Calendar.current.startOfDay(for: day) != self.day { justDone = [:] }
        self.day = Calendar.current.startOfDay(for: day)
        self.month = month
        reload()
    }

    func reload() {
        refreshAccess()
        request += 1
        reloadReminders()
        guard access == .granted else { events = []; busyDays = []; return }
        let id = request, day = self.day, month = self.month
        let filter = EventFilter.current
        let back = UserDefaults.standard.integer(forKey: Pref.calendarDaysBack)
        let ahead = UserDefaults.standard.integer(forKey: Pref.calendarDaysAhead)
        nonisolated(unsafe) let store = self.store
        queue.async {
            let events = Self.events(store, day: day, back: back, ahead: ahead, filter: filter)
            let busy = Self.busyDays(store, month: month, filter: filter)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard self.request == id else { return }   // Day or month has already changed
                if self.events != events { self.events = events }
                if self.busyDays != busy { self.busyDays = busy }
            } }
        }
    }

    private func reloadReminders() {
        guard reminderAccess == .granted else { reminders = []; return }
        let id = request, day = self.day
        let end = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        // Unchecked or deleted in Reminders (or on iPhone): no longer count it as completed here.
        justDone = justDone.filter { (store.calendarItem(withIdentifier: $0.key) as? EKReminder)?.isCompleted == true }
        // "Today" also includes overdue reminders.
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: Calendar.current.isDateInToday(day) ? nil : day,
                                                              ending: end, calendars: nil)
        store.fetchReminders(matching: predicate) { found in
            let list = (found ?? []).compactMap { r -> DayReminder? in
                guard let c = r.dueDateComponents, let due = Calendar.current.date(from: c), due < end else { return nil }
                return DayReminder(id: r.calendarItemIdentifier, title: r.title ?? String(localized: "Untitled"), due: due,
                                   hasTime: c.hour != nil, done: false, color: r.calendar?.cgColor)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard self.request == id else { return }
                let merged = Self.merge(list, done: Array(self.justDone.values))
                if self.reminders != merged { self.reminders = merged }
            } }
        }
    }

    /// Reminders ordered by time, with newly completed ones at the end.
    nonisolated static func merge(_ open: [DayReminder], done: [DayReminder]) -> [DayReminder] {
        let order: (DayReminder, DayReminder) -> Bool = { ($0.due ?? .distantPast, $0.title) < ($1.due ?? .distantPast, $1.title) }
        let ids = Set(done.map(\.id))
        return open.filter { !ids.contains($0.id) }.sorted(by: order) + done.sorted(by: order)
    }

    // MARK: Create

    func choices(for type: EKEntityType) -> (list: [CalendarChoice], preferred: String?) {
        let preferred = type == .event ? store.defaultCalendarForNewEvents : store.defaultCalendarForNewReminders()
        let writable = store.calendars(for: type).filter(\.allowsContentModifications)
        // An event created in a hidden calendar would disappear from the list (and be created again).
        let hidden = type == .event ? EventFilter.current.hidden : []
        let visible = writable.filter { !hidden.contains($0.calendarIdentifier) }
        let list = (visible.isEmpty ? writable : visible)
            .map { CalendarChoice(id: $0.calendarIdentifier, title: $0.title) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let preferredID = list.first { $0.id == preferred?.calendarIdentifier }?.id
        return (list, preferredID ?? list.first?.id)
    }

    /// Suggested start: the next half hour for today; otherwise, 9 AM.
    nonisolated static func defaultStart(day: Date, now: Date, _ cal: Calendar = .current) -> Date {
        let start = cal.startOfDay(for: day)
        guard cal.isDate(day, inSameDayAs: now) else { return cal.date(bySettingHour: 9, minute: 0, second: 0, of: start)! }
        let c = cal.dateComponents([.hour, .minute], from: now)
        let minutes = (c.hour! * 60 + c.minute!) / 30 * 30 + 30
        return time(minutes, on: start, cal)
    }

    /// Time `minutes` (since midnight) on `day`, without rolling into the next day.
    nonisolated static func time(_ minutes: Int, on day: Date, _ cal: Calendar = .current) -> Date {
        let m = min(max(minutes, 0), 23 * 60 + 45)
        return cal.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: cal.startOfDay(for: day))!
    }

    /// Create the event. Return an error message, or `nil` on success.
    func addEvent(title: String, start: Date, minutes: Int, allDay: Bool, calendar id: String?) -> String? {
        let event = EKEvent(eventStore: store)
        event.title = title
        event.isAllDay = allDay
        event.startDate = allDay ? Calendar.current.startOfDay(for: start) : start
        event.endDate = allDay ? event.startDate : start.addingTimeInterval(TimeInterval(minutes * 60))
        guard let calendar = id.flatMap(store.calendar(withIdentifier:)) ?? store.defaultCalendarForNewEvents else {
            return String(localized: "No calendar accepts new events.")
        }
        event.calendar = calendar
        do { try store.save(event, span: .thisEvent) } catch { return error.localizedDescription }
        reload()
        return nil
    }

    func addReminder(title: String, due: Date, hasTime: Bool, list id: String?) -> String? {
        let reminder = EKReminder(eventStore: store)
        reminder.title = title
        guard let calendar = id.flatMap(store.calendar(withIdentifier:)) ?? store.defaultCalendarForNewReminders() else {
            return String(localized: "No list accepts new reminders.")
        }
        reminder.calendar = calendar
        let fields: Set<Calendar.Component> = hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day]
        reminder.dueDateComponents = Calendar.current.dateComponents(fields, from: due)
        // With a time set, notify at that time, as Reminders does.
        if hasTime { reminder.addAlarm(EKAlarm(absoluteDate: due)) }
        do { try store.save(reminder, commit: true) } catch { return error.localizedDescription }
        reload()
        return nil
    }

    func toggle(_ item: DayReminder) {
        guard let reminder = store.calendarItem(withIdentifier: item.id) as? EKReminder else { return reload() }
        reminder.isCompleted = !item.done
        do { try store.save(reminder, commit: true) } catch { return reload() }
        if item.done { justDone[item.id] = nil } else { justDone[item.id] = item; justDone[item.id]?.done = true }
        reload()
    }

    nonisolated private static func events(_ store: EKEventStore, day: Date, back: Int, ahead: Int, filter: EventFilter) -> [DayEvent] {
        let cal = Calendar.current
        let first = cal.date(byAdding: .day, value: -back, to: day)!
        let end = cal.date(byAdding: .day, value: ahead + 1, to: day)!
        let now = Date()
        return store.events(matching: store.predicateForEvents(withStart: first, end: end, calendars: nil))
            .enumerated().map { DayEvent($1, id: $0) }
            .filter { filter.allows($0, now: now) }
            // By day, with all-day events first within each day.
            .sorted { order($0, first: first, cal) < order($1, first: first, cal) }
    }

    nonisolated private static func order(_ e: DayEvent, first: Date, _ cal: Calendar) -> (Date, Int, Date) {
        let start = e.start ?? first
        return (cal.startOfDay(for: max(start, first)), e.isAllDay ? 0 : 1, start)
    }

    nonisolated private static func busyDays(_ store: EKEventStore, month: Date, filter: EventFilter) -> Set<Int> {
        let cal = Calendar.current
        let first = cal.date(from: cal.dateComponents([.year, .month], from: month))!
        let next = cal.date(byAdding: .month, value: 1, to: first)!
        var filter = filter
        filter.past = true   // The dot marks the day, not just what is still upcoming
        let spans = store.events(matching: store.predicateForEvents(withStart: first, end: next, calendars: nil))
            .map(DayEvent.init(light:))
            .filter { filter.allows($0, now: Date()) }
            .compactMap { e in e.start.map { (start: $0, end: e.end ?? $0) } }
        return days(of: spans, from: first, to: next, cal)
    }

    /// Event calendars grouped by account, for Settings.
    func sources() -> [CalendarSource] {
        guard access == .granted else { return [] }
        return store.calendars(for: .event)
            .map { CalendarSource(id: $0.calendarIdentifier, title: $0.title, account: $0.source?.title ?? "", color: $0.cgColor) }
            .sorted { ($0.account.lowercased(), $0.title.lowercased()) < ($1.account.lowercased(), $1.title.lowercased()) }
    }

    /// Delete only this occurrence. Return an error message, or `nil` on success.
    func delete(_ item: DayEvent) -> String? {
        guard let id = item.itemID, let start = item.start else { return String(localized: "Event not found.") }
        let predicate = store.predicateForEvents(withStart: start.addingTimeInterval(-86400),
                                                 end: start.addingTimeInterval(86400), calendars: nil)
        // All occurrences in a series share an identifier: the start time distinguishes them.
        guard let event = store.events(matching: predicate).first(where: { $0.calendarItemIdentifier == id && $0.startDate == start }) else {
            reload()
            return String(localized: "The event changed. Try again.")
        }
        do { try store.remove(event, span: .thisEvent) } catch { return error.localizedDescription }
        reload()
        return nil
    }

    /// Days in the month `[first, next)` touched by any interval.
    nonisolated static func days(of spans: [(start: Date, end: Date)], from first: Date, to next: Date, _ cal: Calendar) -> Set<Int> {
        var days = Set<Int>()
        for s in spans where s.end > first || s.start >= first {
            // A zero-duration event (start = end) also occupies its day.
            var d = max(s.start, first)
            repeat {
                if d >= next { break }
                days.insert(cal.component(.day, from: d))
                d = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: d))!
            } while d < s.end
        }
        return days
    }
}

/// Calendar area height: grows with the day's agenda.
enum CalendarLayout {
    /// The area's minimum height, even without events.
    static let minHeight: CGFloat = 288
    static let maxHeight: CGFloat = 440
    static let dayHeight: CGFloat = 27
    /// Six weeks, the title, weekdays, and card spacing: the month stays the same size while browsing.
    static let monthHeight: CGFloat = 6 * dayHeight + 5 + 18 + 4 + 12 + 4 + 16
    /// Day title and spacing before the list.
    static let agendaHeader: CGFloat = 24

    /// `content`: day list height; `header`: notch header; `limit`: available screen space.
    static func areaHeight(content: CGFloat, header: CGFloat, margin: CGFloat, base: CGFloat, limit: CGFloat) -> CGFloat {
        let body = max(monthHeight, content > 0 ? content + agendaHeader : 0)
        // Content spacing in `OpenNotchView`: 6 above and margin + 4 below.
        let needed = header + 6 + body + margin + 4
        let floor = max(base, minHeight)
        return min(max(needed.rounded(.up), floor), max(floor, min(maxHeight, limit)))
    }
}

struct CalendarWidget: View {
    /// In the Home row: the week above and agenda below, replacing the full month alongside it.
    var compact = false
    /// Calendar area only: report the list height so the notch can grow. The month uses taller day cells.
    var onContentHeight: ((CGFloat) -> Void)?
    @ObservedObject private var service = CalendarService.shared
    @State private var month = Date()
    @State private var selected = Calendar.current.startOfDay(for: Date())
    @State private var creating = false
    @AppStorage(Pref.calendarDaysBack) private var daysBack = 0
    @AppStorage(Pref.calendarDaysAhead) private var daysAhead = 0
    @AppStorage(Pref.calendarAllDay) private var allDay = true
    @AppStorage(Pref.calendarPast) private var past = true
    @AppStorage(Pref.calendarMultiDay) private var multiDay = true
    @State private var hidden = ""

    private var cal: Calendar { .current }

    private var dayHeight: CGFloat { onContentHeight == nil ? 17 : CalendarLayout.dayHeight }

    var body: some View {
        Group {
            if compact {
                VStack(spacing: 6) {
                    // The form needs the full height.
                    if !creating { weekStrip }
                    agenda
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    monthGrid.frame(width: 232)
                    agenda
                }
            }
        }
        .onAppear { hidden = hiddenNow; service.show(day: selected, month: month) }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: DispatchQueue.main)) { _ in
            if hidden != hiddenNow { hidden = hiddenNow }
        }
        .onChange(of: selected) { _, d in service.show(day: d, month: month) }
        .onChange(of: month) { _, m in service.show(day: selected, month: m) }
        // Settings filters take effect immediately.
        .onChange(of: settings) { _, _ in service.reload() }
    }

    private var hiddenNow: String { (UserDefaults.standard.stringArray(forKey: Pref.calendarHidden) ?? []).joined(separator: ",") }

    /// All settings that affect the list, combined into one value.
    private var settings: String { "\(hidden)|\(allDay)|\(past)|\(multiDay)|\(daysBack)|\(daysAhead)" }

    // MARK: Week (compact)

    private var weekStrip: some View {
        HStack(spacing: 0) {
            navButton("chevron.left") { shiftWeek(-1) }
            ForEach(Self.week(of: selected, cal), id: \.self) { date in
                let isSel = cal.isDate(date, inSameDayAs: selected)
                let isToday = cal.isDateInToday(date)
                Button { select(date) } label: {
                    VStack(spacing: 1) {
                        Text(cal.veryShortStandaloneWeekdaySymbols[cal.component(.weekday, from: date) - 1])
                            .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                        Text("\(cal.component(.day, from: date))")
                            .font(.system(size: 12, weight: isToday ? .bold : .regular).monospacedDigit())
                            .foregroundStyle(isToday && !isSel ? Color.red : .white)
                            .frame(width: 21, height: 19)
                            .background(isSel ? (isToday ? Color.red : Color.white.opacity(0.25)) : .clear, in: Circle())
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            navButton("chevron.right") { shiftWeek(1) }
        }
    }

    private func select(_ date: Date) {
        selected = cal.startOfDay(for: date)
        month = date
    }

    private func shiftWeek(_ by: Int) {
        select(cal.date(byAdding: .day, value: 7 * by, to: selected) ?? selected)
    }

    /// The seven days of `day`'s week, starting on the calendar's first weekday.
    nonisolated static func week(of day: Date, _ cal: Calendar) -> [Date] {
        let start = cal.startOfDay(for: day)
        let back = (cal.component(.weekday, from: start) - cal.firstWeekday + 7) % 7
        let first = cal.date(byAdding: .day, value: -back, to: start) ?? start
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: first) }
    }

    // MARK: Month

    private var monthGrid: some View {
        VStack(spacing: 4) {
            HStack {
                Text(month.formatted(.dateTime.month(.wide).year()).firstUpper)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                navButton("chevron.left") { shift(-1) }
                navButton("circle.fill", size: 6) { month = Date(); selected = cal.startOfDay(for: Date()) }
                navButton("chevron.right") { shift(1) }
            }
            HStack(spacing: 0) {
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, s in
                    Text(s).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
            // The old month goes out of focus while the new one comes in. Only the days are animated: with the title too,
            // its text would be drawn again on every frame, and the animation would drop frames.
            ZStack(alignment: .top) {
                days
                    .id(monthKey)
                    .transition(BlurFade(radius: 6))
            }
            .animation(.smooth(duration: 0.3), value: monthKey)
        }
        .widgetCard(padding: 8)
    }

    private var days: some View {
        let cells = monthCells()
        return VStack(spacing: 1) {
            ForEach(0..<(cells.count / 7), id: \.self) { row in
                HStack(spacing: 1) {
                    ForEach(0..<7, id: \.self) { col in
                        dayCell(cells[row * 7 + col])
                    }
                }
            }
        }
    }

    /// The same for every day of a month: choosing a day does not animate the grid.
    private var monthKey: DateComponents { cal.dateComponents([.year, .month], from: month) }

    private func dayCell(_ date: Date?) -> some View {
        Group {
            if let date {
                let n = cal.component(.day, from: date)
                let isToday = cal.isDateInToday(date)
                let isSel = cal.isDate(date, inSameDayAs: selected)
                Button { selected = cal.startOfDay(for: date) } label: {
                    ZStack(alignment: .bottom) {
                        Text("\(n)")
                            .font(.system(size: 11, weight: isToday ? .bold : .regular).monospacedDigit())
                            .foregroundStyle(isToday && !isSel ? Color.red : .white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if service.busyDays.contains(n) {
                            Circle().fill(isSel ? .white : .secondary).frame(width: 3, height: 3).padding(.bottom, 2)
                        }
                    }
                    .frame(height: dayHeight)
                    .background(isSel ? (isToday ? Color.red : Color.white.opacity(0.25)) : .clear, in: Circle())
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(height: dayHeight)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func navButton(_ symbol: String, size: CGFloat = 10, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .bold)).frame(width: 20, height: 18).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
    }

    private func shift(_ by: Int) { month = cal.date(byAdding: .month, value: by, to: month) ?? month }

    private var weekdaySymbols: [String] {
        let s = cal.veryShortStandaloneWeekdaySymbols
        let first = cal.firstWeekday - 1
        return Array(s[first...] + s[..<first])
    }

    /// Days of the month, with `nil` before day 1 to align weekdays.
    private func monthCells() -> [Date?] {
        let first = cal.date(from: cal.dateComponents([.year, .month], from: month))!
        let count = cal.range(of: .day, in: .month, for: first)!.count
        let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        var cells: [Date?] = Array(repeating: nil, count: lead)
        cells += (0..<count).map { cal.date(byAdding: .day, value: $0, to: first) }
        while cells.count % 7 != 0 { cells.append(nil) }
        return cells
    }

    // MARK: Daily agenda

    @ViewBuilder private var agenda: some View {
        if creating {
            NewItemForm(day: selected) { creating = false }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .onAppear { onContentHeight?(0) }
        } else {
            dayList
        }
    }

    private var dayList: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(dayTitle(selected))
                    .font(.system(size: compact ? 12 : 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer()
                Button { creating = true } label: {
                    Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                        .frame(width: 24, height: 18).background(.white.opacity(0.12), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).help("New event or reminder")
            }
            switch service.access {
            case .denied where service.reminders.isEmpty:
                note("calendar.badge.exclamationmark", String(localized: "No access to Calendar."), button: String(localized: "Open System Settings")) {
                    CalendarWidget.openPrivacySettings("Calendars")
                }
                .onAppear { onContentHeight?(0) }
            case .unknown where service.reminders.isEmpty:
                note("calendar", String(localized: "Allow access to Calendar to see your events."), button: String(localized: "Allow")) { service.requestAccess() }
                    .onAppear { onContentHeight?(0) }
            default:
                if service.events.isEmpty && service.reminders.isEmpty {
                    VStack(spacing: 6) {
                        Text("Nothing on this day.").font(.system(size: 12)).foregroundStyle(.secondary)
                        remindersLink
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onAppear { onContentHeight?(0) }
                } else {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 4) {
                            if daysBack == 0 && daysAhead == 0 {
                                ForEach(service.events, id: \.occurrence) { EventRow(event: $0) }
                                reminderRows
                            } else {
                                let sections = DaySection.group(service.events, from: cal.date(byAdding: .day, value: -daysBack, to: selected) ?? selected)
                                // Reminders belong to the selected day: place them before subsequent days.
                                ForEach(sections.filter { $0.day <= selected }) { section(for: $0, first: sections.first?.day) }
                                if !service.reminders.isEmpty {
                                    if sections.contains(where: { $0.day < selected }) && !sections.contains(where: { $0.day == selected }) {
                                        dayHeader(selected)
                                    }
                                    reminderRows
                                }
                                ForEach(sections.filter { $0.day > selected }) { section(for: $0, first: sections.first?.day) }
                            }
                            remindersLink
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onContentHeight?($0) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var reminderRows: some View {
        ForEach(service.reminders) { r in ReminderRow(reminder: r) { service.toggle(r) } }
    }

    private func dayHeader(_ day: Date) -> some View {
        Text(dayTitle(day)).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 2)
    }

    @ViewBuilder private func section(for section: DaySection, first: Date?) -> some View {
        // The selected day is already in the title, unless it follows other days.
        if section.day != selected || first != selected { dayHeader(section.day) }
        ForEach(section.events, id: \.occurrence) { EventRow(event: $0) }
    }

    private func dayTitle(_ day: Date) -> String {
        day.formatted(.dateTime.weekday(.wide).day().month(.wide)).firstUpper
    }

    /// Reminders require separate permission: request it only on click.
    @ViewBuilder private var remindersLink: some View {
        if service.reminderAccess == .unknown {
            Button("Show reminders too") { service.requestReminderAccess() }
                .buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(.secondary).underline()
        }
    }

    static func openPrivacySettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)")!)
    }

    private func note(_ symbol: String, _ text: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 22))
            Text(text).font(.system(size: 12)).multilineTextAlignment(.center)
            Button(button, action: action)
        }
        .foregroundStyle(.white.opacity(0.85))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct EventRow: View {
    let event: DayEvent
    @State private var confirming = false
    @State private var error: String?

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(event.color.map(Color.init(cgColor:)) ?? .accentColor).frame(width: 3)
            if confirming {
                deletion
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(event.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Text(error ?? timeText).font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(error == nil ? Color.secondary : .orange).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let url = event.meeting, (event.end ?? .distantPast) > Date() {
                    Button { NSWorkspace.shared.open(url) } label: {
                        Label("Join", systemImage: "video.fill").font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 7).frame(height: 20)
                            .background(Color.accentColor.opacity(0.85), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain).fixedSize().help(url.host() ?? String(localized: "Open the call"))
                }
            }
        }
        .padding(.horizontal, 8).frame(height: 36)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { CalendarApp.open(event) }
        .help("Double-click to open in Calendar")
        .contextMenu {
            if let url = event.meeting { Button("Join") { NSWorkspace.shared.open(url) } }
            Button("Open in Calendar") { CalendarApp.open(event) }
            if event.canDelete {
                Button("Delete Event…", role: .destructive) { error = nil; confirming = true }
            }
        }
    }

    @ViewBuilder private var deletion: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(event.isRecurring ? "Just this one?" : "Delete?")
                .font(.system(size: 11, weight: .semibold)).lineLimit(1)
            // The calendar server may send the cancellation notice automatically.
            Text(event.hasGuests ? String(localized: "May notify guests") : event.title)
                .font(.system(size: 9)).foregroundStyle(event.hasGuests ? Color.orange : .secondary).lineLimit(1)
        }
        Spacer(minLength: 0)
        choice(String(localized: "Cancel"), .white.opacity(0.16)) { confirming = false }
        choice(String(localized: "Delete"), .red.opacity(0.85)) {
            error = CalendarService.shared.delete(event)
            confirming = false
        }
    }

    private func choice(_ title: String, _ tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 10, weight: .semibold))
                .padding(.horizontal, 8).frame(height: 20).background(tint, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain).fixedSize()
    }

    private var timeText: String {
        if event.isAllDay { return String(localized: "All day") }
        guard let s = event.start, let e = event.end else { return "" }
        return "\(s.formatted(date: .omitted, time: .shortened)) – \(e.formatted(date: .omitted, time: .shortened))"
    }
}

private struct ReminderRow: View {
    let reminder: DayReminder
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: toggle) {
                Image(systemName: reminder.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(reminder.color.map(Color.init(cgColor:)) ?? .accentColor)
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(reminder.done ? "Mark as Incomplete" : "Complete")
            VStack(alignment: .leading, spacing: 1) {
                Text(reminder.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    .strikethrough(reminder.done).foregroundStyle(reminder.done ? .secondary : .primary)
                Text(when).font(.system(size: 10).monospacedDigit()).foregroundStyle(overdue ? Color.red : .secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).frame(height: 36)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var overdue: Bool {
        guard !reminder.done, let due = reminder.due else { return false }
        return reminder.hasTime ? due < Date() : due < Calendar.current.startOfDay(for: Date())
    }

    private var when: String {
        guard let due = reminder.due else { return String(localized: "Reminder") }
        let time = reminder.hasTime ? due.formatted(date: .omitted, time: .shortened) : String(localized: "Reminder")
        if overdue && !Calendar.current.isDateInToday(due) { return String(localized: "Overdue · \(due.formatted(.dateTime.day().month()))") }
        return time
    }
}

/// New event or reminder form, replacing the agenda. Use the day selected in the adjacent month.
private struct NewItemForm: View {
    enum Kind: CaseIterable {
        case event, reminder
        var title: String { self == .event ? String(localized: "Event") : String(localized: "Reminder") }
    }

    let day: Date
    let done: () -> Void

    @ObservedObject private var service = CalendarService.shared
    @State private var kind = Kind.event
    @State private var title = ""
    /// Minutes since midnight; `nil` while using the suggested time.
    @State private var chosenTime: Int?
    @State private var duration = 60
    @State private var allDay = false
    @State private var calendarID: String?
    @State private var error: String?
    @FocusState private var focused: Bool

    private var type: EKEntityType { kind == .event ? .event : .reminder }
    private var access: CalendarService.Access { kind == .event ? service.access : service.reminderAccess }

    private var start: Date {
        if let chosenTime { return CalendarService.time(chosenTime, on: day) }
        return CalendarService.defaultStart(day: day, now: Date())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Picker("", selection: $kind) {
                    ForEach(Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                Spacer()
                Text(day.formatted(.dateTime.day().month(.abbreviated))).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            switch access {
            case .granted: fields
            case .unknown:
                VStack(spacing: 8) {
                    Text(kind == .event ? "Allow access to Calendar to create events." : "Allow access to Reminders to create reminders.")
                        .font(.system(size: 12)).multilineTextAlignment(.center)
                    HStack {
                        Button("Cancel", action: done)
                        Button("Allow") { kind == .event ? service.requestAccess() : service.requestReminderAccess() }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .denied:
                VStack(spacing: 8) {
                    Text(kind == .event ? String(localized: "No access to Calendar.") : String(localized: "No access to Reminders.")).font(.system(size: 12))
                    HStack {
                        Button("Cancel", action: done)
                        Button("Open System Settings") { CalendarWidget.openPrivacySettings(kind == .event ? "Calendars" : "Reminders") }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: kind) { _, _ in calendarID = nil; error = nil }
    }

    @ViewBuilder private var fields: some View {
        let choices = service.choices(for: type)
        let current = calendarID ?? choices.preferred
        TextField(kind == .event ? "Event title" : "Remind me to…", text: $title)
            .textFieldStyle(.plain).font(.system(size: 13))
            .padding(.horizontal, 10).frame(height: 28)
            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .focused($focused)
            .onSubmit(add)
            .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { focused = true } }
        HStack(spacing: 6) {
            chip(allDay ? (kind == .event ? String(localized: "All day") : String(localized: "No time")) : String(localized: "With time"), on: !allDay) { allDay.toggle() }
            if !allDay {
                step("minus") { chosenTime = minutesOfStart - 15 }
                Text(start.formatted(date: .omitted, time: .shortened)).font(.system(size: 12, weight: .semibold).monospacedDigit())
                step("plus") { chosenTime = minutesOfStart + 15 }
                if kind == .event {
                    Menu(Self.label(duration)) {
                        ForEach([15, 30, 45, 60, 90, 120, 180, 240], id: \.self) { m in Button(Self.label(m)) { duration = m } }
                    }
                    .menuStyle(.borderlessButton).font(.system(size: 11)).fixedSize()
                }
            }
            Spacer(minLength: 0)
        }
        HStack(spacing: 6) {
            Image(systemName: kind == .event ? "calendar" : "list.bullet").font(.system(size: 10)).foregroundStyle(.secondary)
            Menu(choices.list.first { $0.id == current }?.title ?? String(localized: "Default")) {
                ForEach(choices.list) { c in Button(c.title) { calendarID = c.id } }
            }
            .menuStyle(.borderlessButton).font(.system(size: 11)).fixedSize()
            Spacer(minLength: 0)
        }
        if let error { Text(error).font(.system(size: 10)).foregroundStyle(.red).lineLimit(2) }
        HStack {
            Spacer()
            chip(String(localized: "Cancel"), on: false, action: done)
            chip(String(localized: "Add"), on: true, tint: .accentColor, action: add)
                .opacity(trimmed.isEmpty ? 0.5 : 1)
        }
    }

    private var trimmed: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var minutesOfStart: Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: start)
        return c.hour! * 60 + c.minute!
    }

    private func add() {
        guard !trimmed.isEmpty else { return }
        error = kind == .event
            ? service.addEvent(title: trimmed, start: start, minutes: duration, allDay: allDay,
                               calendar: calendarID ?? service.choices(for: .event).preferred)
            : service.addReminder(title: trimmed, due: allDay ? Calendar.current.startOfDay(for: day) : start, hasTime: !allDay, list: calendarID)
        if error == nil { done() }
    }

    private static func label(_ minutes: Int) -> String {
        if minutes < 60 { return String(localized: "\(minutes) min") }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60)"
    }

    private func chip(_ text: String, on: Bool, tint: Color = .white.opacity(0.22), action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 10).frame(height: 22)
                .background(on ? tint : .white.opacity(0.1), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func step(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold))
                .frame(width: 20, height: 20).background(.white.opacity(0.1), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}
