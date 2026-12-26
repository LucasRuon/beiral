import SwiftUI

/// Os itens recentes, dentro do notch. A busca, os filtros e os pinboards ficam na prateleira (⌃⌘6).
struct ClipboardWidget: View {
    @ObservedObject private var history = ClipboardHistory.shared
    @AppStorage(Pref.clipboardHistory) private var enabled = true
    @AppStorage(Pref.clipboardPersist) private var persist = false
    @AppStorage(Pref.clipboardShowInSharing) private var showInSharing = false
    @State private var copiedID: UUID?

    var body: some View {
        content.onAppear { history.prune() }
            .hiddenFromScreenSharing(!showInSharing)
    }

    @ViewBuilder private var content: some View {
        if !enabled {
            VStack(spacing: 6) {
                Text("The clipboard is off.").font(.system(size: 12)).foregroundStyle(.secondary)
                Button("Turn On") { enabled = true }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if history.entries.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "doc.on.clipboard").font(.system(size: 24))
                Text("Copy something and it shows up here.").font(.system(size: 12))
                Text(history.locked != nil ? "Saved history is locked: see Settings."
                     : persist ? "The history is saved encrypted on this Mac." : "The history stays only in memory and is deleted on quit.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .foregroundStyle(.white.opacity(0.8))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 6) {
                HStack {
                    Text(history.locked != nil ? "Saved history is locked: see Settings"
                         : "\(history.entries.count) item(s) · click to copy")
                        .font(.system(size: 10)).foregroundStyle(history.locked != nil ? .orange : .secondary).lineLimit(1)
                    Spacer()
                    Button("Clipboard Panel") { ClipShelfController.shared.show() }
                        .help("Search and organize (\(ShortcutAction.clipboard.label))")
                    Button("Clear") { history.clearHistory() }
                        .help("Keeps favorites and pinboard items")
                }
                .buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(.secondary)
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 3) {
                        ForEach(history.entries) { e in
                            ClipRow(entry: e, copied: copiedID == e.id) {
                                guard history.copy(e) else { return }
                                copiedID = e.id
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if copiedID == e.id { copiedID = nil } }
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct ClipRow: View {
    let entry: ClipItem
    let copied: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                switch entry.kind {
                case .image:
                    if let i = ClipboardHistory.shared.thumbnail(entry) {
                        Image(nsImage: i).resizable().scaledToFill().frame(width: 28, height: 20).clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    Text("Image \(entry.width)×\(entry.height)").font(.system(size: 12))
                case .color:
                    let c = RGBA(entry.text.trimmingCharacters(in: .whitespacesAndNewlines))
                    RoundedRectangle(cornerRadius: 4).fill(Color(.sRGB, red: c?.r ?? 0, green: c?.g ?? 0, blue: c?.b ?? 0, opacity: c?.a ?? 1))
                        .frame(width: 18, height: 18)
                    Text(entry.text).font(.system(size: 12, design: .monospaced)).lineLimit(1)
                case .text, .link, .file:
                    Image(systemName: entry.kind.symbol).frame(width: 18).foregroundStyle(.secondary)
                    Text(entry.kind == .file ? entry.fileNames : entry.shownText.trimmingCharacters(in: .whitespacesAndNewlines)
                            .prefix(300).replacingOccurrences(of: "\n", with: " ⏎ "))
                        .font(.system(size: 12)).lineLimit(1)
                }
                if let title = entry.title {
                    Text(title).font(.system(size: 10, weight: .semibold)).lineLimit(1).layoutPriority(1)
                }
                Spacer(minLength: 6)
                if copied {
                    Label("Copied", systemImage: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(.green)
                } else if let src = entry.sourceName {
                    Text(src).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
                if entry.favorite { Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.yellow) }
                if hovering {
                    Button { ClipboardHistory.shared.remove(entry) } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9).frame(height: 28)
            .background(.white.opacity(hovering ? 0.14 : 0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            if entry.kind == .link, LinkCleaner.clean(entry.text) != nil {
                Button("Copy Clean Link") { ClipboardHistory.shared.copyCleanLink(entry) }
            }
            Button("Delete", role: .destructive) { ClipboardHistory.shared.remove(entry) }
        }
    }
}
