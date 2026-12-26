import AppKit
import Combine
import SwiftUI

/// "Arquivos ao lado do notch fechado": o Tray vira uma atividade de baixa prioridade, com o ícone e a contagem
/// ou com miniaturas que se arrastam dali mesmo.
@MainActor
final class TrayShortcut {
    static let shared = TrayShortcut()
    private var watch: AnyCancellable?
    /// Arrastando um arquivo tirado do notch fechado: ele não abre embaixo do próprio arrasto.
    static var isDragging = false

    func start() {
        let prefs = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).map { _ in () }.prepend(())
        watch = TrayStore.shared.$items.combineLatest(prefs)
            .map { items, _ in AppModule.tray.isOn() && UserDefaults.standard.bool(forKey: Pref.trayBeside) ? items.map(\.id) : [] }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { ids in MainActor.assumeIsolated { Self.publish(ids) } }
    }

    private static func publish(_ ids: [String]) {
        guard !ids.isEmpty else { LiveActivityService.shared.remove("trayFiles"); return }
        LiveActivityService.shared.post(activity(ids))
    }

    static func activity(_ ids: [String]) -> LiveActivity {
        LiveActivity(id: "trayFiles", kind: .trayFiles, symbol: "tray.fill", tint: .blue, title: String(localized: "Shelf"),
                     detail: ids.count == 1 ? String(localized: "1 file") : String(localized: "\(ids.count) files"), priority: 1,
                     // As miniaturas mostram os três primeiros: trocar um deles redesenha.
                     target: ids.prefix(3).joined(separator: "\n"), inlineDetail: "\(ids.count)")
    }
}

/// Até três miniaturas do Tray, cada uma arrastável.
struct TrayShortcutStrip: View {
    let height: CGFloat
    @ObservedObject private var store = TrayStore.shared

    var body: some View {
        HStack(spacing: 4) {
            ForEach(store.items.prefix(3)) { item in Mini(item: item, side: height) }
            if store.items.count > 3 {
                Text("+\(store.items.count - 3)").font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.75)).fixedSize()
            }
        }
    }

    private struct Mini: View {
        let item: TrayStore.Item
        let side: CGFloat
        @State private var icon: NSImage?
        @Environment(\.notchModel) private var notchModel

        var body: some View {
            Image(nsImage: icon ?? NSWorkspace.shared.icon(forFile: item.url.path))
                .resizable().scaledToFit().frame(width: side, height: side)
                .contentShape(Rectangle())
                .onTapGesture { withAnimation(NotchModel.openAnimation) { notchModel?.open(showing: .tray) } }
                .onDrag {
                    TrayShortcut.isDragging = true
                    TrayStore.isDraggingOut = true
                    return TrayContent(item.url).itemProvider
                }
                .help(item.name)
                .task(id: item.url) { if let img = await Thumbnail.load(at: item.url) { icon = img } }
        }
    }
}
