import AppKit
import SwiftUI

/// Janela das notas: busca e lista à esquerda, editor com cores, exportação e envio ao app Notas à direita.
struct NotesWindowView: View {
    @ObservedObject private var store = NotesStore.shared
    @StateObject private var editor = NoteEditorController()
    @State private var query = ""
    @State private var deleting: UUID?
    @State private var message: String?

    private var shown: [Note] {
        store.notes.filter { TextSearch.matches($0.text, query) }.sorted { $0.modified > $1.modified }
    }
    /// A nota aberta continua aberta mesmo que a edição a tire da busca; quem troca é a busca.
    private var current: Note? { store.notes.first { $0.id == store.selected } ?? shown.first }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 230)
            Divider()
            if let note = current { page(note) } else {
                Text("Crie uma nota para começar.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: query) { _, _ in
            if let first = shown.first, !shown.contains(where: { $0.id == store.selected }) { store.selected = first.id }
        }
        .alert("Apagar esta nota?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Apagar", role: .destructive) { if let deleting { store.delete(deleting) } }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Ela não vai para o lixo: some de vez.")
        }
        .alert("Notas", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") {}
        } message: {
            Text(message ?? "")
        }
    }

    private var sidebar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                SearchField(prompt: "Buscar nas notas", text: $query)
                Button { query = ""; store.create() } label: { Image(systemName: "square.and.pencil") }
                    .help("Nova nota (⌘N)")
                    .keyboardShortcut("n")
            }
            .padding([.horizontal, .top], 10)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(shown) { note in row(note) }
                    if shown.isEmpty && !query.isEmpty {
                        Text("Nada encontrado.").font(.callout).foregroundStyle(.secondary).padding(.top, 20)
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
        .contextMenu { Button("Apagar…", role: .destructive) { deleting = note.id } }
    }

    private func page(_ note: Note) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                NoteToolbar(controller: editor)
                NoteColorPicker(note: note)
                Menu {
                    ForEach(NoteExport.Format.allCases) { f in Button(f.title) { export(note.id, as: f) } }
                    Divider()
                    Button("Enviar ao app Notas") { send(note.id) }
                } label: {
                    Label("Exportar", systemImage: "square.and.arrow.up")
                }
                .fixedSize()
                Button { deleting = note.id } label: { Image(systemName: "trash") }.help("Apagar nota")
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

    /// A nota como está agora, e não a de quando o menu foi montado.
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
                message = "Não foi possível exportar: \(error.localizedDescription)"
            }
        }
    }

    private func send(_ id: UUID) {
        guard let note = note(id) else { return }
        // A primeira vez espera o diálogo de Automação: fora da thread principal, o notch não congela.
        Task {
            let failure = await Task.detached { NoteExport.sendToAppleNotes(note) }.value
            message = failure ?? "Nota criada no app Notas."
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

/// Bolinha com a cor da nota; o menu troca.
struct NoteColorPicker: View {
    let note: Note
    var body: some View {
        Menu {
            Button("Sem cor") { NotesStore.shared.setTint(nil, for: note.id) }
            ForEach(NoteTint.allCases) { t in Button(t.title) { NotesStore.shared.setTint(t, for: note.id) } }
        } label: {
            Label(note.tint?.title ?? "Cor", systemImage: "paintpalette")
        }
        .fixedSize()
        .help("Cor da nota")
    }
}

/// As cores que uma nota pode ter.
enum NoteTint: String, CaseIterable, Identifiable {
    case yellow, orange, red, purple, blue, green
    var id: String { rawValue }
    var title: String {
        switch self {
        case .yellow: "Amarelo"
        case .orange: "Laranja"
        case .red: "Vermelho"
        case .purple: "Roxo"
        case .blue: "Azul"
        case .green: "Verde"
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
