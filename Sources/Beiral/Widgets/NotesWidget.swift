import SwiftUI

struct Note: Identifiable, Codable, Equatable {
    var id = UUID()
    var text = ""
    var modified = Date()
    /// The same text with formatting (RTF). `text` remains the source for the title and list display.
    var rtf: Data?
    /// The note color (`NoteTint`), if any.
    var color: String?
    var tint: NoteTint? { color.flatMap(NoteTint.init(rawValue:)) }
    var title: String { NoteFormatting.title(of: text) }
}

@MainActor
final class NotesStore: ObservableObject {
    static let shared = NotesStore()
    @Published var notes: [Note] { didSet { DelayedSaver.shared.schedule("notes") { JSONStore.save(self.notes, as: "notes") } } }
    @Published var selected: UUID?
    private init() {
        let loaded: [Note] = JSONStore.load("notes") ?? []
        notes = loaded
        selected = loaded.first?.id
    }

    func create() {
        // Reuse an empty note instead of piling up several.
        if let empty = notes.first(where: { $0.text.isEmpty }) { selected = empty.id; return }
        let n = Note()
        notes.insert(n, at: 0)
        selected = n.id
    }

    func delete(_ id: UUID) {
        notes.removeAll { $0.id == id }
        if selected == id { selected = notes.first?.id }
    }

    /// Changing the color leaves the date unchanged, so the note does not move up the list.
    func setTint(_ tint: NoteTint?, for id: UUID) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[i].color = tint?.rawValue
    }

    func update(_ id: UUID, text: String, rtf: Data?) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        guard notes[i].text != text || notes[i].rtf != rtf else { return }
        notes[i].text = text
        notes[i].rtf = rtf
        notes[i].modified = Date()
    }
}

struct NotesWidget: View {
    /// In the Home row: the list becomes a menu above the text.
    var compact = false
    @ObservedObject private var store = NotesStore.shared
    @StateObject private var editor = NoteEditorController()
    /// The compact trash button stays visible beside "New note": the first click only asks for confirmation.
    @State private var confirming: UUID?

    private var sorted: [Note] { store.notes.sorted { $0.modified > $1.modified } }

    var body: some View {
        if compact {
            VStack(spacing: 4) {
                compactBar
                page
            }
        } else {
            HStack(spacing: 10) {
                VStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Button { store.create() } label: {
                            Label("New Note", systemImage: "square.and.pencil")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(maxWidth: .infinity).frame(height: 26)
                                .background(.white.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        barButton("macwindow", String(localized: "Open the Notes window")) { AppWindowController.showNotes() }
                    }
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 2) {
                            ForEach(sorted) { n in
                                NoteRow(note: n, selected: store.selected == n.id)
                            }
                        }
                    }
                }
                .frame(width: 150)

                page.background((store.notes.first { $0.id == store.selected }?.tint?.color ?? .white).opacity(0.07),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    private var compactBar: some View {
        HStack(spacing: 4) {
            Menu(store.notes.first { $0.id == store.selected }?.title ?? String(localized: "Notes")) {
                ForEach(sorted) { n in Button(n.title) { store.selected = n.id } }
            }
            .menuStyle(.borderlessButton)
            .font(.system(size: 12, weight: .semibold))
            .frame(maxWidth: .infinity, alignment: .leading)
            barButton("square.and.pencil", String(localized: "New note")) { store.create() }
            barButton("macwindow", String(localized: "Open the Notes window")) { AppWindowController.showNotes() }
            if let id = store.selected {
                if confirming == id {
                    Button(String(localized: "delete.apagar.confirm", defaultValue: "Delete?")) { store.delete(id); confirming = nil }
                        .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(.red)
                        .task {
                            // Without a second click, revert to the trash button.
                            try? await Task.sleep(for: .seconds(3))
                            if !Task.isCancelled { confirming = nil }
                        }
                } else {
                    barButton("trash", String(localized: "Delete note")) { confirming = id }
                }
            }
        }
    }

    private func barButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).help(help)
    }

    @ViewBuilder private var page: some View {
        if let note = store.notes.first(where: { $0.id == store.selected }) {
            VStack(spacing: 0) {
                NoteToolbar(controller: editor).padding(.horizontal, 8).padding(.top, compact ? 0 : 5)
                NoteEditor(note: note, controller: editor)
                    .padding(.horizontal, 4).padding(.bottom, 4)
                    .id(note.id)
            }
        } else {
            Text("Create a note to get started.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct NoteRow: View {
    let note: Note
    let selected: Bool
    @ObservedObject private var store = NotesStore.shared
    @State private var hovering = false

    var body: some View {
        HStack {
            if let tint = note.tint { Circle().fill(tint.color).frame(width: 7, height: 7) }
            Text(note.title).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 0)
            if hovering {
                Button { store.delete(note.id) } label: {
                    Image(systemName: "trash").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8).frame(height: 26)
        .background(selected ? Color.white.opacity(0.18) : hovering ? .white.opacity(0.07) : .clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { store.selected = note.id }
        .onHover { hovering = $0 }
    }
}
