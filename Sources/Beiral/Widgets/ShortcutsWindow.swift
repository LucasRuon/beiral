import SwiftUI

/// The action being edited in the window (chosen by the widget when requesting "Edit…").
@MainActor
final class QuickActionSelection: ObservableObject {
    static let shared = QuickActionSelection()
    @Published var id: UUID?
}

/// "Shortcuts and scripts" window: add, edit, reorder, and test actions for the Shortcuts widget.
struct QuickActionsWindowView: View {
    @ObservedObject private var store = QuickActionStore.shared
    @ObservedObject private var selection = QuickActionSelection.shared
    @State private var deleting: QuickAction?
    @State private var installed: [String] = []

    private var current: QuickAction? { store.actions.first { $0.id == selection.id } ?? store.actions.first }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 230)
            Divider()
            if let action = current { editor(action) } else {
                Text("Add a shortcut, a script or an app to get started.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { installed = await QuickActionStore.installedShortcuts() }
        .alert("Remove “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Remove", role: .destructive) { if let deleting { store.remove(deleting) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var sidebar: some View {
        VStack(spacing: 8) {
            List(selection: Binding(get: { current?.id }, set: { if let id = $0 { selection.id = id } })) {
                ForEach(store.actions) { a in
                    Label(a.name.isEmpty ? String(localized: "No name") : a.name, systemImage: a.kind.symbol).lineLimit(1)
                        .tag(a.id)
                        .contextMenu { Button("Remove…", role: .destructive) { deleting = a } }
                }
                .onMove { store.move(from: $0, to: $1) }
            }
            HStack {
                Menu("Add") {
                    ForEach(QuickAction.Kind.allCases) { kind in
                        Button(kind.title) {
                            let new = QuickAction(name: "", kind: kind, command: "")
                            store.add(new)
                            selection.id = new.id
                        }
                    }
                }
                .fixedSize()
                Spacer()
                Text("Drag to reorder").font(.caption).foregroundStyle(.secondary)
            }
            .padding([.horizontal, .bottom], 10)
        }
    }

    private func field<T>(_ action: QuickAction, _ key: WritableKeyPath<QuickAction, T>) -> Binding<T> {
        Binding(get: { (store.actions.first { $0.id == action.id } ?? action)[keyPath: key] },
                set: { value in
                    guard var new = store.actions.first(where: { $0.id == action.id }) else { return }
                    new[keyPath: key] = value
                    store.update(new)
                })
    }

    private func editor(_ action: QuickAction) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Name", text: field(action, \.name)).textFieldStyle(.roundedBorder)
            Picker("Type", selection: field(action, \.kind)) {
                ForEach(QuickAction.Kind.allCases) { Text($0.title).tag($0) }
            }
            if action.kind == .script {
                ScriptEditor(text: field(action, \.command))
                    .padding(6)
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .id(action.id)
                Text("Runs in zsh as a login shell, and is stopped after 60 s.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                HStack {
                    TextField(action.kind.placeholder, text: field(action, \.command)).textFieldStyle(.roundedBorder)
                    if action.kind == .shortcut && !installed.isEmpty {
                        Menu("Choose") {
                            ForEach(installed, id: \.self) { name in
                                Button(name) {
                                    field(action, \.command).wrappedValue = name
                                    if field(action, \.name).wrappedValue.isEmpty { field(action, \.name).wrappedValue = name }
                                }
                            }
                        }
                        .fixedSize()
                    }
                }
                Spacer(minLength: 0)
            }
            HStack {
                switch store.results[action.id] {
                case .running: ProgressView().controlSize(.small)
                case .ok: Label("It worked", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed(let why): Label(why, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).lineLimit(2)
                case nil: EmptyView()
                }
                Spacer()
                Button("Remove…", role: .destructive) { deleting = action }
                Button("Run") { store.run(action) }
                    .disabled(action.command.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Plain text script editor: `TextEditor` would replace quotes and hyphens with the system's smart variants.
struct ScriptEditor: NSViewRepresentable {
    @Binding var text: String

    static func configure(_ view: NSTextView) {
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.textColor = .labelColor
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.smartInsertDeleteEnabled = false
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        if let view = scroll.documentView as? NSTextView {
            Self.configure(view)
            view.delegate = context.coordinator
            view.string = text
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.text = $text
        if let view = scroll.documentView as? NSTextView, view.string != text { view.string = text }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func textDidChange(_ notification: Notification) {
            if let view = notification.object as? NSTextView { text.wrappedValue = view.string }
        }
    }
}
