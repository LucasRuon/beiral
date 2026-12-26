import SwiftUI

/// To-dos window: month and filters on the left; list with dates, focus, dragging, and archive on the right.
struct TodosWindowView: View {
    @ObservedObject private var store = TodoStore.shared
    @State private var filter = TodoFilter.all
    @State private var month = Date()
    @State private var draft = ""
    @State private var query = ""
    @FocusState private var adding: Bool

    private var shown: [TodoItem] { TodoList.filter(store.items, filter, query: query, now: Date()) }

    private var title: String {
        switch filter {
        case .all: String(localized: "all.feminine", defaultValue: "All")
        case .today: String(localized: "Today")
        case .upcoming: String(localized: "Upcoming")
        case .noDate: String(localized: "No date")
        case .archived: String(localized: "Archived")
        case .day(let d): d.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(AppLanguage.current.locale)).firstUpper
        }
    }

    /// Due date for items created in the active filter.
    private var newDue: Date? {
        switch filter {
        case .today: Date()
        case .upcoming: Calendar.current.date(byAdding: .day, value: 1, to: Date())
        case .day(let d): d
        default: nil
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 240).padding(12)
            Divider()
            list.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var sidebar: some View {
        VStack(spacing: 10) {
            SearchField(prompt: String(localized: "Search to-dos"), text: $query)
            TodoMonth(month: $month, filter: $filter, items: store.items)
            VStack(spacing: 2) {
                filterRow(.all, "tray.full", String(localized: "all.feminine", defaultValue: "All"))
                filterRow(.today, "sun.max", String(localized: "Today"))
                filterRow(.upcoming, "calendar", String(localized: "Upcoming"))
                filterRow(.noDate, "circle.dashed", String(localized: "No date"))
                filterRow(.archived, "archivebox", String(localized: "Archived"))
            }
            Spacer(minLength: 0)
        }
    }

    private func filterRow(_ value: TodoFilter, _ symbol: String, _ label: String) -> some View {
        let count = TodoList.filter(store.items, value, now: Date()).filter { value == .archived || !$0.done }.count
        return Button { filter = value } label: {
            HStack {
                Label(label, systemImage: symbol)
                Spacer()
                Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.horizontal, 8).frame(height: 26)
            .background(filter == value ? Color.white.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.title2.weight(.semibold))
                Spacer()
                if store.items.contains(where: { $0.done && !$0.isArchived }) {
                    Button("Archive Completed") { store.archiveDone() }
                }
            }
            if filter != .archived {
                TextField("New to-do", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .focused($adding)
                    .onSubmit { store.add(draft, due: newDue); draft = ""; query = ""; adding = true }
            }
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(shown) { item in TodoWindowRow(item: item) }
                    if shown.isEmpty {
                        Text(filter == .archived ? "Nothing archived." : "Nothing here.")
                            .foregroundStyle(.secondary).padding(.top, 30)
                    }
                    // Dropping below the last item moves it to the end.
                    Color.clear.frame(height: 40)
                        .dropDestination(for: String.self) { ids, _ in drop(ids, onto: nil) }
                }
            }
        }
    }

    private func drop(_ ids: [String], onto target: UUID?) -> Bool {
        guard let id = ids.first.flatMap(UUID.init(uuidString:)) else { return false }
        store.move(id, onto: target)
        return true
    }
}

private struct TodoWindowRow: View {
    let item: TodoItem
    @ObservedObject private var store = TodoStore.shared
    @State private var hovering = false
    @State private var picking = false
    @State private var editing: String?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            TodoCheck(item: item)
            if let editing {
                TextField("To-do", text: Binding(get: { editing }, set: { self.editing = $0 }))
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { commit() }
                    .onExitCommand { self.editing = nil }
                    .onChange(of: focused) { _, on in if !on { commit() } }
            } else {
                Text(item.text)
                    .strikethrough(item.done)
                    .foregroundStyle(item.done ? .secondary : .primary)
                    .lineLimit(2)
                    .onTapGesture(count: 2) { editing = item.text; focused = true }
            }
            Spacer(minLength: 8)
            // Always visible and dimmed: hover-only controls are hard to discover in a window.
            if !item.isArchived && !item.done { FocusTimerButton(item: item) }
            Button { picking = true } label: {
                if let due = item.due {
                    Text(TodoList.dueLabel(due, now: Date()))
                        .foregroundStyle(TodoList.isLate(item, now: Date()) ? Color.red : .secondary)
                } else {
                    Image(systemName: "calendar.badge.plus").foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain).help("Date")
            .popover(isPresented: $picking) { picker }
            Button { store.setArchived(!item.isArchived, for: item.id) } label: {
                Image(systemName: item.isArchived ? "tray.and.arrow.up" : "archivebox").foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain).help(item.isArchived ? "Unarchive" : "Archive")
            Button { store.remove(item.id) } label: { Image(systemName: "trash").foregroundStyle(.tertiary) }
                .buttonStyle(.plain).help(String(localized: "delete.apagar", defaultValue: "Delete"))
        }
        .padding(.horizontal, 8).frame(minHeight: 30)
        .background(hovering ? Color.white.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .draggable(item.id.uuidString) { Text(item.text).padding(6) }
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first.flatMap(UUID.init(uuidString:)) else { return false }
            store.move(id, onto: item.id)
            return true
        }
    }

    private func commit() {
        if let editing { store.setText(editing, for: item.id) }
        editing = nil
    }

    private var picker: some View {
        VStack(spacing: 8) {
            DatePicker("Date", selection: Binding(get: { item.due ?? Date() }, set: { store.setDue($0, for: item.id) }), displayedComponents: .date)
                .datePickerStyle(.graphical).labelsHidden()
                .environment(\.locale, AppLanguage.current.locale)
            HStack {
                Button("Today") { set(Date()) }
                Button("Tomorrow") { set(Calendar.current.date(byAdding: .day, value: 1, to: Date())) }
                Button("No date") { set(nil) }
            }
        }
        .padding(10)
    }

    private func set(_ date: Date?) {
        store.setDue(date, for: item.id)
        picking = false
    }
}

/// Month: dots mark days with open tasks; click to filter by day, or drop a task on a day to change its date.
private struct TodoMonth: View {
    /// Sunday first, in the interface language.
    static func weekdayInitials(language: AppLanguage = .current) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = language.locale
        return calendar.veryShortStandaloneWeekdaySymbols
    }

    @Binding var month: Date
    @Binding var filter: TodoFilter
    let items: [TodoItem]
    private var cal: Calendar { .current }

    var body: some View {
        let busy = Set(items.filter { !$0.done && !$0.isArchived }.compactMap(\.due))
        VStack(spacing: 4) {
            HStack {
                Text(month.formatted(.dateTime.month(.wide).year().locale(AppLanguage.current.locale)).firstUpper)
                    .font(.headline)
                Spacer()
                arrow("chevron.left", -1, String(localized: "Previous month"))
                arrow("chevron.right", 1, String(localized: "Next month"))
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2) {
                ForEach(0..<7, id: \.self) { i in
                    Text(Self.weekdayInitials()[(cal.firstWeekday - 1 + i) % 7])
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                }
                ForEach(Array(TodoList.monthCells(month).enumerated()), id: \.offset) { _, day in
                    if let day { cell(day, busy: busy.contains(cal.startOfDay(for: day))) } else { Color.clear.frame(height: 28) }
                }
            }
        }
    }

    private func arrow(_ symbol: String, _ step: Int, _ help: String) -> some View {
        Button { month = cal.date(byAdding: .month, value: step, to: month) ?? month } label: {
            Image(systemName: symbol).frame(width: 20, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }

    private func cell(_ day: Date, busy: Bool) -> some View {
        let selected = filter == .day(day)
        return Button { filter = selected ? .all : .day(day) } label: {
            VStack(spacing: 1) {
                Text("\(cal.component(.day, from: day))")
                    .font(.system(size: 11.5, weight: cal.isDateInToday(day) ? .bold : .regular))
                    .foregroundStyle(cal.isDateInToday(day) ? Color.accentColor : .primary)
                Circle().fill(busy ? Color.orange : .clear).frame(width: 4, height: 4)
            }
            .frame(maxWidth: .infinity).frame(height: 28)
            .background(selected ? Color.white.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first.flatMap(UUID.init(uuidString:)) else { return false }
            TodoStore.shared.setDue(day, for: id)
            return true
        }
    }
}
