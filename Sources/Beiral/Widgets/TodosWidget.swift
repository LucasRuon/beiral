import SwiftUI

struct TodosWidget: View {
    @ObservedObject private var store = TodoStore.shared
    @State private var draft = ""
    @FocusState private var focused: Bool

    private var shown: [TodoItem] { store.items.filter { !$0.isArchived } }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "plus.circle.fill").foregroundStyle(.secondary)
                TextField("New to-do", text: $draft)
                    .textFieldStyle(.plain).font(.system(size: 13))
                    .focused($focused)
                    .onSubmit { store.add(draft); draft = ""; focused = true }
                if shown.contains(where: \.done) {
                    Button("Archive Done") { store.archiveDone() }
                        .buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Button { AppWindowController.showTodos() } label: {
                    Image(systemName: "macwindow").font(.system(size: 11, weight: .semibold))
                        .frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Open the To-dos window")
            }
            .padding(.horizontal, 12).frame(height: 32)
            .background(.white.opacity(0.09), in: Capsule())

            if shown.isEmpty {
                Text("Nothing to do. Type above and press Return.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 2) {
                        ForEach(shown) { item in TodoRow(item: item) }
                    }
                }
            }
        }
    }
}

private struct TodoRow: View {
    let item: TodoItem
    @ObservedObject private var store = TodoStore.shared
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            TodoCheck(item: item)
            Text(item.text)
                .font(.system(size: 12.5))
                .strikethrough(item.done)
                .foregroundStyle(item.done ? .secondary : .primary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if hovering {
                FocusTimerButton(item: item)
                Button { store.remove(item.id) } label: {
                    Image(systemName: "trash").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).help(String(localized: "delete.apagar", defaultValue: "Delete"))
            } else if let due = item.due {
                Text(TodoList.dueLabel(due, now: Date())).font(.system(size: 10))
                    .foregroundStyle(TodoList.isLate(item, now: Date()) ? Color.red : .secondary)
            }
        }
        .padding(.horizontal, 8).frame(height: 26)
        .background(hovering ? Color.white.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovering = $0 }
    }
}

struct TodoCheck: View {
    let item: TodoItem
    var body: some View {
        Button { TodoStore.shared.toggle(item.id) } label: {
            Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 15))
                .foregroundStyle(item.done ? Color.green : .white.opacity(0.7))
        }
        .buttonStyle(.plain)
        .help(item.done ? "Reopen" : "Complete")
    }
}

/// Começa um timer de foco com o nome da tarefa (aparece no notch); com um em andamento, o botão o cancela.
struct FocusTimerButton: View {
    let item: TodoItem
    @ObservedObject private var timers = TimerService.shared

    private var running: NotchTimer? { timers.timers.first { $0.todo == item.id && !$0.isFinished } }

    var body: some View {
        if let running {
            Button { timers.cancel(running.id) } label: {
                Image(systemName: "stop.circle.fill").font(.system(size: 13)).foregroundStyle(.orange)
            }
            .buttonStyle(.plain).help("Cancel the focus timer")
        } else {
            Menu {
                ForEach([15, 25, 50], id: \.self) { m in Button("\(m)-minute focus") { timers.start(Double(m * 60), name: item.text, todo: item.id) } }
            } label: {
                Image(systemName: "timer").font(.system(size: 12))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(.secondary).help("Focus timer")
        }
    }
}
