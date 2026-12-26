import SwiftUI
import UniformTypeIdentifiers

/// Área Tray do notch aberto: arquivos guardados, soltar, AirDrop, Converter e baixar vídeo.
struct TrayView: View {
    @ObservedObject private var store = TrayStore.shared
    @ObservedObject private var video = VideoDownloader.shared
    @ObservedObject private var conversion = ConversionCenter.shared
    @AppStorage(Pref.convertQuality) private var quality = FileConverter.Quality.high
    @AppStorage(Pref.trayList) private var asList = false
    @State private var targeted = false

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.white.opacity(targeted ? 0.16 : 0.07))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(.white.opacity(targeted ? 0.6 : 0.18), style: StrokeStyle(lineWidth: 1.5, dash: targeted ? [] : [5, 4]))
                    )
                if store.items.isEmpty { emptyState }
                else if asList { list }
                else { grid }
            }
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 0) {
                    addButton
                    if store.canRestore { restoreButton }
                    if !store.items.isEmpty { layoutButton }
                }
            }
            .overlay(alignment: .bottom) { renameError }
            .animation(.easeOut(duration: 0.15), value: targeted)
            .onDrop(of: TrayDrop.shelfTypes, isTargeted: $targeted) { providers in
                store.add(providers: providers)
                return true
            }
            VStack(spacing: 8) {
                if let job = video.job { VideoCard(job: job) } else { actions }
            }
            .frame(width: 168)
        }
        // Arquivos mexidos por fora (Finder) aparecem na próxima abertura.
        .onAppear { store.reload() }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 26))
            Text("Drop files here").font(.system(size: 13, weight: .semibold))
            Text("Files, links and text stay in the Shelf until you remove them. Copy a video link to download it.")
                .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .foregroundStyle(.white.opacity(0.85))
    }

    private var grid: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(store.entries) { entry in
                    TrayTile(entry: entry)
                }
            }
            .padding(12)
        }
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(store.entries) { TrayRow(entry: $0) }
            }
            .padding(8)
        }
    }

    private var layoutButton: some View {
        cornerButton(asList ? "square.grid.2x2" : "list.bullet", asList ? String(localized: "View as Grid") : String(localized: "View as List")) { asList.toggle() }
    }

    private var addButton: some View {
        cornerButton("plus", String(localized: "Add to Shelf")) { TrayActions.showAddMenu() }
    }

    private var restoreButton: some View {
        cornerButton("arrow.uturn.backward", String(localized: "Restore the last removed")) { store.restoreLastRemoved() }
    }

    private func cornerButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 22, height: 18).background(.black.opacity(0.5), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(5)
        .help(help)
        .accessibilityLabel(help)
    }

    @ViewBuilder private var renameError: some View {
        if let message = store.renameError {
            Text(message).font(.system(size: 10, weight: .medium)).padding(.horizontal, 8).padding(.vertical, 3)
                .background(Color.orange.opacity(0.9), in: Capsule()).padding(5)
        }
    }

    private var actions: some View {
        let targets = store.targets
        let urls = targets.map(\.url)
        let formats = FileConverter.commonTargets(for: urls, quality: quality)
        let merge = FileConverter.canMerge(urls)
        return VStack(spacing: 8) {
            ActionButton(symbol: "airplayaudio", title: "AirDrop") { store.airDrop(urls) }
                .disabled(targets.isEmpty)
            Menu {
                ForEach(formats) { f in
                    Button("To \(f.title)") { conversion.convert(urls, to: f) }
                }
                ForEach(FileConverter.external(for: urls)) { e in
                    if let missing = e.missing {
                        Button("\(e.target.title): \(missing)") {}.disabled(true)
                    } else {
                        Button("To \(e.target.title)") { conversion.convert(urls, to: e.target) }
                    }
                }
                if merge { Button("Merge into one PDF") { conversion.merge(urls) } }
                Button("Compress to ZIP") { conversion.compress(urls) }
                Divider()
                Picker("Quality", selection: $quality) {
                    ForEach(FileConverter.Quality.allCases) { Text($0.title).tag($0) }
                }
            } label: {
                ActionLabel(symbol: "arrow.triangle.2.circlepath", title: String(localized: "Convert"))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .disabled(targets.isEmpty)
            ActionButton(symbol: "trash", title: String(localized: "Empty")) { store.clear() }
                .disabled(store.entries.allSatisfy(\.pinned))
                .help("Pinned ones stay")
            ActionButton(symbol: "film.stack", title: String(localized: "Videos")) { AppWindowController.showVideos() }
            if let status = conversion.status {
                Text(status).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(3).help(status)
            } else if !store.selection.isEmpty {
                Text(String(localized: "selected.count", defaultValue: "\(store.selection.count) selected")).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ActionLabel: View {
    let symbol: String, title: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).frame(width: 18)
            Text(title).font(.system(size: 12, weight: .medium))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).frame(height: 30).frame(maxWidth: .infinity)
        .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
    }
}

private struct ActionButton: View {
    let symbol: String, title: String, action: () -> Void
    var body: some View {
        Button(action: action) { ActionLabel(symbol: symbol, title: title) }.buttonStyle(.plain)
    }
}

/// A bandeja na fileira do Nook: os arquivos guardados, AirDrop e o atalho para a área Tray.
struct NookTrayWidget: View {
    @EnvironmentObject var model: NotchModel
    @ObservedObject private var store = TrayStore.shared
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 4) {
            if store.items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 22))
                    Text("Drop files here").font(.system(size: 11, weight: .semibold))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) { ForEach(store.entries) { TrayTile(entry: $0) } }
                        .padding(.horizontal, 8).padding(.top, 8)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            HStack(spacing: 6) {
                button("airplayaudio", "AirDrop") { store.airDrop(store.targets.map(\.url)) }
                    .disabled(store.items.isEmpty)
                button("arrow.up.left.and.arrow.down.right", String(localized: "Open")) {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.workspace = .tray }
                }
            }
            .padding([.horizontal, .bottom], 6)
        }
        .background(.white.opacity(targeted ? 0.16 : 0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        // Soltar aqui guarda sem sair do Nook.
        .onDrop(of: TrayDrop.shelfTypes, isTargeted: $targeted) { providers in
            store.add(providers: providers)
            return true
        }
        .overlay(alignment: .topTrailing) {
            if store.canRestore && store.items.isEmpty {
                Button { store.restoreLastRemoved() } label: {
                    Image(systemName: "arrow.uturn.backward").font(.system(size: 10, weight: .semibold)).padding(8).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Restore the last removed")
            }
        }
        .onAppear { store.reload() }
    }

    private func button(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 11, weight: .medium)).lineLimit(1)
                .frame(maxWidth: .infinity).frame(height: 24)
                .background(.white.opacity(0.1), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// O nome mostrado: a primeira linha do texto, o endereço do link ou o nome do arquivo.
@MainActor private func title(_ entry: TrayStore.Entry, _ face: TrayFace) -> String {
    if entry.isStack { return String(localized: "\(entry.items.count) items") }
    switch face {
    case .text(let s):
        return s.split(whereSeparator: \.isNewline).first.map { String($0.prefix(80)) } ?? entry.items[0].name
    case .link(let u): return u.host() ?? u.absoluteString
    case .file: return entry.items[0].name
    }
}

/// Um arquivo ou pilha do Tray: miniatura, nome, seleção por clique, arrastar para fora, remover.
private struct TrayTile: View {
    let entry: TrayStore.Entry
    @ObservedObject private var store = TrayStore.shared
    @State private var hovering = false

    private var item: TrayStore.Item { entry.items[0] }
    private var selected: Bool { entry.items.allSatisfy { store.selection.contains($0.id) } }

    var body: some View {
        let face = TrayFace(item.url)
        VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                preview(face)
                    .frame(width: 64, height: 64)
                    .padding(6)
                    .background(selected ? Color.accentColor.opacity(0.45) : .white.opacity(hovering ? 0.12 : 0.06),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(alignment: .bottomLeading) {
                        if entry.isStack {
                            Text("\(entry.items.count)").font(.system(size: 10, weight: .bold)).padding(.horizontal, 5)
                                .background(Color.accentColor, in: Capsule()).padding(3)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if entry.pinned {
                            Image(systemName: "pin.fill").font(.system(size: 9))
                                .padding(4).background(.black.opacity(0.7), in: Circle()).padding(3)
                        }
                    }
                    .overlay { TrayDragHandle(entry: entry) }
                if hovering {
                    RemoveButton(entry: entry).offset(x: 5, y: -5)
                }
            }
            if store.renaming == item.id {
                RenameField(item: item).frame(width: 110)
            } else {
                Text(title(entry, face)).font(.system(size: 10)).lineLimit(2).multilineTextAlignment(.center)
                    .frame(width: 76)
                    .overlay { TrayDragHandle(entry: entry) }
            }
        }
        .onHover { hovering = $0 }
        .help(title(entry, face))
        .trayAccessibility(entry, title(entry, face))
    }

    @ViewBuilder private func preview(_ face: TrayFace) -> some View {
        switch face {
        case .text(let s):
            Text(s.prefix(200)).font(.system(size: 9, design: .monospaced)).lineLimit(5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .link: Image(systemName: "link").font(.system(size: 28, weight: .semibold))
        case .file: TrayIcon(item: item, side: 64)
        }
    }
}

/// O mesmo arquivo na visão em lista.
private struct TrayRow: View {
    let entry: TrayStore.Entry
    @ObservedObject private var store = TrayStore.shared
    @State private var hovering = false

    private var item: TrayStore.Item { entry.items[0] }
    private var selected: Bool { entry.items.allSatisfy { store.selection.contains($0.id) } }

    var body: some View {
        let face = TrayFace(item.url)
        HStack(spacing: 8) {
            if store.renaming == item.id {
                TrayIcon(item: item, side: 22)
                RenameField(item: item)
            } else {
                HStack(spacing: 8) {
                    icon(face)
                    Text(title(entry, face)).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                    if entry.pinned { Image(systemName: "pin.fill").font(.system(size: 8)) }
                    Spacer(minLength: 0)
                    Text(size).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                }
                .overlay { TrayDragHandle(entry: entry) }
            }
            RemoveButton(entry: entry).opacity(hovering ? 1 : 0)
        }
        .padding(.horizontal, 8).frame(height: 26)
        .background(selected ? Color.accentColor.opacity(0.45) : .white.opacity(hovering ? 0.12 : 0),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .trayAccessibility(entry, title(entry, face))
    }

    @ViewBuilder private func icon(_ face: TrayFace) -> some View {
        switch face {
        case .text: Image(systemName: "text.alignleft").frame(width: 22, height: 22)
        case .link: Image(systemName: "link").frame(width: 22, height: 22)
        case .file: TrayIcon(item: item, side: 22)
        }
    }

    /// Pasta não tem tamanho pronto: fica sem.
    private var size: String {
        let sizes = entry.items.compactMap { (try? $0.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize }
        return sizes.isEmpty ? "" : Int64(sizes.reduce(0, +)).formatted(.byteCount(style: .file))
    }
}

private struct TrayIcon: View {
    let item: TrayStore.Item
    let side: CGFloat
    @State private var icon: NSImage?

    var body: some View {
        Image(nsImage: icon ?? NSWorkspace.shared.icon(forFile: item.url.path))
            .resizable().scaledToFit()
            .frame(width: side, height: side)
            .task(id: item.url) {
                if let img = await Thumbnail.load(at: item.url) { icon = img }
            }
    }
}

private struct RemoveButton: View {
    let entry: TrayStore.Entry
    var body: some View {
        Button { TrayStore.shared.remove(entry.items) } label: {
            Image(systemName: "xmark.circle.fill").font(.system(size: 15))
                .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.7))
        }
        .buttonStyle(.plain)
        .help("Move to Trash")
    }
}

private struct RenameField: View {
    let item: TrayStore.Item
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $name)
            .textFieldStyle(.roundedBorder).font(.system(size: 11))
            .focused($focused)
            .onSubmit { TrayStore.shared.rename(item, to: name) }
            .onExitCommand { TrayStore.shared.cancelRenaming() }
            .onAppear {
                name = item.name
                NotchManager.current?.beginTyping()
                focused = true
            }
    }
}

private extension View {
    /// Para o VoiceOver o quadro é um botão com as ações do menu.
    @MainActor func trayAccessibility(_ entry: TrayStore.Entry, _ title: String) -> some View {
        accessibilityElement(children: .contain)
            .accessibilityLabel([title, entry.isStack ? String(localized: "stack") : nil, entry.pinned ? String(localized: "pinned") : nil]
                .compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(entry.items.allSatisfy { TrayStore.shared.selection.contains($0.id) } ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { TrayActions.open(entry) }
            .accessibilityAction(named: "Select or Deselect") { TrayActions.toggle(entry) }
            .accessibilityAction(named: "Quick Look") { TrayQuickLook.shared.show(entry.items.map(\.url)) }
            .accessibilityAction(named: "Copy") { TrayFiles.copy(entry.items.map(\.url)) }
            .accessibilityAction(named: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(entry.items.map(\.url)) }
            .accessibilityAction(named: entry.pinned ? "Unpin" : "Pin") { TrayStore.shared.togglePin(entry) }
            .accessibilityAction(named: "Move to Trash") { TrayStore.shared.remove(entry.items) }
    }
}

/// O que se faz com um quadro do Tray: clique, duplo clique e botão direito.
@MainActor private enum TrayActions {
    static func toggle(_ entry: TrayStore.Entry) {
        let store = TrayStore.shared
        let ids = entry.items.map(\.id)
        if ids.allSatisfy(store.selection.contains) { store.selection.subtract(ids) } else { store.selection.formUnion(ids) }
    }

    static func forceClick(_ entry: TrayStore.Entry) {
        if Preferences.hapticOnOpen { NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now) }
        if entry.isStack { TrayStore.shared.split(entry) } else { TrayQuickLook.shared.show(entry.items.map(\.url)) }
    }

    /// O que entra na Bandeja sem arrastar: a área de transferência e a câmera do iPhone ou iPad.
    static func showAddMenu() {
        // "Importar do iPhone" entrega à janela com o teclado; o notch fica aberto enquanto se fotografa.
        NotchManager.current?.beginTyping()
        let menu = NSMenu()
        var pasted = false
        menu.addItem(MenuAction(String(localized: "Paste from Clipboard")) {
            pasted = true
            if !TrayIntake.add(from: ClipboardHistory.defaultPasteboard) { NSSound.beep() }
        })
        // O macOS preenche este com os aparelhos por perto.
        let device = NSMenuItem(title: String(localized: "Import from iPhone or iPad"), action: nil, keyEquivalent: "")
        device.identifier = NSMenuItem.importFromDeviceIdentifier
        menu.addItem(device)
        // Preso a uma vista da janela, o AppKit sobe por ela até achar quem receba a foto do iPhone.
        let view = NSApp.keyWindow?.contentView
        let point = view.flatMap { v in v.window.map { v.convert($0.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil) } }
        let chose = menu.popUp(positioning: nil, at: point ?? NSEvent.mouseLocation, in: view)
        // Só a importação do iPhone continua segurando o notch aberto.
        if !chose || pasted { NotchManager.current?.endTyping() }
    }

    static func open(_ entry: TrayStore.Entry) {
        for item in entry.items {
            if case .link(let url) = TrayContent(item.url) { NSWorkspace.shared.open(url) }
            else { NSWorkspace.shared.open(item.url) }
        }
    }

    static func menu(_ entry: TrayStore.Entry) -> NSMenu {
        let store = TrayStore.shared
        let urls = entry.items.map(\.url)
        let menu = NSMenu()
        menu.addItem(MenuAction(String(localized: "Open")) { open(entry) })
        let openers = TrayFiles.openers(for: urls)
        if !openers.isEmpty {
            let with = NSMenuItem(title: String(localized: "Open With"), action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for app in openers {
                let entry = MenuAction(FileManager.default.displayName(atPath: app.path)) {
                    NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                }
                let icon = NSWorkspace.shared.icon(forFile: app.path)
                icon.size = NSSize(width: 16, height: 16)
                entry.image = icon
                sub.addItem(entry)
            }
            with.submenu = sub
            menu.addItem(with)
        }
        menu.addItem(MenuAction(String(localized: "Quick Look")) { TrayQuickLook.shared.show(urls) })
        menu.addItem(MenuAction(String(localized: "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting(urls) })
        menu.addItem(.separator())
        menu.addItem(MenuAction(String(localized: "Copy")) { TrayFiles.copy(urls) })
        let share = NSSharingServicePicker(items: urls).standardShareMenuItem
        share.title = String(localized: "Share…")
        menu.addItem(share)
        menu.addItem(MenuAction(String(localized: "Move To…")) { TrayFiles.choose(urls, move: true) })
        menu.addItem(MenuAction(String(localized: "Copy To…")) { TrayFiles.choose(urls, move: false) })
        menu.addItem(.separator())
        menu.addItem(MenuAction(entry.pinned ? String(localized: "Unpin") : String(localized: "Pin")) { store.togglePin(entry) })
        if entry.isStack { menu.addItem(MenuAction(String(localized: "Split Stack")) { store.split(entry) }) }
        if store.selection.count > 1, entry.items.allSatisfy({ store.selection.contains($0.id) }) {
            menu.addItem(MenuAction(String(localized: "Combine into a Stack")) { store.stackSelection() })
        }
        menu.addItem(.separator())
        if !entry.isStack { menu.addItem(MenuAction(String(localized: "Rename…")) { store.startRenaming(entry.items[0]) }) }
        menu.addItem(MenuAction(String(localized: "Compress to ZIP")) { ConversionCenter.shared.compress(urls) })
        menu.addItem(.separator())
        menu.addItem(MenuAction(String(localized: "Move to Trash")) { store.remove(entry.items) })
        return menu
    }
}

/// Camada AppKit sobre o quadro: o `onDrag` do SwiftUI leva um item só, e uma pilha sai inteira.
private struct TrayDragHandle: NSViewRepresentable {
    let entry: TrayStore.Entry

    final class Handle: NSView, NSDraggingSource {
        var entry: TrayStore.Entry?
        private var down: NSPoint?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        private var forced = false

        /// Pressionar com força (Force Touch) mostra o item, como no Finder; numa pilha, separa.
        override func pressureChange(with event: NSEvent) {
            guard event.stage == 2, !forced, down != nil, let entry else { return }
            forced = true
            down = nil
            TrayActions.forceClick(entry)
        }

        override func mouseDown(with event: NSEvent) {
            forced = false
            down = event.locationInWindow
            // Depois de um clique, Espaço, setas, ⌘C e companhia valem na Bandeja.
            NotchManager.current?.takeKeyboard()
        }

        override func mouseUp(with event: NSEvent) {
            guard down != nil, let entry else { return }
            down = nil
            // No duplo clique o primeiro já selecionou: o segundo desfaz e abre.
            TrayActions.toggle(entry)
            if event.clickCount == 2 { TrayActions.open(entry) }
        }

        override func menu(for event: NSEvent) -> NSMenu? { entry.map(TrayActions.menu) }

        override func mouseDragged(with event: NSEvent) {
            guard let from = down, let entry,
                  hypot(from.x - event.locationInWindow.x, from.y - event.locationInWindow.y) > 3 else { return }
            down = nil
            let at = convert(event.locationInWindow, from: nil)
            let drags = TrayStore.shared.dragItems(for: entry).enumerated().map { i, item in
                let drag = NSDraggingItem(pasteboardWriter: DragFormat.saved.writer(for: TrayContent(item.url)))
                let offset = CGFloat(min(i, 4)) * 4
                drag.setDraggingFrame(NSRect(x: at.x - 16 + offset, y: at.y - 16 - offset, width: 32, height: 32),
                                      contents: NSWorkspace.shared.icon(forFile: item.url.path))
                return drag
            }
            TrayStore.isDraggingOut = true
            beginDraggingSession(with: drags, event: event, source: self)
        }

        /// Sem `.move`: o Finder levaria embora a cópia do Tray, com o fixado e a pilha.
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            [.copy, .link]
        }

        func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
            TrayStore.isDraggingOut = false
            TrayStore.shared.reload()
        }
    }

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) { view.entry = entry }
}

/// Cartão do download de vídeo (substitui as ações enquanto houver oferta ou download).
private struct VideoCard: View {
    let job: VideoDownloader.Job
    @ObservedObject private var video = VideoDownloader.shared
    @State private var copied: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "play.rectangle.fill").foregroundStyle(.red)
                Text(heading).font(.system(size: 12, weight: .semibold))
                if case .done = job.phase {
                    Spacer(minLength: 0)
                    Button { video.dismissDone() } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).contentShape(Rectangle()) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Close")
                }
            }
            Text(job.title ?? job.url.host ?? job.url.absoluteString).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            switch job.phase {
            case .offer:
                HStack {
                    pill(String(localized: "Download"), prominent: true) { video.download() }
                    pill(String(localized: "Dismiss")) { video.dismiss() }
                }
            case .downloading(let f):
                if let f { ProgressView(value: min(max(f, 0), 1)) } else { ProgressView().controlSize(.small) }
                pill(String(localized: "Cancel")) { video.cancel() }
            case .done(let file):
                Label("Saved to \(VideoFolder.name(of: file.deletingLastPathComponent()))", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11)).foregroundStyle(.green).lineLimit(1)
                HStack {
                    pill(copied == file ? String(localized: "Copied") : String(localized: "Copy")) { if VideoClipboard.copy(file) { copied = file } }
                    pill(String(localized: "Trim")) { AppWindowController.showVideos(trimming: file); video.dismissDone() }
                }
                HStack {
                    pill(String(localized: "Show")) { NSWorkspace.shared.activateFileViewerSelecting([file]); video.dismissDone() }
                    pill(String(localized: "In Shelf")) { video.keepInTray() }
                }
            case .failed(let m):
                Text(m).font(.system(size: 10)).foregroundStyle(.orange).lineLimit(3).help(m)
                pill(String(localized: "Close")) { video.dismissDone() }
            }
        }
        .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var heading: String {
        switch job.phase {
        case .offer: String(localized: "Video link")
        case .downloading: job.converting ? String(localized: "Converting for the Mac") : String(localized: "Downloading")
        case .done: String(localized: "Video saved")
        case .failed: String(localized: "Download failed")
        }
    }

    private func pill(_ t: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t).font(.system(size: 11, weight: .semibold)).lineLimit(1).fixedSize().padding(.horizontal, 10).frame(height: 24)
                .background(prominent ? Color.accentColor : .white.opacity(0.14), in: Capsule())
        }.buttonStyle(.plain)
    }
}
