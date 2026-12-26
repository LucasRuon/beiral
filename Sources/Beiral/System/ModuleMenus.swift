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
        menu.addItem(MenuAction(String(localized: "Open History (\(ShortcutAction.clipboard.label))")) { ClipShelfController.shared.show() })
        menu.addItem(.separator())
        if history.recording {
            menu.addItem(MenuAction(String(localized: "Pause for 15 Minutes")) { history.pause(for: 15 * 60) })
            menu.addItem(MenuAction(String(localized: "Pause for 1 Hour")) { history.pause(for: 3600) })
            menu.addItem(MenuAction(String(localized: "Pause Until I Resume")) { history.pause(for: nil) })
        } else {
            let until = history.pausedUntil.map { String(localized: " (paused until \($0.formatted(date: .omitted, time: .shortened)))") } ?? ""
            menu.addItem(MenuAction(String(localized: "Resume Capture\(until)")) { history.unpause() })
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
        case .image: item.title ?? String(localized: "Image \(String(item.width)) × \(String(item.height))")
        case .file: item.title ?? item.fileNames
        default: item.sensitive == nil ? item.title ?? item.text : item.shownText
        }
        let line = raw.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return line.count > 44 ? line.prefix(44) + "…" : line.isEmpty ? String(localized: "(blank)") : line
    }

    static func tray(_ menu: NSMenu) {
        let store = TrayStore.shared
        menu.addItem(MenuAction(String(localized: "Open the Shelf")) { NotificationCenter.default.post(name: .beiralShowTray, object: nil, userInfo: ["held": true]) })
        menu.addItem(MenuAction(String(localized: "Keep Clipboard")) {
            if !TrayIntake.add(from: .general, completion: {
                if $0 { NotificationCenter.default.post(name: .beiralShowTray, object: nil) }
            }) { NSSound.beep() }
        })
        if store.canRestore {
            menu.addItem(MenuAction(String(localized: "Restore Last Removed")) { store.restoreLastRemoved() })
        }
    }
}
