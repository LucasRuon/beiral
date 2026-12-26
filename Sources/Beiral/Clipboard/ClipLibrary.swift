import Foundation

/// Tipo de um item do histórico, para o filtro e a cor do cartão.
enum ClipKind: String, Codable, CaseIterable, Identifiable {
    case text, link, color, image, file
    var id: String { rawValue }
    var title: String {
        switch self {
        case .text: String(localized: "Text")
        case .link: String(localized: "Link")
        case .color: String(localized: "Color")
        case .image: String(localized: "Image")
        case .file: String(localized: "File")
        }
    }
    var plural: String {
        switch self {
        case .text: String(localized: "Texts")
        case .link: String(localized: "Links")
        case .color: String(localized: "Colors")
        case .image: String(localized: "Images")
        case .file: String(localized: "Files")
        }
    }
    var symbol: String {
        switch self {
        case .text: "text.alignleft"
        case .link: "link"
        case .color: "paintpalette"
        case .image: "photo"
        case .file: "doc"
        }
    }

    /// Texto copiado que é só um link ou só uma cor vira cartão próprio.
    static func of(_ text: String) -> ClipKind {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if RGBA(s) != nil { return .color }
        if s.count < 4000, !s.contains(where: \.isWhitespace), let url = URL(string: s), let scheme = url.scheme?.lowercased() {
            if ["http", "https"].contains(scheme), url.host()?.isEmpty == false { return .link }
            if scheme == "mailto", s.contains("@") { return .link }
        }
        return .text
    }
}

/// Cor escrita como `#RGB`, `#RRGGBB`, `#RRGGBBAA`, `rgb()` ou `rgba()`.
struct RGBA: Equatable {
    var r, g, b, a: Double

    init?(_ s: String) {
        if s.hasPrefix("#") {
            var hex = String(s.dropFirst())
            guard hex.allSatisfy(\.isHexDigit) else { return nil }
            if hex.count == 3 {
                // "#123" costuma ser número de tarefa, não cor.
                guard hex.contains(where: \.isLetter) else { return nil }
                hex = hex.map { "\($0)\($0)" }.joined()
            }
            guard hex.count == 6 || hex.count == 8, let v = UInt64(hex, radix: 16) else { return nil }
            let n = hex.count == 8 ? v : v << 8 | 0xFF
            (r, g, b, a) = (Double(n >> 24 & 0xFF) / 255, Double(n >> 16 & 0xFF) / 255, Double(n >> 8 & 0xFF) / 255, Double(n & 0xFF) / 255)
            return
        }
        let low = s.lowercased()
        guard low.count < 40, low.hasSuffix(")"), low.hasPrefix("rgb(") || low.hasPrefix("rgba("), let open = low.firstIndex(of: "(") else { return nil }
        let parts = low[low.index(after: open)...].dropLast().split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 3 || parts.count == 4, parts.allSatisfy({ $0 != nil }) else { return nil }
        let v = parts.compactMap { $0 }
        guard v.prefix(3).allSatisfy({ (0...255).contains($0) }), v.count == 3 || (0...1).contains(v[3]) else { return nil }
        (r, g, b, a) = (v[0] / 255, v[1] / 255, v[2] / 255, v.count == 4 ? v[3] : 1)
    }

    /// Escuro pede texto claro por cima.
    var isDark: Bool { 0.299 * r + 0.587 * g + 0.114 * b < 0.55 }
}

struct ClipItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: ClipKind
    /// Texto, link ou cor. Vazio em imagem e arquivo.
    var text = ""
    var paths: [String] = []
    /// Nome do arquivo da imagem (em disco quando o histórico é salvo, senão na memória).
    var imageFile: String?
    /// Arquivo com a formatação do texto (RTF e HTML), guardado junto das imagens.
    var richFile: String?
    var width = 0
    var height = 0
    /// Identifica o conteúdo: copiar de novo a mesma coisa não cria outro item.
    var digest: String
    var app: String?
    var appName: String?
    /// The source as shown. The name saved for the iPhone's clipboard never changes with the interface language.
    var sourceName: String? { app == ClipPasteboard.remoteSource ? String(localized: "iPhone or iPad") : appName }
    var date = Date()
    var copies = 1
    var favorite = false
    /// Formato até a 0.55 (uma categoria por item). Só é lido: vira pinboard em `ClipLibrary.init(from:)`.
    var category: UUID?
    var boards: [UUID]?
    /// Nome dado por "Renomear".
    var title: String?
    /// Texto lido da imagem (OCR), para a busca e a prévia.
    var ocr: String?
    /// A imagem já foi lida (mesmo sem achar texto).
    var ocrDone: Bool?
    var linkTitle: String?
    /// Arquivo com a imagem da prévia do link.
    var linkImage: String?
    var linkDone: Bool?
    /// Quanto os arquivos do item ocupam, para o limite de espaço.
    var bytes: Int?
    /// `SensitiveKind` quando o texto é senha, chave, cartão ou documento: aparece escondido.
    var sensitive: String?
    /// Quando um dado sensível se apaga sozinho.
    var expiresAt: Date?

    /// Dado sensível não se edita: o editor o mostraria em claro e o prazo de apagar se perderia.
    var isEditable: Bool { sensitive == nil && (kind == .text || kind == .link || kind == .color) }
    var sensitiveKind: SensitiveKind? { sensitive.flatMap(SensitiveKind.init(rawValue:)) }
    /// O texto como pode ser mostrado na tela.
    var shownText: String { sensitiveKind.map { SensitiveDetector.masked(text, kind: $0) } ?? text }
    /// Os pinboards em que o item está.
    var pinboards: [UUID] {
        get { boards ?? [] }
        set { boards = newValue.isEmpty ? nil : newValue }
    }
    /// Favoritos e itens de um pinboard não saem pelos limites nem por "Limpar histórico".
    var pinned: Bool { favorite || boards != nil }

    /// Os arquivos que o item tem fora do índice.
    var dataFiles: [String] { [imageFile, richFile, linkImage].compactMap { $0 } }

    var fileNames: String { paths.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ") }
}

/// Uma coleção com nome e cor. Um item pode estar em várias.
struct ClipPinboard: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// Sem cor escolhida (as antigas categorias), sai uma do identificador.
    var color: String?

    /// As cores da Prancheta.
    static let palette: [(hex: String, name: String)] = [
        ("#FF453A", String(localized: "Red")), ("#FF9F0A", String(localized: "Orange")), ("#FFD60A", String(localized: "Yellow")), ("#32D74B", String(localized: "Green")),
        ("#64D2FF", String(localized: "Light Blue")), ("#0A84FF", String(localized: "Blue")), ("#BF5AF2", String(localized: "Purple")), ("#FF375F", String(localized: "Pink")), ("#8E8E93", String(localized: "Gray")),
    ]
    var hex: String { color.flatMap { RGBA($0) == nil ? nil : $0 } ?? Self.palette[Int(id.uuid.0) % Self.palette.count].hex }
}

/// Quanto tempo um item não fixado fica.
enum ClipRetention: String, CaseIterable, Identifiable {
    case day, week, month, forever
    var id: String { rawValue }
    var title: String {
        switch self {
        case .day: String(localized: "1 day")
        case .week: String(localized: "7 days")
        case .month: String(localized: "30 days")
        case .forever: String(localized: "Forever")
        }
    }
    var maxAge: TimeInterval? {
        switch self {
        case .day: 86_400
        case .week: 7 * 86_400
        case .month: 30 * 86_400
        case .forever: nil
        }
    }
}

/// O que fazer quando o que se copia é um dado sensível.
enum SensitiveAction: String, CaseIterable, Identifiable {
    case mask, expire, skip
    static let defaultSeconds = 300
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mask: String(localized: "hide.masked", defaultValue: "Hide")
        case .expire: String(localized: "Hide and delete later")
        case .skip: String(localized: "Don’t save")
        }
    }
}

/// O histórico em si, sem tocar em disco nem na área de transferência.
struct ClipLibrary: Codable, Equatable {
    var items: [ClipItem] = []
    var pinboards: [ClipPinboard] = []

    init(items: [ClipItem] = [], pinboards: [ClipPinboard] = []) {
        (self.items, self.pinboards) = (items, pinboards)
    }

    /// No disco os pinboards continuam em `categories`, o nome que tinham.
    private enum CodingKeys: String, CodingKey { case items, pinboards = "categories" }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        items = try values.decode([ClipItem].self, forKey: .items)
        pinboards = try values.decode([ClipPinboard].self, forKey: .pinboards)
        for i in items.indices {
            guard let old = items[i].category else { continue }
            if !items[i].pinboards.contains(old) { items[i].pinboards.append(old) }
            items[i].category = nil
        }
    }

    /// Junta ao salvo o que ficou só na memória: no conteúdo repetido, o que foi marcado dos dois lados vale.
    mutating func unite(_ memory: ClipItem) {
        insert(memory)
        items[0].favorite = items[0].favorite || memory.favorite
        items[0].pinboards += memory.pinboards.filter { !items[0].pinboards.contains($0) }
        if let title = memory.title { items[0].title = title }
        if items[0].pinned { items[0].expiresAt = nil }
    }

    /// Põe na frente. Conteúdo repetido mantém a identidade, o nome, o favorito e os pinboards.
    mutating func insert(_ new: ClipItem) {
        var item = new
        if let i = items.firstIndex(where: { $0.digest == new.digest }) {
            let old = items.remove(at: i)
            item.id = old.id
            item.favorite = old.favorite
            item.boards = old.boards
            item.title = old.title
            item.imageFile = old.imageFile ?? new.imageFile
            // O que já foi lido da imagem ou buscado do link continua valendo.
            if old.imageFile != nil { (item.width, item.height, item.bytes) = (old.width, old.height, old.bytes) }
            (item.ocr, item.ocrDone) = (old.ocr, old.ocrDone)
            if new.kind == .link {
                (item.linkTitle, item.linkImage, item.linkDone) = (old.linkTitle, old.linkImage, old.linkDone)
                if old.linkImage != nil { item.bytes = old.bytes }
            }
            item.copies = old.copies + 1
            if item.pinned { item.expiresAt = nil }
        }
        items.insert(item, at: 0)
    }

    /// Volta a copiar um item que já está no histórico.
    mutating func touch(_ id: UUID, now: Date = Date()) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items.remove(at: i)
        item.copies += 1
        item.date = now
        items.insert(item, at: 0)
    }

    mutating func update(_ id: UUID, _ change: (inout ClipItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
        // Quem foi favoritado ou posto numa categoria não se apaga mais sozinho.
        if items[i].pinned { items[i].expiresAt = nil }
    }

    /// Esconde o que o detector reconhecer, sem marcar para apagar: é o que já estava salvo antes dele.
    mutating func maskSensitive(_ categories: SensitiveCategories = .all) {
        for i in items.indices where items[i].sensitive == nil && (items[i].kind == .text || items[i].kind == .link) {
            items[i].sensitive = SensitiveDetector.detect(items[i].text, categories: categories)?.rawValue
        }
    }

    /// Aplica tamanho (0 = sem limite), prazo e teto de imagens. Só mexe no que não está fixado.
    /// `held`: não saem pelos tetos de quantidade, só pelos prazos.
    /// `imageMaxAge` é o prazo só das imagens; `maxBytes` (0 = sem limite), o teto dos arquivos guardados.
    mutating func prune(limit: Int, maxImages: Int, maxAge: TimeInterval?, imageMaxAge: TimeInterval? = nil,
                        maxBytes: Int = 0, held: Set<UUID> = [], now: Date = Date()) {
        var count = 0, images = 0
        items = items.filter { item in
            if item.pinned { return true }
            if let expiresAt = item.expiresAt, expiresAt <= now { return false }
            if let maxAge, now.timeIntervalSince(item.date) > maxAge { return false }
            if limit > 0, count >= limit, !held.contains(item.id) { return false }
            if item.kind == .image {
                if let imageMaxAge, now.timeIntervalSince(item.date) > imageMaxAge { return false }
                if images >= maxImages, !held.contains(item.id) { return false }
                images += 1
            }
            count += 1
            return true
        }
        enforce(maxBytes: maxBytes, held: held)
    }

    /// Acima do teto saem primeiro as imagens mais antigas; se não bastar, os outros itens perdem o anexo
    /// (formatação, imagem da prévia), mas o texto fica. Os fixados contam e não mudam; o mais novo também não sai.
    private mutating func enforce(maxBytes: Int, held: Set<UUID>) {
        var total = items.reduce(0) { $0 + ($1.bytes ?? 0) }
        guard maxBytes > 0, total > maxBytes else { return }
        let loose = items.dropFirst().reversed().filter { !$0.pinned && !held.contains($0.id) && ($0.bytes ?? 0) > 0 }
        var out: Set<UUID> = []
        for item in loose where item.kind == .image {
            guard total > maxBytes else { break }
            total -= item.bytes ?? 0
            out.insert(item.id)
        }
        for item in loose where item.kind != .image {
            guard total > maxBytes else { break }
            total -= item.bytes ?? 0
            edit(item.id) { ($0.richFile, $0.linkImage, $0.bytes) = (nil, nil, nil) }
        }
        items.removeAll { out.contains($0.id) }
    }

    /// Muda o que foi descoberto sobre um item (texto lido, prévia), sem contar como escolha do usuário.
    mutating func edit(_ id: UUID, _ change: (inout ClipItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
    }

    mutating func clearHistory() { items.removeAll { !$0.pinned } }

    mutating func removePinboard(_ id: UUID) {
        pinboards.removeAll { $0.id == id }
        for i in items.indices { items[i].pinboards.removeAll { $0 == id } }
    }

    /// Nome vazio não cria; repetido devolve o que já existe.
    @discardableResult
    mutating func addPinboard(_ name: String, color: String? = nil) -> ClipPinboard? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if let same = pinboards.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) { return same }
        let board = ClipPinboard(name: name, color: color ?? ClipPinboard.palette[pinboards.count % ClipPinboard.palette.count].hex)
        pinboards.append(board)
        return board
    }

    /// Põe ou tira um item de um pinboard.
    mutating func pin(_ id: UUID, to board: UUID, _ on: Bool) {
        guard pinboards.contains(where: { $0.id == board }) else { return }
        update(id) {
            if !on { $0.pinboards.removeAll { $0 == board } }
            else if !$0.pinboards.contains(board) { $0.pinboards.append(board) }
        }
    }

    /// Nome do item; vazio volta ao de sempre.
    mutating func rename(_ id: UUID, to name: String) {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        edit(id) { $0.title = name.isEmpty ? nil : name }
    }

    /// Troca o texto de um item de texto, link ou cor. O que dependia do texto antigo (formatação, prévia,
    /// marca de sensível) sai; quem chama põe a marca de novo.
    mutating func setText(_ id: UUID, _ text: String) {
        edit(id) { item in
            guard item.kind == .text || item.kind == .link || item.kind == .color, item.text != text else { return }
            item.text = text
            item.kind = ClipKind.of(text)
            item.digest = ClipPasteboard.digest(.text(text))
            (item.richFile, item.linkTitle, item.linkImage, item.linkDone, item.bytes) = (nil, nil, nil, nil, nil)
            (item.sensitive, item.expiresAt) = (nil, nil)
        }
    }
}

/// O que a prateleira mostra.
struct ClipFilter: Equatable {
    var query = ""
    var kind: ClipKind?
    var favorites = false
    var pinboard: UUID?

    func apply(_ items: [ClipItem], pinboards: [ClipPinboard] = []) -> [ClipItem] {
        let search = ClipSearch(query)
        let names = Dictionary(pinboards.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return items.filter { item in
            if let kind, item.kind != kind { return false }
            if favorites, !item.favorite { return false }
            if let pinboard, !item.pinboards.contains(pinboard) { return false }
            return search.isEmpty || search.matches(item, pinboards: item.pinboards.compactMap { names[$0] })
        }
    }
}
