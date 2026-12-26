import AppKit
import SwiftUI

/// O que entra na janela do histórico: busca por nome, data ou tipo.
enum CaptureHistory {
    enum Filter: String, CaseIterable, Identifiable {
        case all, image, video, gif
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: "Tudo"
            case .image: "Imagens"
            case .video: "Vídeos"
            case .gif: "GIFs"
            }
        }
    }

    struct Entry: Identifiable, Equatable {
        var id: URL { url }
        let url: URL
        let date: Date
        /// Ainda está na pasta temporária: vai ser apagada em alguns dias.
        let temporary: Bool
        var kind: CaptureItem.Kind { CaptureItem.Kind(url) }

        /// O texto em que a busca olha: nome, "hoje"/"ontem" e a data por extenso e em números.
        func haystack(now: Date = Date(), calendar: Calendar = .current) -> String {
            var words = [url.lastPathComponent]
            let pt = Locale(identifier: "pt_BR")
            if calendar.isDate(date, inSameDayAs: now) { words.append("hoje") }
            if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
                words.append("ontem")
            }
            var style = Date.FormatStyle(locale: pt, calendar: calendar, timeZone: calendar.timeZone)
            words.append(date.formatted(style.day(.twoDigits).month(.twoDigits).year()))
            style = Date.FormatStyle(locale: pt, calendar: calendar, timeZone: calendar.timeZone)
            words.append(date.formatted(style.day().month(.wide).weekday(.wide)))
            return words.joined(separator: " ")
        }
    }

    /// Todas as palavras têm de aparecer; maiúsculas e acentos não importam.
    static func filtered(_ entries: [Entry], query: String, filter: Filter, now: Date = Date(),
                         calendar: Calendar = .current) -> [Entry] {
        func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let terms = fold(query).split(separator: " ")
        return entries.filter { entry in
            switch filter {
            case .all: break
            case .image: if entry.kind != .image { return false }
            case .video: if entry.kind != .video { return false }
            case .gif: if entry.kind != .gif { return false }
            }
            guard !terms.isEmpty else { return true }
            let text = fold(entry.haystack(now: now, calendar: calendar))
            return terms.allSatisfy { text.contains($0) }
        }
    }

    static func entries(_ urls: [URL], temporaryFolder: URL = CaptureFolders.temporary) -> [Entry] {
        urls.map { url in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            return Entry(url: url, date: values?.contentModificationDate ?? .distantPast,
                         temporary: CaptureFolders.isTemporary(url, in: temporaryFolder))
        }
    }

    /// Limpar: as temporárias vão para a Lixeira; as salvas ficam onde estão e só saem da lista.
    @MainActor static func clear(_ d: UserDefaults = .standard, temporaryFolder: URL = CaptureFolders.temporary) {
        for url in CaptureRecents.list(d) where CaptureFolders.isTemporary(url, in: temporaryFolder) {
            try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
        d.removeObject(forKey: Pref.captureRecent)
    }
}

/// A janela "Histórico de capturas". Portada do Printou.
struct CaptureHistoryView: View {
    @ObservedObject private var capture = CaptureCoordinator.shared
    @State private var entries: [CaptureHistory.Entry] = []
    @State private var query = ""
    @State private var filter = CaptureHistory.Filter.all
    @State private var confirmingClear = false

    private let columns = [GridItem(.adaptive(minimum: 180, maximum: 240), spacing: 16)]

    var body: some View {
        let shown = CaptureHistory.filtered(entries, query: query, filter: filter)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("Buscar por nome ou data", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                Picker("Tipo", selection: $filter) {
                    ForEach(CaptureHistory.Filter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                Button("Abrir a pasta", systemImage: "folder") { openFolder() }
                Button("Limpar…", systemImage: "trash") { confirmingClear = true }.disabled(entries.isEmpty)
            }
            .padding(12)
            Divider()
            if entries.isEmpty {
                ContentUnavailableView("Nenhuma captura ainda", systemImage: "clock.arrow.circlepath",
                                       description: Text("As capturas e gravações aparecem aqui."))
            } else if shown.isEmpty {
                ContentUnavailableView("Nada encontrado", systemImage: "magnifyingglass")
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(shown) { entry in
                            HistoryCell(entry: entry)
                                .onTapGesture(count: 2) { open(entry) }
                                .contextMenu { menu(entry) }
                                .onDrag { NSItemProvider(contentsOf: entry.url) ?? NSItemProvider() }
                                .accessibilityAction { open(entry) }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear(perform: reload)
        // Entrou captura, o editor salvou, ou você voltou para a janela depois de mexer no Finder.
        .onChange(of: capture.revision) { reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in reload() }
        .confirmationDialog("Limpar o histórico?", isPresented: $confirmingClear) {
            Button("Limpar", role: .destructive) {
                CaptureHistory.clear()
                capture.recentsChanged()
            }
        } message: {
            Text("As capturas não salvas vão para a Lixeira. As salvas continuam na pasta e só saem desta lista.")
        }
    }

    @ViewBuilder private func menu(_ entry: CaptureHistory.Entry) -> some View {
        Button("Abrir no editor") { open(entry) }.disabled(entry.kind == .gif)
        Button("Mostrar a miniatura") { CaptureCoordinator.shared.open(entry.url, external: false) }
        if entry.kind == .image { Button("Fixar na tela") { CaptureCoordinator.shared.pin(entry.url) } }
        Button("Copiar") { copy(entry) }
        if AppModule.tray.isOn() { Button("Adicionar à Bandeja") { TrayStore.shared.add([entry.url]) } }
        Button("Mostrar no Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
        Divider()
        Button("Tirar do histórico") {
            CaptureRecents.remove(entry.url)
            capture.recentsChanged()
        }
        Button("Mover para a Lixeira", role: .destructive) { trash(entry) }
    }

    private func reload() { entries = CaptureHistory.entries(CaptureRecents.list()) }

    private func open(_ entry: CaptureHistory.Entry) { CaptureCoordinator.shared.edit(entry.url, external: false) }

    private func copy(_ entry: CaptureHistory.Entry) {
        let pasteboard = ClipboardHistory.defaultPasteboard
        if entry.kind == .image, let (image, scale) = CaptureOutput.read(CGImageSourceCreateWithURL(entry.url as CFURL, nil)) {
            CaptureOutput.copy(image, scale: scale, fileURL: nil, to: pasteboard)
        } else {
            CaptureOutput.copyFile(entry.url, to: pasteboard)
        }
        CaptureNotice.info("Copiada")
    }

    private func trash(_ entry: CaptureHistory.Entry) {
        do {
            try FileManager.default.trashItem(at: entry.url, resultingItemURL: nil)
            CaptureRecents.remove(entry.url)
            capture.recentsChanged()
        } catch {
            CaptureNotice.error("Não consegui mover para a Lixeira: \(error.localizedDescription)")
        }
    }

    private func openFolder() {
        let folder = CaptureFolders.save()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }
}

private struct HistoryCell: View {
    let entry: CaptureHistory.Entry
    @State private var image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack {
                Rectangle().fill(.quaternary)
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                }
                if entry.kind != .image {
                    Image(systemName: entry.kind == .gif ? "photo.stack.fill" : "play.circle.fill")
                        .font(.system(size: 26)).foregroundStyle(.white).shadow(radius: 4)
                }
            }
            .frame(height: 120)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if entry.temporary {
                    Text("Não salva").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.regularMaterial, in: Capsule()).padding(6)
                }
            }
            Text(entry.url.deletingPathExtension().lastPathComponent).font(.system(size: 12, weight: .medium)).lineLimit(1)
                .truncationMode(.middle)
            Text(entry.date.formatted(.dateTime.day().month().year().hour().minute().locale(Locale(identifier: "pt_BR"))))
                .font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .help(entry.url.lastPathComponent)
        .task(id: "\(entry.url.path) \(entry.date.timeIntervalSince1970)") { image = await Thumbnail.load(at: entry.url, maxPixels: 440) }
    }
}
