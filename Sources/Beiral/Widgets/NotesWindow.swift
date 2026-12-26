import AppKit
import SwiftUI

/// Notes window: search and list on the left; color editor, export, and sending to Notes on the right.
struct NotesWindowView: View {
    @ObservedObject private var store = NotesStore.shared
    @StateObject private var editor = NoteEditorController()
    @State private var query = ""
    @State private var deleting: UUID?
    @State private var message: String?

    private var shown: [Note] {
        store.notes.filter { TextSearch.matches($0.text, query) }.sorted { $0.modified > $1.modified }
    }
    /// Keep the current note open even if editing removes it from search results; changing the search switches notes.
    private var current: Note? { store.notes.first { $0.id == store.selected } ?? shown.first }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 230)
            Divider()
            if let note = current { page(note) } else {
                Text("Create a note to get started.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: query) { _, _ in
            if let first = shown.first, !shown.contains(where: { $0.id == store.selected }) { store.selected = first.id }
        }
        .alert("Delete this note?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button(String(localized: "delete.apagar", defaultValue: "Delete"), role: .destructive) { if let deleting { store.delete(deleting) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The note doesn’t go to the Trash: it is gone for good.")
        }
        .alert("Notes", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") {}
        } message: {
            Text(message ?? "")
        }
    }

    private var sidebar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                SearchField(prompt: String(localized: "Search notes"), text: $query)
                Button { query = ""; store.create() } label: { Image(systemName: "square.and.pencil") }
                    .help("New note (⌘N)")
                    .keyboardShortcut("n")
            }
            .padding([.horizontal, .top], 10)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(shown) { note in row(note) }
                    if shown.isEmpty && !query.isEmpty {
                        Text("No results.").font(.callout).foregroundStyle(.secondary).padding(.top, 20)
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 8)
            }
        }
    }

    private func row(_ note: Note) -> some View {
        Button { store.selected = note.id } label: {
            HStack(spacing: 8) {
                Circle().fill(note.tint?.color ?? .clear).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(note.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(note.modified.formatted(.dateTime.day().month().hour().minute()))
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(current?.id == note.id ? Color.white.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { Button(String(localized: "delete.apagar.ellipsis", defaultValue: "Delete…"), role: .destructive) { deleting = note.id } }
    }

    private func page(_ note: Note) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                NoteToolbar(controller: editor)
                NoteColorPicker(note: note)
                Menu {
                    ForEach(NoteExport.Format.allCases) { f in Button(f.title) { export(note.id, as: f) } }
                    Divider()
                    Button("Send to Notes") { send(note.id) }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .fixedSize()
                Button { deleting = note.id } label: { Image(systemName: "trash") }.help("Delete Note")
            }
            .padding(10)
            Divider()
            NoteEditor(note: note, controller: editor)
                .padding(8)
                .background((note.tint?.color ?? .clear).opacity(0.07))
                .id(note.id)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The note as it is now, rather than when the menu was built.
    private func note(_ id: UUID) -> Note? { store.notes.first { $0.id == id } }

    private func export(_ id: UUID, as format: NoteExport.Format) {
        guard let title = note(id)?.title, let window = NSApp.keyWindow else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.type]
        panel.nameFieldStringValue = NoteExport.fileName(title) + "." + format.rawValue
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url, let note = note(id) else { return }
            do {
                guard let data = NoteExport.data(note, as: format) else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: url, options: .atomic)
            } catch {
                message = String(localized: "Couldn’t export: \(error.localizedDescription)")
            }
        }
    }

    private func send(_ id: UUID) {
        guard let note = note(id) else { return }
        // The first call waits for the Automation dialog: running off the main thread keeps the notch responsive.
        Task {
            let failure = await Task.detached { NoteExport.sendToAppleNotes(note) }.value
            message = failure ?? String(localized: "Note created in Notes.")
        }
    }
}

struct SearchField: View {
    let prompt: String
    @Binding var text: String
    var body: some View {
        TextField(prompt, text: $text)
            .textFieldStyle(.roundedBorder)
    }
}

/// Dot showing the note color; change it through the menu.
struct NoteColorPicker: View {
    let note: Note
    var body: some View {
        Menu {
            Button("No color") { NotesStore.shared.setTint(nil, for: note.id) }
            ForEach(NoteTint.allCases) { t in Button(t.title) { NotesStore.shared.setTint(t, for: note.id) } }
        } label: {
            Label(note.tint?.title ?? String(localized: "Color"), systemImage: "paintpalette")
        }
        .fixedSize()
        .help("Note color")
    }
}

/// Available note colors.
enum NoteTint: String, CaseIterable, Identifiable {
    case yellow, orange, red, purple, blue, green
    var id: String { rawValue }
    var title: String {
        switch self {
        case .yellow: String(localized: "Yellow")
        case .orange: String(localized: "Orange")
        case .red: String(localized: "Red")
        case .purple: String(localized: "Purple")
        case .blue: String(localized: "Blue")
        case .green: String(localized: "Green")
        }
    }
    var color: Color {
        switch self {
        case .yellow: .yellow
        case .orange: .orange
        case .red: .red
        case .purple: .purple
        case .blue: .blue
        case .green: .green
        }
    }
}
