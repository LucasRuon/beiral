import AppKit

/// Submenu do ícone da barra montado na hora de abrir, para mostrar o estado atual.
@MainActor
final class LazyMenu: NSMenu, NSMenuDelegate {
    private let build: @MainActor (NSMenu) -> Void

    init(_ build: @escaping @MainActor (NSMenu) -> Void) {
        self.build = build
        super.init(title: "")
        delegate = self
    }

    required init(coder: NSCoder) { fatalError() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        removeAllItems()
        build(self)
    }
}

/// O que o ícone da barra oferece da área de transferência (da Prancheta) e da Bandeja (do Ledge).
@MainActor
enum ModuleMenus {
    static let recentCount = 8

    static func clipboard(_ menu: NSMenu) {
        let history = ClipboardHistory.shared
        menu.addItem(MenuAction("Abrir o histórico (\(ShortcutAction.clipboard.label))") { ClipShelfController.shared.show() })
        menu.addItem(.separator())
        if history.recording {
            menu.addItem(MenuAction("Pausar por 15 minutos") { history.pause(for: 15 * 60) })
            menu.addItem(MenuAction("Pausar por 1 hora") { history.pause(for: 3600) })
            menu.addItem(MenuAction("Pausar até eu retomar") { history.pause(for: nil) })
        } else {
            let until = history.pausedUntil.map { " (pausado até \($0.formatted(date: .omitted, time: .shortened)))" } ?? ""
            menu.addItem(MenuAction("Retomar a captura\(until)") { history.unpause() })
        }
        let recent = history.entries.prefix(recentCount)
        guard !recent.isEmpty else { return }
        menu.addItem(.separator())
        for item in recent {
            menu.addItem(MenuAction(title(item)) { history.copy(item) })
        }
    }

    /// Uma linha curta; o que é sensível aparece mascarado, como na prateleira.
    static func title(_ item: ClipItem) -> String {
        let raw: String = switch item.kind {
        case .image: item.title ?? "Imagem \(item.width) × \(item.height)"
        case .file: item.title ?? item.fileNames
        default: item.sensitive == nil ? item.title ?? item.text : item.shownText
        }
        let line = raw.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return line.count > 44 ? line.prefix(44) + "…" : line.isEmpty ? "(em branco)" : line
    }

    static func tray(_ menu: NSMenu) {
        let store = TrayStore.shared
        menu.addItem(MenuAction("Abrir a Bandeja") { NotificationCenter.default.post(name: .beiralShowTray, object: nil, userInfo: ["held": true]) })
        menu.addItem(MenuAction("Guardar a área de transferência") {
            if !TrayIntake.add(from: .general, completion: {
                if $0 { NotificationCenter.default.post(name: .beiralShowTray, object: nil) }
            }) { NSSound.beep() }
        })
        if store.canRestore {
            menu.addItem(MenuAction("Restaurar o último removido") { store.restoreLastRemoved() })
        }
    }
}
