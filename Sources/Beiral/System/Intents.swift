import AppIntents
import AppKit
import CoreTransferable
import UniformTypeIdentifiers

// Ações do app Atalhos, Spotlight e Siri: histórico (portadas da Prancheta) e Bandeja (portadas do Ledge).
// Itens sensíveis (senha, chave, cartão, CPF, CNPJ) nunca saem por aqui: qualquer atalho, inclusive um baixado
// da internet, poderia lê-los.

/// O Atalhos pode abrir o app para rodar uma ação: espera ele terminar de ligar.
@MainActor
enum IntentBridge {
    static var isReady = false

    static func ready() async throws {
        for _ in 0..<50 where !isReady { try await Task.sleep(for: .milliseconds(100)) }
        guard isReady else { throw IntentError.notReady }
    }
}

enum IntentError: Error, CustomLocalizedStringResourceConvertible {
    case notReady, historyOff, notFound, emptyText, notAnImage, nothingAdded, unsupportedLink, nothingToRestore, trayOff

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady: "Beiral is still opening. Try again."
        case .historyOff: "The clipboard history is off."
        case .notFound: "That item is no longer in the history."
        case .emptyText: "There’s no text to save."
        case .notAnImage: "That item isn’t an image."
        case .nothingAdded: "There’s nothing to keep in the Shelf."
        case .unsupportedLink: "Only web links (http or https)."
        case .nothingToRestore: "There’s nothing to restore."
        case .trayOff: "The Beiral Shelf is off."
        }
    }
}

// MARK: - Histórico

enum ClipKindOption: String, AppEnum {
    case text, link, color, image, file

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Item Type"
    static let caseDisplayRepresentations: [ClipKindOption: DisplayRepresentation] = [
        .text: "Text", .link: "Link", .color: "Color", .image: "Image", .file: "File",
    ]

    var kind: ClipKind { ClipKind(rawValue: rawValue) ?? .text }
}

/// Um item do histórico como o Atalhos o vê.
struct ClipItemEntity: AppEntity, Transferable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Beiral Item"
    static let defaultQuery = ClipItemQuery()

    let id: String
    var isImage = false

    @Property(title: "Text") var text: String
    @Property(title: "Type") var kind: String
    @Property(title: "Name") var title: String?
    @Property(title: "Source App") var sourceApp: String?
    @Property(title: "Copied On") var createdAt: Date
    @Property(title: "In Favorites") var isFavorite: Bool

    var displayRepresentation: DisplayRepresentation {
        let line = text.split(whereSeparator: \.isNewline).first.map { String($0.prefix(60)) } ?? ""
        let name = title ?? (line.trimmingCharacters(in: .whitespaces).isEmpty ? kind : line)
        return DisplayRepresentation(title: "\(name)", subtitle: "\(kind)")
    }

    @MainActor
    init(_ item: ClipItem) {
        id = item.id.uuidString
        text = item.kind == .file ? item.paths.joined(separator: "\n") : item.text
        kind = item.kind.title
        isImage = item.kind == .image
        title = item.title
        sourceApp = item.sourceName
        createdAt = item.date
        isFavorite = item.favorite
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { entity in
            guard let data = await ClipItemStore.png(entity.id) else { throw IntentError.notAnImage }
            return data
        }
        .exportingCondition { $0.isImage }
        ProxyRepresentation(exporting: \.text)
    }
}

struct ClipItemQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [ClipItemEntity] {
        try await IntentBridge.ready()
        return await identifiers.asyncEntities()
    }

    func suggestedEntities() async throws -> [ClipItemEntity] {
        try await IntentBridge.ready()
        return await ClipItemStore.entities(ClipItemStore.recent(limit: 20))
    }

    func entities(matching string: String) async throws -> [ClipItemEntity] {
        try await IntentBridge.ready()
        return await ClipItemStore.entities(ClipItemStore.search(string, limit: 20))
    }
}

private extension [String] {
    @MainActor
    func asyncEntities() -> [ClipItemEntity] { ClipItemStore.entities(compactMap { ClipItemStore.item($0) }) }
}

/// O que as ações podem ler do histórico.
@MainActor
enum ClipItemStore {
    /// Os testes trocam.
    static var history: () -> ClipboardHistory = { .shared }

    static var visible: [ClipItem] { history().enabled ? history().entries.filter { $0.sensitive == nil } : [] }

    static func recent(limit: Int, kind: ClipKind? = nil) -> [ClipItem] {
        Array(visible.filter { kind == nil || $0.kind == kind }.prefix(limit))
    }

    /// A mesma busca da prateleira (`app:`, `tipo:`, `data:`, `pinboard:` e "frases").
    static func search(_ text: String, limit: Int) -> [ClipItem] {
        Array(ClipFilter(query: text).apply(visible, pinboards: history().library.pinboards).prefix(limit))
    }

    static func item(_ id: String) -> ClipItem? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        return visible.first { $0.id == uuid }
    }

    static func entities(_ items: [ClipItem]) -> [ClipItemEntity] { items.map(ClipItemEntity.init) }

    static func png(_ id: String) -> Data? {
        guard let item = item(id), item.kind == .image else { return nil }
        return history().pngData(item)
    }

    static func ready() async throws {
        try await IntentBridge.ready()
        guard history().enabled else { throw IntentError.historyOff }
    }
}

struct RecentClipsIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Recent Beiral Items"
    static let description = IntentDescription("The last copied items, newest first.")

    @Parameter(title: "Count", default: 5, inclusiveRange: (1, 50)) var count: Int
    @Parameter(title: "Only of type") var kind: ClipKindOption?

    static var parameterSummary: some ParameterSummary {
        Summary("Get \(\.$count) recent Beiral items") { \.$kind }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[ClipItemEntity]> {
        try await ClipItemStore.ready()
        return .result(value: ClipItemStore.entities(ClipItemStore.recent(limit: count, kind: kind?.kind)))
    }
}

struct SearchClipsIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Beiral History"
    static let description = IntentDescription("Accepts the Clipboard panel filters: app:, type:, date:, pinboard: and \"exact phrase\".")

    @Parameter(title: "Query") var query: String
    @Parameter(title: "Limit", default: 10, inclusiveRange: (1, 100)) var limit: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Search Beiral history for \(\.$query)") { \.$limit }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[ClipItemEntity]> {
        try await ClipItemStore.ready()
        return .result(value: ClipItemStore.entities(ClipItemStore.search(query, limit: limit)))
    }
}

struct CopyClipIntent: AppIntent {
    static let title: LocalizedStringResource = "Copy Beiral Item"
    static let description = IntentDescription("Puts an item from the history on the clipboard.")

    @Parameter(title: "Item") var item: ClipItemEntity
    @Parameter(title: "Without formatting", default: false) var plainText: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Copy \(\.$item) from Beiral") { \.$plainText }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await ClipItemStore.ready()
        guard let found = ClipItemStore.item(item.id), ClipItemStore.history().copy(found, plain: plainText) else {
            throw IntentError.notFound
        }
        return .result()
    }
}

struct SaveTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Save Text to Beiral"
    static let description = IntentDescription("Adds a text to the history without touching the clipboard.")

    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true)) var text: String

    static var parameterSummary: some ParameterSummary { Summary("Save \(\.$text) to Beiral") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ClipItemEntity> {
        try await ClipItemStore.ready()
        guard let made = ClipItemStore.history().addText(text) else { throw IntentError.emptyText }
        return .result(value: ClipItemEntity(made))
    }
}

struct OpenClipShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Beiral History"
    static let description = IntentDescription("Opens the Clipboard panel, like the keyboard shortcut.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await ClipItemStore.ready()
        ClipShelfController.shared.show()
        return .result()
    }
}

// MARK: - Bandeja

struct AddFilesToTrayIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Files to Beiral Shelf"
    static let description = IntentDescription("Keeps a copy of the files. Several go in together, as a stack.")

    @Parameter(title: "Files", supportedContentTypes: [.item]) var files: [IntentFile]

    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$files) to the Shelf") }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentBridge.ready()
        guard AppModule.tray.isOn() else { throw IntentError.trayOff }
        // Só o conteúdo (saída de outra ação) vira arquivo numa pasta temporária, para entrar junto com os outros.
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("Beiral-atalhos-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        var urls: [URL] = []
        for file in files {
            if let url = file.fileURL, FileManager.default.fileExists(atPath: url.path) {
                urls.append(url)
            } else {
                let data = file.data, name = TrayDrop.fileName(file.filename, fallback: String(localized: "File"))
                try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
                let saved = TrayStore.freeURL(for: name, in: temp)
                try await Task.detached { try data.write(to: saved) }.value
                urls.append(saved)
            }
        }
        // Os temporários do Atalhos somem no fim da ação: a cópia termina antes.
        let copied = await withCheckedContinuation { done in
            TrayStore.shared.add(urls, stack: urls.count > 1) { done.resume(returning: $0) }
        }
        guard copied > 0 else { throw IntentError.nothingAdded }
        NotificationCenter.default.post(name: .beiralShowTray, object: nil)
        return .result()
    }
}

struct AddTextToTrayIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Text to Beiral Shelf"
    static let description = IntentDescription("Keeps a text. A web address becomes a link.")

    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true)) var text: String

    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$text) to the Shelf") }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentBridge.ready()
        guard AppModule.tray.isOn() else { throw IntentError.trayOff }
        guard await TrayIntake.add(text: text) else { throw IntentError.nothingAdded }
        NotificationCenter.default.post(name: .beiralShowTray, object: nil)
        return .result()
    }
}

struct AddLinkToTrayIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Link to Beiral Shelf"
    static let description = IntentDescription("Keeps a web link.")

    @Parameter(title: "Link") var link: URL

    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$link) to the Shelf") }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentBridge.ready()
        guard AppModule.tray.isOn() else { throw IntentError.trayOff }
        let directory = TrayStore.shared.directory, link = link
        guard ["http", "https"].contains(link.scheme?.lowercased() ?? ""),
              await Task.detached(operation: { TrayDrop.writeLink(link, title: nil, into: directory) }).value != nil
        else { throw IntentError.unsupportedLink }
        TrayStore.shared.reload()
        NotificationCenter.default.post(name: .beiralShowTray, object: nil)
        return .result()
    }
}

struct AddClipboardToTrayIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Clipboard to the Shelf"
    static let description = IntentDescription("Keeps in the Shelf what is on the clipboard now.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentBridge.ready()
        guard AppModule.tray.isOn() else { throw IntentError.trayOff }
        let shown: (Bool) -> Void = { if $0 { NotificationCenter.default.post(name: .beiralShowTray, object: nil) } }
        guard TrayIntake.add(from: .general, completion: shown) else { throw IntentError.nothingAdded }
        return .result()
    }
}

struct RestoreTrayIntent: AppIntent {
    static let title: LocalizedStringResource = "Restore What Left the Shelf"
    static let description = IntentDescription("Brings back what was removed last.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentBridge.ready()
        guard AppModule.tray.isOn() else { throw IntentError.trayOff }
        guard TrayStore.shared.canRestore else { throw IntentError.nothingToRestore }
        TrayStore.shared.restoreLastRemoved()
        NotificationCenter.default.post(name: .beiralShowTray, object: nil)
        return .result()
    }
}

struct ShowTrayIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Beiral Shelf"
    static let description = IntentDescription("Opens the notch on the Shelf.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentBridge.ready()
        guard AppModule.tray.isOn() else { throw IntentError.trayOff }
        NotificationCenter.default.post(name: .beiralShowTray, object: nil, userInfo: ["held": true])
        return .result()
    }
}

/// Atalhos prontos, que aparecem no Spotlight e na Siri sem configurar nada.
struct BeiralShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenClipShelfIntent(),
                    phrases: ["Open the \(.applicationName) history"],
                    shortTitle: "Open History", systemImageName: "clipboard")
        AppShortcut(intent: RecentClipsIntent(),
                    phrases: ["Recent \(.applicationName) items"],
                    shortTitle: "Recent Items", systemImageName: "clock")
        AppShortcut(intent: SaveTextIntent(),
                    phrases: ["Save text to \(.applicationName)"],
                    shortTitle: "Save Text", systemImageName: "square.and.arrow.down")
        AppShortcut(intent: ShowTrayIntent(),
                    phrases: ["Show the \(.applicationName) Shelf"],
                    shortTitle: "Show Shelf", systemImageName: "tray")
        AppShortcut(intent: AddClipboardToTrayIntent(),
                    phrases: ["Add the clipboard to \(.applicationName)"],
                    shortTitle: "Keep in Shelf", systemImageName: "tray.and.arrow.down")
        AppShortcut(intent: RestoreTrayIntent(),
                    phrases: ["Restore \(.applicationName) Shelf items"],
                    shortTitle: "Restore", systemImageName: "arrow.uturn.backward")
    }
}
