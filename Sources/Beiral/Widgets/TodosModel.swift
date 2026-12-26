import Foundation
import SwiftUI

struct TodoItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var text: String
    var done = false
    /// Date only (year, month, day): traveling to another time zone does not change it.
    var day: DateComponents?
    var archived: Bool?
    var isArchived: Bool { archived == true }

    init(id: UUID = UUID(), text: String, done: Bool = false, due: Date? = nil, archived: Bool? = nil) {
        self.id = id
        self.text = text
        self.done = done
        self.archived = archived
        self.due = due
    }

    private static var gregorian: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c
    }

    /// The start of the day in the current time zone.
    var due: Date? {
        get { day.flatMap(Self.gregorian.date(from:)) }
        set { day = newValue.map { Self.gregorian.dateComponents([.year, .month, .day], from: $0) } }
    }
}

/// What the To-dos window displays.
enum TodoFilter: Equatable {
    case all, today, upcoming, noDate, archived
    case day(Date)
}

/// Stateless task calculations.
enum TodoList {
    /// `today` includes overdue tasks. Archived tasks appear only in their own filter.
    static func filter(_ items: [TodoItem], _ filter: TodoFilter, query: String = "", now: Date, calendar cal: Calendar = .current) -> [TodoItem] {
        let today = cal.startOfDay(for: now)
        return items.filter { item in
            guard item.isArchived == (filter == .archived), TextSearch.matches(item.text, query) else { return false }
            switch filter {
            case .all, .archived: return true
            case .today: return item.due.map { cal.isDate($0, inSameDayAs: today) || $0 < today && !item.done } ?? false
            case .upcoming: return item.due.map { $0 > today && !cal.isDate($0, inSameDayAs: today) } ?? false
            case .noDate: return item.due == nil
            case .day(let day): return item.due.map { cal.isDate($0, inSameDayAs: day) } ?? false
            }
        }
    }

    /// Drag `id` onto `target`: place it after the target when moving down, before when moving up. Without a target,
    /// move to the end.
    static func move(_ id: UUID, onto target: UUID?, in items: [TodoItem]) -> [TodoItem] {
        guard let from = items.firstIndex(where: { $0.id == id }), id != target else { return items }
        var out = items
        let item = out.remove(at: from)
        guard let target, let to = items.firstIndex(where: { $0.id == target }), let at = out.firstIndex(where: { $0.id == target }) else {
            out.append(item)
            return out
        }
        out.insert(item, at: from < to ? at + 1 : at)
        return out
    }

    static func dueLabel(_ due: Date, now: Date, calendar cal: Calendar = .current, language: AppLanguage = .current) -> String {
        switch cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: due)).day ?? 0 {
        case 0: String(localized: "Today")
        case 1: String(localized: "Tomorrow")
        case -1: String(localized: "Yesterday")
        default: due.formatted(.dateTime.day().month(.abbreviated).locale(language.locale))
        }
    }

    static func isLate(_ item: TodoItem, now: Date, calendar cal: Calendar = .current) -> Bool {
        !item.done && (item.due.map { $0 < cal.startOfDay(for: now) } ?? false)
    }

    /// Month cells grouped into weeks: `nil` before day 1.
    static func monthCells(_ month: Date, calendar cal: Calendar = .current) -> [Date?] {
        guard let interval = cal.dateInterval(of: .month, for: month),
              let count = cal.range(of: .day, in: .month, for: month)?.count else { return [] }
        let lead = (cal.component(.weekday, from: interval.start) - cal.firstWeekday + 7) % 7
        return Array(repeating: nil, count: lead) + (0..<count).map { cal.date(byAdding: .day, value: $0, to: interval.start) }
    }
}

@MainActor
final class TodoStore: ObservableObject {
    static let shared = TodoStore()
    private let directory: URL
    @Published private(set) var items: [TodoItem] {
        didSet { DelayedSaver.shared.schedule("todos") { [directory, items] in JSONStore.save(items, as: "todos", in: directory) } }
    }

    init(directory: URL = JSONStore.directory) {
        self.directory = directory
        items = JSONStore.load("todos", in: directory) ?? []
    }

    private func change(_ body: () -> Void) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85), body)
    }
    private func update(_ id: UUID, _ edit: (inout TodoItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change { edit(&items[i]) }
    }

    func add(_ text: String, due: Date? = nil) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        change { items.insert(TodoItem(text: t, due: due), at: 0) }
    }
    func toggle(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change {
            var moved = items[i]
            moved.done.toggle()
            // Completed items move to the end. A single write keeps the list from ever losing the item temporarily.
            var out = items
            out.remove(at: i)
            out.insert(moved, at: moved.done ? out.endIndex : 0)
            items = out
        }
    }
    func setDue(_ date: Date?, for id: UUID) { update(id) { $0.due = date } }
    func setText(_ text: String, for id: UUID) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { update(id) { $0.text = t } }
    }
    func setArchived(_ on: Bool, for id: UUID) { update(id) { $0.archived = on ? true : nil } }
    func archiveDone() {
        change { items = items.map { var i = $0; if i.done { i.archived = true }; return i } }
    }
    func move(_ id: UUID, onto target: UUID?) { change { items = TodoList.move(id, onto: target, in: items) } }
    func remove(_ id: UUID) { change { items.removeAll { $0.id == id } } }
}
