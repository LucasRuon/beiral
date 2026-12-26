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
                Text("A área de transferência está desligada.").font(.system(size: 12)).foregroundStyle(.secondary)
                Button("Ligar") { enabled = true }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if history.entries.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "doc.on.clipboard").font(.system(size: 24))
                Text("Copie algo e ele aparece aqui.").font(.system(size: 12))
                Text(history.locked != nil ? "Histórico salvo trancado: veja os Ajustes."
                     : persist ? "O histórico é salvo cifrado neste Mac." : "O histórico fica só na memória e é apagado ao sair.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .foregroundStyle(.white.opacity(0.8))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 6) {
                HStack {
                    Text(history.locked != nil ? "Histórico salvo trancado: veja os Ajustes"
                         : "\(history.entries.count) item(ns) · clique para copiar")
                        .font(.system(size: 10)).foregroundStyle(history.locked != nil ? .orange : .secondary).lineLimit(1)
                    Spacer()
                    Button("Prateleira") { ClipShelfController.shared.show() }
                        .help("Buscar e organizar (\(ShortcutAction.clipboard.label))")
                    Button("Limpar") { history.clearHistory() }
                        .help("Mantém favoritos e itens de pinboards")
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
                    Text("Imagem \(entry.width)×\(entry.height)").font(.system(size: 12))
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
                    Label("Copiado", systemImage: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(.green)
                } else if let src = entry.appName {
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
                Button("Copiar link limpo") { ClipboardHistory.shared.copyCleanLink(entry) }
            }
            Button("Excluir", role: .destructive) { ClipboardHistory.shared.remove(entry) }
        }
    }
}
