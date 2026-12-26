import Foundation

/// Busca com filtros: `app:safari tipo:imagem data:hoje "frase exata" palavra` (portado da Prancheta).
struct ClipSearch: Equatable {
    var apps: [String] = []
    var types: [String] = []
    var categories: [String] = []
    var dates: [Range<Date>] = []
    /// Palavras e frases; todas precisam aparecer. Já sem acento e em minúsculas.
    var terms: [[UInt8]] = []

    var isEmpty: Bool { apps.isEmpty && types.isEmpty && categories.isEmpty && dates.isEmpty && terms.isEmpty }

    private enum Key: CaseIterable {
        case app, type, date, category
        var aliases: [String] {
            switch self {
            case .app: ["app"]
            case .type: ["tipo", "type"]
            case .date: ["data", "date", "quando"]
            case .category: ["pinboard", "categoria"]
            }
        }
    }

    private static let typeAliases: [String: String] = [
        "texto": "texto", "textos": "texto", "text": "texto",
        "link": "link", "links": "link", "url": "link",
        "cor": "cor", "cores": "cor", "color": "cor",
        "imagem": "imagem", "imagens": "imagem", "image": "imagem", "img": "imagem", "print": "imagem", "foto": "imagem",
        "arquivo": "arquivo", "arquivos": "arquivo", "file": "arquivo",
        "sensivel": "sensivel", "sensiveis": "sensivel", "senha": "sensivel", "senhas": "sensivel",
    ]
    private static let dateAliases = [
        "hoje": "hoje", "today": "hoje", "ontem": "ontem", "yesterday": "ontem",
        "semana": "semana", "week": "semana", "mes": "mes", "month": "mes",
    ]

    /// Minúsculas e sem acento.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
    }

    /// Separa em palavras, mantendo juntas as partes entre aspas (`app:"Google Chrome"`).
    static func tokenize(_ input: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quoted = false
        for c in input {
            if c == "\"" || c == "“" || c == "”" {
                quoted.toggle()
                current.append("\"")
            } else if c.isWhitespace && !quoted {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else {
                current.append(c)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    /// Só para chaves conhecidas: "https://…" e "10:30" continuam sendo palavras.
    private static func split(_ token: String) -> (Key, String)? {
        guard let colon = token.firstIndex(of: ":") else { return nil }
        let name = fold(String(token[..<colon]))
        guard let key = Key.allCases.first(where: { $0.aliases.contains(name) }) else { return nil }
        return (key, unquote(String(token[token.index(after: colon)...])))
    }

    private static func unquote(_ text: String) -> String { text.replacingOccurrences(of: "\"", with: "") }

    init(_ input: String, now: Date = .now, calendar: Calendar = .current) {
        func term(_ token: String) {
            let text = Self.fold(Self.unquote(token))
            if !text.isEmpty { terms.append(Array(text.utf8)) }
        }
        for token in Self.tokenize(input) {
            guard let (key, value) = Self.split(token) else { term(token); continue }
            // "app:" ainda sem valor, enquanto se digita.
            if value.isEmpty { continue }
            switch key {
            case .app: apps.append(Self.fold(value))
            case .category: categories.append(Self.fold(value))
            case .type:
                if let type = Self.typeAliases[Self.fold(value)] { types.append(type) } else { term(token) }
            case .date:
                if let range = Self.range(value, now: now, calendar: calendar) { dates.append(range) } else { term(token) }
            }
        }
    }

    /// `hoje`, `ontem`, `semana`, `mês`, dd/mm, dd/mm/aaaa ou aaaa-mm-dd.
    private static func range(_ value: String, now: Date, calendar: Calendar) -> Range<Date>? {
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today) ?? today }
        switch dateAliases[fold(value)] {
        case "hoje": return today..<day(1)
        case "ontem": return day(-1)..<today
        case "semana": return day(-6)..<day(1)
        case "mes": return day(-29)..<day(1)
        default: break
        }
        let numbers = value.split(whereSeparator: { $0 == "/" || $0 == "-" }).compactMap { Int($0) }
        var parts = DateComponents()
        if value.contains("-"), numbers.count == 3 {
            (parts.year, parts.month, parts.day) = (numbers[0], numbers[1], numbers[2])
        } else if value.contains("/"), numbers.count == 2 || numbers.count == 3 {
            parts.day = numbers[0]
            parts.month = numbers[1]
            let year = numbers.count == 3 ? numbers[2] : calendar.component(.year, from: now)
            parts.year = year < 100 ? year + 2000 : year
        } else {
            return nil
        }
        guard let start = calendar.date(from: parts), calendar.component(.day, from: start) == parts.day,
              let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        return start..<end
    }

    /// Busca de bytes com `memmem`: não trata acento e caixa a cada tecla.
    func matchesTerms(_ index: String) -> Bool {
        var haystack = index
        return haystack.withUTF8 { buffer in
            terms.allSatisfy { needle in
                needle.withUnsafeBytes { term in
                    buffer.count >= term.count
                        && memmem(buffer.baseAddress, buffer.count, term.baseAddress, term.count) != nil
                }
            }
        }
    }

    func matches(_ item: ClipItem, pinboards: [String] = []) -> Bool {
        if !types.isEmpty, !types.contains(where: { $0 == "sensivel" ? item.sensitive != nil : $0 == item.kind.searchName }) {
            return false
        }
        if !apps.isEmpty {
            let names = Self.fold([item.appName, item.app].compactMap { $0 }.joined(separator: "\n"))
            if !apps.contains(where: { names.contains($0) }) { return false }
        }
        if !categories.isEmpty {
            let names = pinboards.map(Self.fold)
            if !categories.contains(where: names.contains) { return false }
        }
        if !dates.isEmpty, !dates.contains(where: { $0.contains(item.date) }) { return false }
        return terms.isEmpty || matchesTerms(ClipSearchIndex.shared.text(for: item))
    }

    // MARK: - Sugestões enquanto se digita

    struct Suggestions: Equatable {
        /// O fim da busca que será trocado ("app:sa").
        let replacing: String
        let options: [String]

        func apply(_ option: String, to query: String) -> String {
            query.hasSuffix(replacing) ? String(query.dropLast(replacing.count)) + option : query
        }
    }

    /// Depois de `app:`, `tipo:` ou `data:`, os valores; antes, duas letras de uma chave sugerem a chave.
    static func suggestions(for input: String, apps: [String]) -> Suggestions? {
        guard let last = tokenize(input).last, !input.hasSuffix(" ") else { return nil }
        guard let (key, typed) = split(last) else {
            let word = fold(last)
            guard word.count >= 2, word.allSatisfy(\.isLetter) else { return nil }
            let options = ["app", "tipo", "data"].filter { $0.hasPrefix(word) }.map { $0 + ":" }
            return options.isEmpty ? nil : Suggestions(replacing: last, options: options)
        }
        let candidates: [String]
        switch key {
        case .app: candidates = apps
        case .type: candidates = ["texto", "link", "cor", "imagem", "arquivo", "sensível"]
        case .date: candidates = ["hoje", "ontem", "semana", "mês"]
        case .category: return nil
        }
        let typedFolded = fold(typed)
        let open = candidates.filter { fold($0) != typedFolded }
        let starting = open.filter { typedFolded.isEmpty || fold($0).hasPrefix(typedFolded) }
        // De duas letras em diante, também quem contém ("chr" acha "Google Chrome").
        let containing = typedFolded.count >= 2
            ? open.filter { !fold($0).hasPrefix(typedFolded) && fold($0).contains(typedFolded) } : []
        let written = last[..<(last.firstIndex(of: ":") ?? last.endIndex)]
        let options = (starting + containing).prefix(5).map { value in
            "\(written):" + (value.contains(" ") ? "\"\(value)\"" : value) + " "
        }
        return options.isEmpty ? nil : Suggestions(replacing: last, options: Array(options))
    }
}

extension ClipKind {
    /// O nome do tipo na busca.
    var searchName: String {
        switch self {
        case .text: "texto"
        case .link: "link"
        case .color: "cor"
        case .image: "imagem"
        case .file: "arquivo"
        }
    }
}

/// O texto de cada item já sem acento e em minúsculas, montado uma vez. Só na memória.
final class ClipSearchIndex {
    static let shared = ClipSearchIndex()
    private struct Source: Equatable {
        var fields: [String?]
    }
    private var cache: [UUID: (source: Source, index: String)] = [:]
    private let lock = NSLock()

    func text(for item: ClipItem) -> String {
        // O texto escondido não entra na busca: acharia por adivinhação o que não se mostra.
        let hidden = item.sensitiveKind
        let source = Source(fields: [hidden == nil ? item.text : hidden?.label, item.paths.isEmpty ? nil : item.fileNames,
                                     item.appName, item.kind.title, item.title, hidden == nil ? item.ocr : nil,
                                     hidden == nil ? item.linkTitle : nil])
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[item.id], cached.source == source { return cached.index }
        let index = ClipSearch.fold(source.fields.compactMap { $0 }.joined(separator: "\n"))
        cache[item.id] = (source, index)
        return index
    }

    /// Esquece os que saíram do histórico.
    func keep(_ ids: Set<UUID>) { lock.withLock { cache = cache.filter { ids.contains($0.key) } } }
}
