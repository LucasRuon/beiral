import AppKit
import SwiftUI

/// O que entra na janela do histórico: busca por nome, data ou tipo.
enum CaptureHistory {
    enum Filter: String, CaseIterable, Identifiable {
        case all, image, video, gif
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: String(localized: "all.everything", defaultValue: "All")
            case .image: String(localized: "Images")
            case .video: String(localized: "Videos")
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

        /// What the search looks at: name, "today"/"yesterday" in both languages, the date in words in the
        /// interface language and in numbers in the Mac region's day/month order.
        func haystack(now: Date = Date(), calendar: Calendar = .current, language: AppLanguage = .current,
                      region: Locale = .current) -> String {
            var words = [url.lastPathComponent]
            let locale = language.locale
            if calendar.isDate(date, inSameDayAs: now) { words += ["today", "hoje"] }
            if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
                words += ["yesterday", "ontem"]
            }
            let parts = calendar.dateComponents([.day, .month, .year], from: date)
            let day = String(format: "%02d", parts.day ?? 0), month = String(format: "%02d", parts.month ?? 0)
            let order = ClipSearch.monthComesFirst(region) ? [month, day] : [day, month]
            words.append("\(order[0])/\(order[1])/\(parts.year ?? 0)")
            let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            words.append(date.formatted(style.day().month(.wide).weekday(.wide)))
            return words.joined(separator: " ")
        }
    }

    /// Todas as palavras têm de aparecer; maiúsculas e acentos não importam.
    static func filtered(_ entries: [Entry], query: String, filter: Filter, now: Date = Date(),
                         calendar: Calendar = .current, region: Locale = .current) -> [Entry] {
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
            let text = fold(entry.haystack(now: now, calendar: calendar, region: region))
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
                TextField("Search by name or date", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                Picker("Type", selection: $filter) {
                    ForEach(CaptureHistory.Filter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                Button("Open Folder", systemImage: "folder") { openFolder() }
                Button("Clear…", systemImage: "trash") { confirmingClear = true }.disabled(entries.isEmpty)
            }
            .padding(12)
            Divider()
            if entries.isEmpty {
                ContentUnavailableView("No captures yet", systemImage: "clock.arrow.circlepath",
                                       description: Text("Captures and recordings show up here."))
            } else if shown.isEmpty {
                ContentUnavailableView("Nothing found", systemImage: "magnifyingglass")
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
        .confirmationDialog("Clear the history?", isPresented: $confirmingClear) {
            Button("Clear", role: .destructive) {
                CaptureHistory.clear()
                capture.recentsChanged()
            }
        } message: {
            Text("Unsaved captures go to the Trash. Saved ones stay in the folder and only leave this list.")
        }
    }

    @ViewBuilder private func menu(_ entry: CaptureHistory.Entry) -> some View {
        Button("Open in Editor") { open(entry) }.disabled(entry.kind == .gif)
        Button("Show Thumbnail") { CaptureCoordinator.shared.open(entry.url, external: false) }
        if entry.kind == .image { Button("Pin to Screen") { CaptureCoordinator.shared.pin(entry.url) } }
        Button("Copy") { copy(entry) }
        if AppModule.tray.isOn() { Button("Add to Shelf") { TrayStore.shared.add([entry.url]) } }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
        Divider()
        Button("Remove from History") {
            CaptureRecents.remove(entry.url)
            capture.recentsChanged()
        }
        Button("Move to Trash", role: .destructive) { trash(entry) }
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
        CaptureNotice.info(String(localized: "copied.feminine", defaultValue: "Copied"))
    }

    private func trash(_ entry: CaptureHistory.Entry) {
        do {
            try FileManager.default.trashItem(at: entry.url, resultingItemURL: nil)
            CaptureRecents.remove(entry.url)
            capture.recentsChanged()
        } catch {
            CaptureNotice.error(String(localized: "Couldn’t move to the Trash: \(error.localizedDescription)"))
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
                    Text("Not saved").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.regularMaterial, in: Capsule()).padding(6)
                }
            }
            Text(entry.url.deletingPathExtension().lastPathComponent).font(.system(size: 12, weight: .medium)).lineLimit(1)
                .truncationMode(.middle)
            Text(entry.date.formatted(.dateTime.day().month().year().hour().minute().locale(AppLanguage.current.locale)))
                .font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .help(entry.url.lastPathComponent)
        .task(id: "\(entry.url.path) \(entry.date.timeIntervalSince1970)") { image = await Thumbnail.load(at: entry.url, maxPixels: 440) }
    }
}
