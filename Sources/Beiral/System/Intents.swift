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
        case .notReady: "O Beiral ainda está abrindo. Tente de novo."
        case .historyOff: "O histórico da área de transferência está desligado."
        case .notFound: "Esse item não está mais no histórico."
        case .emptyText: "Não há texto para salvar."
        case .notAnImage: "Esse item não é uma imagem."
        case .nothingAdded: "Não há o que guardar na Bandeja."
        case .unsupportedLink: "Só links da web (http ou https)."
        case .nothingToRestore: "Não há nada para restaurar."
        case .trayOff: "A Bandeja do Beiral está desligada."
        }
    }
}

// MARK: - Histórico

enum ClipKindOption: String, AppEnum {
    case text, link, color, image, file

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Tipo de item"
    static let caseDisplayRepresentations: [ClipKindOption: DisplayRepresentation] = [
        .text: "Texto", .link: "Link", .color: "Cor", .image: "Imagem", .file: "Arquivo",
    ]

    var kind: ClipKind { ClipKind(rawValue: rawValue) ?? .text }
}

/// Um item do histórico como o Atalhos o vê.
struct ClipItemEntity: AppEntity, Transferable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Item do Beiral"
    static let defaultQuery = ClipItemQuery()

    let id: String
    var isImage = false

    @Property(title: "Texto") var text: String
    @Property(title: "Tipo") var kind: String
    @Property(title: "Nome") var title: String?
    @Property(title: "App de origem") var sourceApp: String?
    @Property(title: "Copiado em") var createdAt: Date
    @Property(title: "Nos favoritos") var isFavorite: Bool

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
        sourceApp = item.appName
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
    static let title: LocalizedStringResource = "Obter itens recentes do Beiral"
    static let description = IntentDescription("Os últimos itens copiados, do mais novo para o mais antigo.")

    @Parameter(title: "Quantidade", default: 5, inclusiveRange: (1, 50)) var count: Int
    @Parameter(title: "Só do tipo") var kind: ClipKindOption?

    static var parameterSummary: some ParameterSummary {
        Summary("Obter \(\.$count) itens recentes do Beiral") { \.$kind }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[ClipItemEntity]> {
        try await ClipItemStore.ready()
        return .result(value: ClipItemStore.entities(ClipItemStore.recent(limit: count, kind: kind?.kind)))
    }
}

struct SearchClipsIntent: AppIntent {
    static let title: LocalizedStringResource = "Buscar no histórico do Beiral"
    static let description = IntentDescription("Aceita os filtros da prateleira: app:, tipo:, data:, pinboard: e \"frase exata\".")

    @Parameter(title: "Busca") var query: String
    @Parameter(title: "Limite", default: 10, inclusiveRange: (1, 100)) var limit: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Buscar \(\.$query) no histórico do Beiral") { \.$limit }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[ClipItemEntity]> {
        try await ClipItemStore.ready()
        return .result(value: ClipItemStore.entities(ClipItemStore.search(query, limit: limit)))
    }
}

struct CopyClipIntent: AppIntent {
    static let title: LocalizedStringResource = "Copiar item do Beiral"
    static let description = IntentDescription("Põe um item do histórico na área de transferência.")

    @Parameter(title: "Item") var item: ClipItemEntity
    @Parameter(title: "Sem formatação", default: false) var plainText: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Copiar \(\.$item) do Beiral") { \.$plainText }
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
    static let title: LocalizedStringResource = "Salvar texto no Beiral"
    static let description = IntentDescription("Acrescenta um texto ao histórico sem tocar na área de transferência.")

    @Parameter(title: "Texto", inputOptions: String.IntentInputOptions(multiline: true)) var text: String

    static var parameterSummary: some ParameterSummary { Summary("Salvar \(\.$text) no Beiral") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ClipItemEntity> {
        try await ClipItemStore.ready()
        guard let made = ClipItemStore.history().addText(text) else { throw IntentError.emptyText }
        return .result(value: ClipItemEntity(made))
    }
}

struct OpenClipShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Abrir o histórico do Beiral"
    static let description = IntentDescription("Abre a prateleira, como o atalho do teclado.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await ClipItemStore.ready()
        ClipShelfController.shared.show()
        return .result()
    }
}

// MARK: - Bandeja

struct AddFilesToTrayIntent: AppIntent {
    static let title: LocalizedStringResource = "Adicionar arquivos à Bandeja do Beiral"
    static let description = IntentDescription("Guarda uma cópia dos arquivos. Vários entram juntos, numa pilha.")

    @Parameter(title: "Arquivos", supportedContentTypes: [.item]) var files: [IntentFile]

    static var parameterSummary: some ParameterSummary { Summary("Adicionar \(\.$files) à Bandeja") }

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
                let data = file.data, name = TrayDrop.fileName(file.filename, fallback: "Arquivo")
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
    static let title: LocalizedStringResource = "Adicionar texto à Bandeja do Beiral"
    static let description = IntentDescription("Guarda um texto. Um endereço da web vira link.")

    @Parameter(title: "Texto", inputOptions: String.IntentInputOptions(multiline: true)) var text: String

    static var parameterSummary: some ParameterSummary { Summary("Adicionar \(\.$text) à Bandeja") }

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
    static let title: LocalizedStringResource = "Adicionar link à Bandeja do Beiral"
    static let description = IntentDescription("Guarda um link da web.")

    @Parameter(title: "Link") var link: URL

    static var parameterSummary: some ParameterSummary { Summary("Adicionar \(\.$link) à Bandeja") }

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
    static let title: LocalizedStringResource = "Adicionar a área de transferência à Bandeja"
    static let description = IntentDescription("Guarda na Bandeja o que está na área de transferência agora.")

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
    static let title: LocalizedStringResource = "Restaurar o que saiu da Bandeja"
    static let description = IntentDescription("Traz de volta o que foi removido por último.")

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
    static let title: LocalizedStringResource = "Mostrar a Bandeja do Beiral"
    static let description = IntentDescription("Abre o notch na Bandeja.")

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
                    phrases: ["Abrir o histórico do \(.applicationName)"],
                    shortTitle: "Abrir o histórico", systemImageName: "clipboard")
        AppShortcut(intent: RecentClipsIntent(),
                    phrases: ["Itens recentes do \(.applicationName)"],
                    shortTitle: "Itens recentes", systemImageName: "clock")
        AppShortcut(intent: SaveTextIntent(),
                    phrases: ["Salvar texto no \(.applicationName)"],
                    shortTitle: "Salvar texto", systemImageName: "square.and.arrow.down")
        AppShortcut(intent: ShowTrayIntent(),
                    phrases: ["Mostrar a Bandeja do \(.applicationName)"],
                    shortTitle: "Mostrar a Bandeja", systemImageName: "tray")
        AppShortcut(intent: AddClipboardToTrayIntent(),
                    phrases: ["Adicionar a área de transferência ao \(.applicationName)"],
                    shortTitle: "Guardar na Bandeja", systemImageName: "tray.and.arrow.down")
        AppShortcut(intent: RestoreTrayIntent(),
                    phrases: ["Restaurar itens da Bandeja do \(.applicationName)"],
                    shortTitle: "Restaurar", systemImageName: "arrow.uturn.backward")
    }
}
