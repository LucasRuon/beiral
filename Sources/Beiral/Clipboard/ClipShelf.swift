import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ClipCardSize: String, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var title: String {
        switch self {
        case .small: String(localized: "Small")
        case .medium: String(localized: "Medium")
        case .large: String(localized: "Large")
        }
    }
    var card: CGSize {
        switch self {
        case .small: CGSize(width: 160, height: 140)
        case .medium: CGSize(width: 190, height: 190)
        case .large: CGSize(width: 224, height: 246)
        }
    }
    /// Cabeçalho, cartões e margens.
    var shelfHeight: CGFloat { card.height + 78 }
}

/// O nome que está sendo escrito no alto da prateleira.
struct ClipNaming: Equatable {
    enum Target: Equatable {
        case newPinboard
        case pinboard(UUID)
        case item(UUID)
    }
    let target: Target
    var text = ""

    var placeholder: String {
        if case .item = target { return String(localized: "Item name (empty removes it)") }
        return String(localized: "Pinboard name")
    }
}

/// O texto que está sendo escrito: um item (`id`) ou um novo.
struct ClipDraft: Equatable {
    var id: UUID?
    var text = ""
}

/// Estado da prateleira aberta: o filtro e o cartão marcado pelo teclado.
@MainActor
final class ClipShelfState: ObservableObject {
    @Published var filter = ClipFilter() { didSet { if filter != oldValue { select(0); selection.clear() } } }
    /// Vários cartões marcados (⌘ e ⇧ clique, ⇧ setas, ⌘A).
    @Published var selection = ClipSelection()
    /// Faltou a Acessibilidade para colar: a prateleira explica e oferece conceder.
    @Published var needsPermission = false
    /// O cartão marcado é guardado pela identidade: uma cópia que chega não troca o que o Return vai copiar.
    @Published var selectedID: UUID?
    private var lastIndex = 0
    /// Pede o foco na busca; muda de número a cada pedido.
    @Published var searchRequest = 0
    @Published var naming: ClipNaming?
    /// Editor de texto aberto. Fica se a prateleira fechar no meio: nada do que foi escrito se perde.
    @Published var draft: ClipDraft?
    /// Itens que entram no pinboard que está sendo criado.
    var pendingPin: [ClipItem] = []
    @Published var shown = false
    @Published var notice: String? { didSet { isCopiedNotice = false } }
    /// The notice on screen is the plain "copied" success, not a warning.
    private(set) var isCopiedNotice = false

    func showCopied(_ label: String = String(localized: "Copied")) {
        notice = label
        isCopiedNotice = true
    }

    var items: [ClipItem] {
        filter.apply(ClipboardHistory.shared.entries, pinboards: ClipboardHistory.shared.library.pinboards)
    }

    /// Valores de `app:`, `tipo:` e `data:` enquanto se digita.
    var suggestions: ClipSearch.Suggestions? {
        ClipSearch.suggestions(for: filter.query, apps: Array(Set(ClipboardHistory.shared.entries.compactMap(\.sourceName))).sorted())
    }

    /// Posição do marcado; se ele saiu da lista, o vizinho que ficou no lugar.
    func selection(in items: [ClipItem]) -> Int {
        items.firstIndex { $0.id == selectedID } ?? min(lastIndex, max(items.count - 1, 0))
    }

    func select(_ index: Int, in list: [ClipItem]? = nil) {
        let list = list ?? items
        lastIndex = min(max(index, 0), max(list.count - 1, 0))
        selectedID = list.indices.contains(lastIndex) ? list[lastIndex].id : nil
    }

    /// Setas; com ⇧, estendem a seleção.
    func move(_ step: Int, extending: Bool = false) {
        let list = items
        let from = selection(in: list)
        let current = list.indices.contains(from) ? list[from].id : nil
        select(from + step, in: list)
        if extending, let selectedID { selection.extend(to: selectedID, in: list.map(\.id), current: current) }
        else { selection.clear() }
    }

    /// Em que itens as ações valem: a seleção, na ordem dela, ou só o marcado.
    func targets(in list: [ClipItem]) -> [ClipItem] {
        if selection.isActive { return selection.ids.compactMap { id in list.first { $0.id == id } } }
        let i = selection(in: list)
        return list.indices.contains(i) ? [list[i]] : []
    }

    func newPinboard(with items: [ClipItem] = []) {
        pendingPin = items
        naming = ClipNaming(target: .newPinboard)
    }

    func commitName() {
        guard let naming else { return }
        self.naming = nil
        let history = ClipboardHistory.shared
        switch naming.target {
        case .newPinboard:
            if let made = history.addPinboard(naming.text), !pendingPin.isEmpty { history.pin(pendingPin, to: made.id, true) }
        case .pinboard(let id): history.renamePinboard(id, to: naming.text)
        case .item(let id):
            if let item = history.entries.first(where: { $0.id == id }) { history.rename(item, to: naming.text) }
        }
        pendingPin = []
    }

    /// Grava o rascunho: item novo (que vira o marcado) ou o texto trocado.
    func commitDraft() {
        guard let draft, !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let history = ClipboardHistory.shared
        if let id = draft.id, history.entries.contains(where: { $0.id == id }) {
            guard history.edit(id, text: draft.text) else { notice = String(localized: "The text couldn’t be saved"); return }
        } else {
            guard let made = history.addText(draft.text) else { notice = String(localized: "The text couldn’t be saved"); return }
            filter = ClipFilter()
            selectedID = made.id
        }
        self.draft = nil
    }

    /// Clique num cartão. `true` quando foi só seleção (⌘ ou ⇧).
    func click(_ item: ClipItem, command: Bool, shift: Bool) -> Bool {
        let list = items
        let marked = selection(in: list)
        let current = list.indices.contains(marked) ? list[marked].id : nil
        var mark = item.id
        if command { mark = selection.toggle(item.id, current: current) ?? item.id }
        else if shift { selection.extend(to: item.id, in: list.map(\.id), current: current) }
        else {
            selection.clear()
            select(list.firstIndex { $0.id == item.id } ?? 0, in: list)
            return false
        }
        select(list.firstIndex { $0.id == mark } ?? 0, in: list)
        return true
    }
}

/// Recebe o teclado sem ativar o Beiral: o app em que você está continua na frente para colar.
private final class ShelfPanel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey?(event) == true { return }
        if event.type == .scrollWheel, scrollSideways(event) { return }
        super.sendEvent(event)
    }

    /// A roda do mouse rola os cartões sem precisar de ⇧ (portado da Prancheta).
    private func scrollSideways(_ event: NSEvent) -> Bool {
        guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX), let root = contentView else { return false }
        func find(_ view: NSView) -> NSScrollView? {
            for sub in view.subviews { if let found = find(sub) { return found } }
            guard let scroll = view as? NSScrollView, let document = scroll.documentView,
                  document.frame.width > scroll.contentView.bounds.width,
                  scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) else { return nil }
            return scroll
        }
        guard let scroll = find(root) else { return false }
        // A roda comum manda "linhas"; o trackpad já manda pontos.
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 14
        let clip = scroll.contentView
        let maxX = max((scroll.documentView?.frame.width ?? 0) - clip.bounds.width, 0)
        clip.scroll(to: NSPoint(x: min(max(clip.bounds.origin.x - delta, 0), maxX), y: clip.bounds.origin.y))
        scroll.reflectScrolledClipView(clip)
        return true
    }
}

/// A prateleira na base da tela (⌃⌘6).
@MainActor
final class ClipShelfController {
    static let shared = ClipShelfController()

    private var panel: ShelfPanel?
    let state = ClipShelfState()
    private let preview = ClipPreviewController()
    private let sharing = ClipSharePicker()
    private var screen: NSScreen?
    private var clickMonitor: Any?
    private var ownClickMonitor: Any?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// O app que estava na frente quando a prateleira abriu: só nele se cola.
    private var target: pid_t?

    var isVisible: Bool { panel != nil }

    func toggle() { if isVisible { hide() } else { show() } }

    func show() {
        guard !isVisible, ClipboardHistory.shared.enabled else { return }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        ClipboardHistory.shared.prune()
        state.filter = ClipFilter()
        state.select(0)
        state.naming = nil
        state.notice = nil
        state.needsPermission = false
        state.selection.clear()
        state.shown = false
        target = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let d = UserDefaults.standard
        let size = ClipCardSize(rawValue: d.string(forKey: Pref.clipboardCardSize) ?? "") ?? .medium
        self.screen = screen
        let frame = NSRect(x: screen.frame.minX, y: screen.frame.minY, width: screen.frame.width, height: size.shelfHeight)
        let panel = ShelfPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        if !d.bool(forKey: Pref.clipboardShowInSharing) { panel.sharingType = .none }
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.onKey = { [weak self] in self?.key($0) ?? false }
        let host = NotchHostingView(rootView: ClipShelfView(state: state, size: size).environment(\.colorScheme, .dark))
        host.sizingOptions = []
        panel.contentView = host
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        // Sem campo com o foco, as setas e o Return são da prateleira.
        DispatchQueue.main.async { [self] in
            panel.makeFirstResponder(nil)
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { state.shown = true }
            if d.bool(forKey: Pref.clipboardFocusSearch) { state.searchRequest += 1 }
        }
        watch()
    }

    func hide() {
        guard let panel else { return }
        preview.hide()
        sharing.close()
        self.panel = nil
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
        if let m = ownClickMonitor { NSEvent.removeMonitor(m); ownClickMonitor = nil }
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
        panel.onKey = nil
        panel.orderOut(nil)
        panel.contentView = nil
    }

    /// Some com clique fora, troca de app ou de Space e antes de a tela bloquear.
    private func watch() {
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { if self?.sharing.isShowing != true { self?.hide() } }
        }
        // O monitor global não vê os cliques nas janelas do próprio Beiral (Ajustes, notch).
        ownClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                if let window = event.window, window !== self?.panel, window !== self?.preview.window,
                   !window.className.contains("Menu"), self?.sharing.isShowing != true { self?.hide() }
            }
            return event
        }
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        for (center, name) in [(workspace, NSWorkspace.didActivateApplicationNotification),
                               (workspace, NSWorkspace.activeSpaceDidChangeNotification),
                               (workspace, NSWorkspace.screensDidSleepNotification),
                               (NotificationCenter.default, NSApplication.didChangeScreenParametersNotification),
                               (distributed, Notification.Name("com.apple.screenIsLocked"))] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.hide() }
            }
            observers.append((center, token))
        }
    }

    // MARK: - Editar e compartilhar

    /// Sem item, um novo.
    func edit(_ item: ClipItem? = nil) {
        preview.hide()
        state.naming = nil
        state.draft = ClipDraft(id: item?.id, text: item?.text ?? "")
    }

    func rename(_ item: ClipItem) {
        state.naming = ClipNaming(target: .item(item.id), text: item.title ?? "")
    }

    func share(_ items: [ClipItem]) {
        guard let view = panel?.contentView else { return }
        sharing.chose = { [weak self] in self?.hide() }
        let objects = ClipShare.objects(items)
        if objects.isEmpty { state.notice = String(localized: "There’s nothing to share") }
        else { sharing.show(objects, in: view) }
    }

    // MARK: - Prévia grande

    func togglePreview(_ item: ClipItem? = nil) {
        if preview.isShown { return preview.hide() }
        let list = state.items
        let i = state.selection(in: list)
        guard let item = item ?? (list.indices.contains(i) ? list[i] : nil), let panel, let screen else { return }
        state.select(list.firstIndex { $0.id == item.id } ?? i, in: list)
        ClipboardHistory.shared.fetchLink(item)
        preview.show(item, above: panel.frame, on: screen, shared: UserDefaults.standard.bool(forKey: Pref.clipboardShowInSharing))
    }

    /// O marcado mudou (setas, busca, exclusão): a prévia acompanha.
    func previewFollows() {
        guard preview.isShown, let panel, let screen else { return }
        let list = state.items
        let i = state.selection(in: list)
        guard list.indices.contains(i) else { return preview.hide() }
        preview.show(list[i], above: panel.frame, on: screen, shared: false)
    }

    /// O texto lido de uma imagem.
    func copyText(_ text: String) {
        ClipboardHistory.shared.copyText(text)
        flash(String(localized: "Text copied"))
    }

    /// O diálogo ativa o app, o que fecharia a prateleira: ela sai antes.
    func confirmClearAll() {
        hide()
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = String(localized: "Clear everything?")
        alert.informativeText = String(localized: "Favorites, categories and the items pinned in them are deleted too.")
        alert.addButton(withTitle: String(localized: "Clear All")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.level = .popUpMenu
        if alert.runModal() == .alertFirstButtonReturn { ClipboardHistory.shared.clearAll() }
    }

    /// Clique e Return: colar no app (de fábrica) ou só copiar, conforme os Ajustes.
    func choose(_ items: [ClipItem], plain: Bool = false) {
        if UserDefaults.standard.bool(forKey: Pref.clipboardPasteDirect) { paste(items, plain: plain) }
        else { copy(items, plain: plain) }
    }

    func copy(_ items: [ClipItem], plain: Bool = false) {
        guard put(items, plain: plain) else { return }
        if UserDefaults.standard.bool(forKey: Pref.clipboardHideAfterCopy) { return hide() }
        if let only = items.first, items.count == 1 { state.selectedID = only.id }
        flashCopied()
    }

    /// Copia e envia ⌘V ao app em que você estava. Sem saber qual é, ou sem Acessibilidade, só copia e explica.
    func paste(_ items: [ClipItem], plain: Bool = false) {
        guard put(items, plain: plain) else { return }
        pasteCopied()
    }

    func copyCleanLink(_ item: ClipItem, paste: Bool = false) {
        guard ClipboardHistory.shared.copyCleanLink(item) else { return }
        if paste { pasteCopied() }
        else if UserDefaults.standard.bool(forKey: Pref.clipboardHideAfterCopy) { hide() } else { flashCopied() }
    }

    private func put(_ items: [ClipItem], plain: Bool) -> Bool {
        guard !items.isEmpty else { return false }
        let history = ClipboardHistory.shared
        let plain = plain || UserDefaults.standard.bool(forKey: Pref.clipboardPlainText)
        let done = items.count == 1 ? history.copy(items[0], plain: plain) : history.copy(items)
        if !done { state.notice = items.count == 1 && items[0].kind == .file ? String(localized: "The file no longer exists") : String(localized: "Couldn’t copy") }
        return done
    }

    /// O que já está na área de transferência vai para o app de destino.
    private func pasteCopied() {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        switch PastePlan.make(trusted: HUDService.hasAccessibility, target: target, frontmost: front,
                              ownPID: ProcessInfo.processInfo.processIdentifier) {
        case .paste(let pid):
            hide()
            ClipPaster.send(to: pid, interrupted: { [weak self] in self?.isVisible == true }) {
                // Com a Pilha ligada, o primeiro dela volta depois de o app ler o que foi colado.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { ClipStackController.shared.reload() }
            }
        case .needsPermission:
            state.needsPermission = true
            state.notice = String(localized: "Copied. To paste directly, allow Accessibility; for now, Esc and ⌘V.")
        case .noTarget:
            state.notice = String(localized: "Copied. There’s no app to paste into.")
        }
    }

    private func flashCopied() {
        state.showCopied()
        clearLater()
    }

    private func flash(_ text: String) {
        state.notice = text
        clearLater()
    }

    /// Clears the notice on screen after a moment, unless another one replaced it.
    private func clearLater() {
        guard let text = state.notice else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [state] in if state.notice == text { state.notice = nil } }
    }

    /// Um só sai mesmo fixado, como sempre; em lote, favoritos e itens com categoria ficam.
    func delete(_ items: [ClipItem]) {
        if let only = items.first, items.count == 1 { ClipboardHistory.shared.remove(only) }
        else if ClipboardHistory.shared.removeLoose(items) > 0 { flash(String(localized: "Favorites and categorized items were kept")) }
        state.selection.clear()
    }

    func addToStack(_ items: [ClipItem]) {
        hide()
        ClipStackController.shared.add(items)
    }

    /// Cartões que as teclas 1–9 alcançam, pelo código da tecla (com ⇧ o caractere vira "!", "@"…).
    private static let digitKeys: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    private func key(_ event: NSEvent) -> Bool {
        let editor = panel?.firstResponder as? NSTextView
        // Acento em composição: Esc e setas são do campo.
        if editor?.hasMarkedText() == true { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // No editor, as teclas são do texto: só ⌘↩ salva e Esc desiste.
        if state.draft != nil {
            if event.keyCode == 53 { state.draft = nil; return true }
            if flags == .command, event.keyCode == 36 || event.keyCode == 76 { state.commitDraft(); return true }
            return false
        }
        if event.keyCode == 53 {   // Esc
            if preview.isShown { preview.hide() }
            else if state.naming != nil { state.naming = nil }
            else if state.selection.isActive { state.selection.clear() }
            else { hide() }
            return true
        }
        if state.naming != nil { return false }
        let items = state.items
        state.selection.keep(items.map(\.id))
        let targets = state.targets(in: items)
        /// Dentro da busca com texto, as teclas de edição são do campo.
        let typing = editor != nil && !state.filter.query.isEmpty
        switch event.keyCode {
        // Espaço abre a prévia grande; na busca com texto é só um espaço.
        case 49 where flags.isEmpty && !typing:
            togglePreview()
            return true
        case 48 where flags.isEmpty:   // Tab aceita a primeira sugestão da busca
            guard let suggestions = state.suggestions, let first = suggestions.options.first else { return false }
            state.filter.query = suggestions.apply(first, to: state.filter.query)
            state.searchRequest += 1
            return true
        case 36, 76:   // Return; com ⇧, sem formatação
            choose(targets, plain: flags.contains(.shift))
            return true
        case 123, 124:   // ← →: na busca com texto, andam no texto até o fim dele
            if typing, let editor {
                let caret = editor.selectedRange()
                if event.keyCode == 123 || caret.length > 0 || caret.location < (editor.string as NSString).length { return false }
            }
            state.move(event.keyCode == 123 ? -1 : 1, extending: flags.contains(.shift))
            return true
        case 126, 125:   // ↑ ↓ andam nos cartões sempre
            state.move(event.keyCode == 126 ? -1 : 1, extending: flags.contains(.shift))
            return true
        case 51 where flags == .command:   // ⌘⌫
            guard !typing, !targets.isEmpty else { return false }
            ClipShelfController.shared.delete(targets)
            return true
        default: break
        }
        if flags == .command || flags == [.command, .shift],
           let n = Self.digitKeys.firstIndex(of: event.keyCode).map({ $0 + 1 })
               ?? event.charactersIgnoringModifiers.flatMap(Int.init), (1...9).contains(n) {
            if items.indices.contains(n - 1) { choose([items[n - 1]], plain: flags.contains(.shift)) }
            return true
        }
        if flags == .command {
            switch event.charactersIgnoringModifiers {
            case "f": state.searchRequest += 1; return true
            case "n": edit(); return true
            case "r" where targets.count == 1: rename(targets[0]); return true
            case "e" where targets.count == 1 && targets[0].isEditable: edit(targets[0]); return true
            case "a" where !typing: state.selection.all(items.map(\.id)); return true
            // Texto marcado na busca é o que se quer copiar.
            case "c" where (editor?.selectedRange().length ?? 0) == 0: copy(targets); return true
            default: break
            }
        }
        // Começou a digitar sem o foco na busca: vai para ela.
        if editor == nil, flags.subtracting(.shift).isEmpty, let c = event.characters, c.count == 1,
           c.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(.punctuationCharacters).contains($0) }) {
            state.filter.query += c
            state.searchRequest += 1
            return true
        }
        return false
    }
}

private struct ClipShelfView: View {
    @ObservedObject var state: ClipShelfState
    let size: ClipCardSize
    @ObservedObject private var history = ClipboardHistory.shared
    @AppStorage(Pref.clipboardShowFilters) private var showFilters = true
    @AppStorage(Pref.clipboardShowCategories) private var showCategories = true
    @AppStorage(Pref.clipboardShowIcons) private var showIcons = true
    @AppStorage(Pref.clipboardCapture) private var capture = true
    @FocusState private var searching: Bool
    @FocusState private var namingFocus: Bool

    var body: some View {
        let items = state.items
        let current = state.selection(in: items)
        VStack(spacing: 10) {
            header
            if items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard").font(.system(size: 24))
                    Text(history.entries.isEmpty ? "Copy something and it shows up here." : "No items found.")
                        .font(.system(size: 12))
                }
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 10) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                ClipCard(item: item, size: size.card,
                                         selected: state.selection.isActive ? state.selection.number(of: item.id) != nil : index == current,
                                         number: state.selection.number(of: item.id), state: state,
                                         pinboards: history.library.pinboards, showIcon: showIcons)
                                .id(item.id)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .frame(height: size.card.height)
                    .onChange(of: state.selectedID) { _, id in
                        if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
                    }
                }
            }
        }
        .padding(.top, 10).padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.black.opacity(0.92), in: UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous))
        .foregroundStyle(.white)
        .overlay { if state.draft != nil { ClipEditor(state: state) } }
        .offset(y: state.shown ? 0 : size.shelfHeight)
        // Excluído pelo mouse ou vencido sai também da seleção.
        .onChange(of: history.entries.map(\.id)) { _, _ in
            state.selection.keep(state.items.map(\.id))
            ClipShelfController.shared.previewFollows()
        }
        .onChange(of: state.selectedID) { _, _ in ClipShelfController.shared.previewFollows() }
        .onChange(of: state.filter) { _, _ in ClipShelfController.shared.previewFollows() }
        .onChange(of: state.searchRequest) { _, _ in
            searching = true
            // O foco novo seleciona tudo: a tecla que abriu a busca seria apagada pela próxima.
            DispatchQueue.main.async { (NSApp.keyWindow?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil) }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search  (app: type: date:)", text: $state.filter.query)
                    .textFieldStyle(.plain)
                    .focused($searching)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10).frame(width: 220, height: 28)
            .background(.white.opacity(0.1), in: Capsule())

            if let suggestions = state.suggestions {
                ForEach(suggestions.options, id: \.self) { option in
                    chip(option.trimmingCharacters(in: .whitespaces), symbol: "text.magnifyingglass", on: option == suggestions.options.first,
                         help: option == suggestions.options.first ? String(localized: "Tab completes") : option) {
                        state.filter.query = suggestions.apply(option, to: state.filter.query)
                        state.searchRequest += 1
                    }
                }
            }
            if showFilters, state.suggestions == nil {
                chip(String(localized: "All"), symbol: "square.grid.2x2", on: state.filter.kind == nil && !state.filter.favorites) {
                    state.filter.kind = nil; state.filter.favorites = false
                }
                chip(nil, symbol: "star.fill", on: state.filter.favorites, help: String(localized: "Favorites")) { state.filter.favorites.toggle() }
                ForEach(ClipKind.allCases) { k in
                    chip(nil, symbol: k.symbol, on: state.filter.kind == k, help: k.plural) {
                        state.filter.kind = state.filter.kind == k ? nil : k
                    }
                }
            }
            if showCategories, state.suggestions == nil {
                Divider().frame(height: 18).padding(.horizontal, 4)
                chip(String(localized: "History"), symbol: "clock", on: state.filter.pinboard == nil) { state.filter.pinboard = nil }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(history.library.pinboards) { board in
                            chip(board.name, symbol: "circle.fill", on: state.filter.pinboard == board.id, tint: ClipCard.tint(board)) {
                                state.filter.pinboard = board.id
                            }
                            .contextMenu {
                                Button("Rename…") { state.naming = ClipNaming(target: .pinboard(board.id), text: board.name) }
                                Menu("Color") {
                                    ForEach(ClipPinboard.palette, id: \.hex) { color in
                                        Button { history.colorPinboard(board.id, color.hex) } label: {
                                            if board.hex == color.hex { Label(color.name, systemImage: "checkmark") } else { Text(color.name) }
                                        }
                                    }
                                }
                                Button("Delete Pinboard", role: .destructive) {
                                    if state.filter.pinboard == board.id { state.filter.pinboard = nil }
                                    history.removePinboard(board.id)
                                }
                            }
                        }
                    }
                }
                .fixedSize(horizontal: history.library.pinboards.count < 6, vertical: true)
                if state.naming == nil {
                    chip(nil, symbol: "plus", on: false, help: String(localized: "New pinboard")) { state.newPinboard() }
                }
            }
            // Fora do bloco dos pinboards: renomear um item e "Novo pinboard…" do cartão valem com eles escondidos.
            if let naming = state.naming {
                TextField(naming.placeholder, text: Binding(get: { state.naming?.text ?? "" }, set: { state.naming?.text = $0 }))
                    .textFieldStyle(.plain).font(.system(size: 12))
                    .padding(.horizontal, 10).frame(width: 190, height: 26)
                    .background(.white.opacity(0.14), in: Capsule())
                    .focused($namingFocus)
                    .onSubmit { state.commitName() }
                    .onAppear { namingFocus = true }
                    .id(naming.target == .newPinboard)
            }
            Spacer(minLength: 8)
            if state.selection.isActive {
                Text("\(state.selection.ids.count) selected").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                chip(String(localized: "Paste"), symbol: "arrow.down.doc", on: true, help: String(localized: "Paste the selected (↩)")) {
                    ClipShelfController.shared.paste(state.targets(in: state.items))
                }
                chip(nil, symbol: "square.and.arrow.up", on: false, help: String(localized: "Share the selected")) {
                    ClipShelfController.shared.share(state.targets(in: state.items))
                }
                chip(nil, symbol: "square.stack.3d.up", on: false, help: String(localized: "Add to the Stack, in the chosen order")) {
                    ClipShelfController.shared.addToStack(state.targets(in: state.items))
                }
            }
            if state.needsPermission {
                chip(String(localized: "Allow…"), symbol: "accessibility", on: true, help: String(localized: "Grant Accessibility to Beiral"), tint: .orange) {
                    ClipShelfController.shared.hide()
                    HUDService.requestAccessibility()
                }
            }
            if let notice = state.notice ?? (history.locked != nil ? String(localized: "Saved history is locked: see Settings")
                                             : history.saveFailed ? String(localized: "The history couldn’t be saved") : nil) {
                Text(notice).font(.system(size: 11, weight: .semibold)).foregroundStyle(state.isCopiedNotice ? .green : .orange)
            }
            chip(nil, symbol: "square.and.pencil", on: false, help: String(localized: "New text (⌘N)")) { ClipShelfController.shared.edit() }
            chip(nil, symbol: "square.stack.3d.up.fill", on: ClipStackController.shared.isActive,
                 help: String(localized: "Stack: paste one item at a time (\(ShortcutAction.stack.label))")) {
                ClipShelfController.shared.hide()
                ClipStackController.shared.toggle()
            }
            pauseControl
            Menu {
                Button("Clear History") { history.clearHistory() }
                Button("Clear Everything…", role: .destructive) { ClipShelfController.shared.confirmClearAll() }
                Divider()
                Button("Settings…") {
                    ClipShelfController.shared.hide()
                    SettingsWindowController.shared.show(page: .clipboard)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .padding(.horizontal, 16).frame(height: 28)
    }

    /// Gravando: o menu pausa por um tempo. Pausado: o botão retoma.
    @ViewBuilder private var pauseControl: some View {
        let until = history.pausedUntil
        if !capture || until != nil {
            chip(until.map { String(localized: "Paused until \($0.formatted(date: .omitted, time: .shortened))") } ?? String(localized: "Paused"),
                 symbol: "play.circle", on: true, help: String(localized: "Resume capture")) { history.unpause() }
        } else {
            Menu {
                Button("For 5 Minutes") { history.pause(for: 300) }
                Button("For 15 Minutes") { history.pause(for: 900) }
                Button("For 1 Hour") { history.pause(for: 3600) }
                Button("Until I Resume") { history.pause(for: nil) }
            } label: {
                Image(systemName: "record.circle").foregroundStyle(.red)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Pause capture").accessibilityLabel("Pause capture")
        }
    }

    private func chip(_ title: String?, symbol: String, on: Bool, help: String? = nil, tint: Color? = nil,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: title != nil && tint != nil ? 7 : 11)).foregroundStyle(tint ?? .white)
                if let title { Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1) }
            }
            .padding(.horizontal, 9).frame(minWidth: 26, minHeight: 26)
            .background(.white.opacity(on ? 0.22 : 0.06), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help ?? title ?? "")
        .accessibilityLabel(help ?? title ?? "")
    }
}

private struct ClipCard: View {
    let item: ClipItem
    let size: CGSize
    let selected: Bool
    /// Posição na ordem de colar, na seleção múltipla.
    let number: Int?
    let state: ClipShelfState
    let pinboards: [ClipPinboard]
    let showIcon: Bool
    @State private var hovering = false

    static func tint(_ board: ClipPinboard) -> Color {
        let c = RGBA(board.hex)
        return Color(.sRGB, red: c?.r ?? 0, green: c?.g ?? 0, blue: c?.b ?? 0, opacity: 1)
    }

    /// Os pinboards do item, na ordem em que foi posto neles.
    private var boards: [ClipPinboard] { item.pinboards.compactMap { id in pinboards.first { $0.id == id } } }

    var body: some View {
        VStack(spacing: 0) {
            header
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
            footer
        }
        .frame(width: size.width, height: size.height)
        .background(Color(white: 0.13))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(selected ? Color.accentColor : .white.opacity(hovering ? 0.35 : 0.08), lineWidth: selected ? 2.5 : 1))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .overlay(alignment: .topTrailing) {
            if let number {
                Text("\(number)").font(.system(size: 11, weight: .bold, design: .rounded))
                    .frame(width: 20, height: 20).background(Color.accentColor, in: Circle()).padding(5)
            }
        }
        .onTapGesture { tapped() }
        .onDrag { dragProvider }
        .overlay {
            // `.onDrag` leva um só: com vários arquivos, o arrasto é do AppKit, um item por arquivo.
            if dragsMany {
                ManyDrag(writers: { ClipShare.objects(dragged) }) { tapped() }
                    // Só o rodapé, com os botões, fica de fora.
                    .padding(.bottom, 24)
            }
        }
        .contextMenu { menu }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { ClipShelfController.shared.choose([item]) }
    }

    private func tapped() {
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        if !state.click(item, command: flags.contains(.command), shift: flags.contains(.shift)) {
            ClipShelfController.shared.choose([item])
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title ?? boards.first?.name ?? item.kind.title).font(.system(size: 12, weight: .bold)).lineLimit(1)
                Text(item.date, format: .relative(presentation: .named)).font(.system(size: 10)).opacity(0.75).lineLimit(1)
            }
            Spacer(minLength: 4)
            // Em mais de um pinboard, um ponto para cada um dos outros.
            ForEach(boards.dropFirst().prefix(4)) { board in
                Circle().fill(Self.tint(board)).frame(width: 7, height: 7)
                    .overlay(Circle().strokeBorder(.white.opacity(0.7), lineWidth: 1)).help(board.name)
            }
            if showIcon, let icon = appIcon {
                Image(nsImage: icon).resizable().frame(width: 26, height: 26).help(item.sourceName ?? "")
            }
        }
        .padding(.horizontal, 10).frame(height: 40)
        .background((boards.first.map(Self.tint) ?? .blue).opacity(0.75))
    }

    @ViewBuilder private var content: some View {
        switch item.kind {
        case .link where item.sensitive == nil && (item.linkTitle != nil || item.linkImage != nil):
            VStack(alignment: .leading, spacing: 4) {
                if let image = ClipboardHistory.shared.linkImage(item) {
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(maxWidth: .infinity, maxHeight: size.height * 0.34).clipped()
                }
                VStack(alignment: .leading, spacing: 3) {
                    if let title = item.linkTitle { Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(2) }
                    Text(item.text).font(.system(size: 10)).foregroundStyle(.cyan).lineLimit(2).truncationMode(.middle)
                }
                .padding(.horizontal, 10).padding(.vertical, 4)
            }
        case .text, .link:
            if let kind = item.sensitiveKind {
                VStack(spacing: 8) {
                    Image(systemName: "eye.slash").font(.system(size: 22)).foregroundStyle(.secondary)
                    Text(item.shownText).font(.system(size: 11, design: .monospaced)).multilineTextAlignment(.center).lineLimit(3)
                    Text(kind.label).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                .padding(8).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text(String(item.text.prefix(600)))
                    .font(.system(size: 11)).foregroundStyle(item.kind == .link ? Color.cyan : .white)
                    .padding(10)
            }
        case .color:
            let c = RGBA(item.text.trimmingCharacters(in: .whitespacesAndNewlines))
            ZStack {
                Color(.sRGB, red: c?.r ?? 0, green: c?.g ?? 0, blue: c?.b ?? 0, opacity: c?.a ?? 1)
                Text(item.text).font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(c?.isDark == false ? .black : .white)
            }
        case .image:
            if let image = ClipboardHistory.shared.thumbnail(item) {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity).padding(6)
            }
        case .file:
            VStack(spacing: 6) {
                if let path = item.paths.first {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 48, height: 48)
                        .opacity(FileManager.default.fileExists(atPath: path) ? 1 : 0.35)
                }
                Text(item.fileNames).font(.system(size: 11)).multilineTextAlignment(.center).lineLimit(3).truncationMode(.middle)
            }
            .padding(8).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var footer: some View {
        HStack(spacing: 5) {
            if let expiresAt = item.expiresAt {
                Label { Text(expiresAt, style: .timer).monospacedDigit() } icon: { Image(systemName: "timer") }
                    .foregroundStyle(.orange).help("Deletes itself")
            } else {
                Text(detail).lineLimit(1)
            }
            Spacer(minLength: 4)
            if item.ocr != nil { Image(systemName: "text.viewfinder").help("There’s text in the image: you can search for it") }
            if item.favorite { Image(systemName: "star.fill").foregroundStyle(.yellow) }
            if item.copies > 1 { Label("\(item.copies)", systemImage: "doc.on.doc").labelStyle(.titleAndIcon).help("Copied \(item.copies) times") }
            if hovering {
                Button { ClipboardHistory.shared.toggleFavorite(item) } label: { Image(systemName: item.favorite ? "star.slash" : "star") }
                    .help(item.favorite ? "Remove from Favorites" : "Add to Favorites")
                Button { ClipboardHistory.shared.remove(item) } label: { Image(systemName: "trash") }.help("Delete")
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 10)).foregroundStyle(.secondary)
        .padding(.horizontal, 10).frame(height: 24)
    }

    private var detail: String {
        if item.sensitive != nil { return String(localized: "hidden.item", defaultValue: "Hidden") }
        return switch item.kind {
        case .text, .link: item.text.count == 1 ? String(localized: "1 character") : String(localized: "\(item.text.count) characters")
        case .color: String(localized: "Color")
        case .image: "\(item.width)×\(item.height)"
        case .file: item.paths.count == 1 ? String(localized: "1 file") : String(localized: "\(item.paths.count) files")
        }
    }

    private var appIcon: NSImage? {
        item.app.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.map { NSWorkspace.shared.icon(forFile: $0.path) }
    }

    @ViewBuilder private var menu: some View {
        // Botão direito num cartão da seleção age sobre ela toda.
        if number != nil {
            let all = state.targets(in: state.items)
            Button("Paste \(all.count) Items") { ClipShelfController.shared.paste(all) }
            Button("Copy \(all.count) Items") { ClipShelfController.shared.copy(all) }
            Button("Add to Stack") { ClipShelfController.shared.addToStack(all) }
            pinboardMenu(all)
            Button("Share…") { ClipShelfController.shared.share(all) }
            Divider()
            Button("Delete \(all.count) Items", role: .destructive) { ClipShelfController.shared.delete(all) }
        } else {
            single
        }
    }

    @ViewBuilder private var single: some View {
        Button("Preview (Space)") { ClipShelfController.shared.togglePreview(item) }
        if let text = item.ocr { Button("Copy Text from Image") { ClipShelfController.shared.copyText(text) } }
        Button("Paste") { ClipShelfController.shared.paste([item]) }
        if item.richFile != nil {
            Button("Paste Without Formatting") { ClipShelfController.shared.paste([item], plain: true) }
        }
        Button("Copy") { ClipShelfController.shared.copy([item]) }
        Button("Add to Stack") { ClipShelfController.shared.addToStack([item]) }
        Button(item.favorite ? "Remove from Favorites" : "Add to Favorites") { ClipboardHistory.shared.toggleFavorite(item) }
        pinboardMenu([item])
        Button("Rename… (⌘R)") { ClipShelfController.shared.rename(item) }
        if item.isEditable { Button("Edit Text… (⌘E)") { ClipShelfController.shared.edit(item) } }
        Button("Share…") { ClipShelfController.shared.share([item]) }
        if item.kind == .link, let url = URL(string: item.text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            Button("Open Link") { ClipShelfController.shared.hide(); NSWorkspace.shared.open(url) }
        }
        if item.kind == .link, LinkCleaner.clean(item.text) != nil {
            Button("Copy Clean Link") { ClipShelfController.shared.copyCleanLink(item) }
            Button("Paste Clean Link") { ClipShelfController.shared.copyCleanLink(item, paste: true) }
        }
        if item.kind == .file {
            Button("Show in Finder") {
                ClipShelfController.shared.hide()
                NSWorkspace.shared.activateFileViewerSelecting(item.paths.map { URL(fileURLWithPath: $0) })
            }
        }
        Divider()
        Button("Delete", role: .destructive) { ClipboardHistory.shared.remove(item) }
    }

    /// Marcado: entra ou sai do pinboard. Em vários, só sai quando todos já estão.
    private func pinboardMenu(_ items: [ClipItem]) -> some View {
        Menu("Pinboards") {
            ForEach(pinboards) { board in
                let on = items.allSatisfy { $0.pinboards.contains(board.id) }
                Button { ClipboardHistory.shared.pin(items, to: board.id, !on) } label: {
                    if on { Label(board.name, systemImage: "checkmark") } else { Text(board.name) }
                }
            }
            if !pinboards.isEmpty { Divider() }
            Button("New Pinboard…") { state.newPinboard(with: items) }
        }
    }

    /// O que sai no arrasto: um cartão da seleção leva todos.
    private var dragged: [ClipItem] { number == nil ? [item] : state.targets(in: state.items) }

    /// Vários arquivos, ou uma seleção com imagem ou arquivo no meio.
    private var dragsMany: Bool {
        if number == nil { return item.kind == .file && item.paths.count > 1 }
        let all = dragged
        return all.count > 1 && all.contains { $0.kind == .image || $0.kind == .file }
    }

    /// Arrastar o cartão para fora leva o conteúdo, do formato mais rico ao mais simples. Um cartão da seleção
    /// leva todos (só textos: um bloco; o resto é do `ManyDrag`).
    private var dragProvider: NSItemProvider {
        let all = dragged
        if all.count > 1, all.allSatisfy({ $0.kind != .image && $0.kind != .file }) {
            return NSItemProvider(object: all.map(\.text).joined(separator: "\n") as NSString)
        }
        switch item.kind {
        case .text, .color:
            let provider = NSItemProvider()
            let plain = UserDefaults.standard.bool(forKey: Pref.clipboardPlainText)
            if !plain, let rich = ClipboardHistory.shared.rich(item) {
                for (type, data) in [(UTType.rtf, rich.rtf), (UTType.html, rich.html)] {
                    guard let data else { continue }
                    provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { done in
                        done(data, nil)
                        return nil
                    }
                }
            }
            provider.registerObject(item.text as NSString, visibility: .all)
            return provider
        case .link:
            if let url = URL(string: item.text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                let provider = NSItemProvider(object: url as NSURL)
                provider.suggestedName = item.title ?? item.linkTitle
                return provider
            }
            return NSItemProvider(object: item.text as NSString)
        case .image:
            return ClipShare.imageProvider(item)
        case .file:
            return item.paths.first.flatMap { NSItemProvider(contentsOf: URL(fileURLWithPath: $0)) } ?? NSItemProvider()
        }
    }
}

/// O editor de texto por cima da prateleira: item novo ou o texto de um que já existe.
private struct ClipEditor: View {
    @ObservedObject var state: ClipShelfState
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).contentShape(Rectangle())
            VStack(alignment: .leading, spacing: 8) {
                Text(state.draft?.id == nil ? "New Text" : "Edit Text").font(.system(size: 13, weight: .semibold))
                TextEditor(text: Binding(get: { state.draft?.text ?? "" }, set: { state.draft?.text = $0 }))
                    .font(.system(size: 12))
                    .focused($focused)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    Text("⌘↩ saves · Esc discards").font(.system(size: 10)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { state.draft = nil }
                    Button("Save") { state.commitDraft() }
                        .buttonStyle(.borderedProminent)
                        .disabled(state.draft?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
                }
                .controlSize(.small)
            }
            .padding(12)
            .frame(width: 560)
            .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.12)))
            .padding(.vertical, 8)
        }
        .onAppear {
            focused = true
            // O cursor começa no fim do texto, não onde o foco o deixar.
            DispatchQueue.main.async {
                DispatchQueue.main.async { (NSApp.keyWindow?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil) }
            }
        }
    }
}
