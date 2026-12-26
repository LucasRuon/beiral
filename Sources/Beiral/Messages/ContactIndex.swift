import Foundation

/// Telefone reduzido ao que identifica a pessoa, conforme o quanto do número foi escrito.
/// Celulares brasileiros antigos aparecem com e sem o nono dígito: as duas formas viram a mesma.
enum PhoneNumber: Equatable {
    /// Com código do país (só dígitos).
    case international(String)
    /// Com DDD, sem código do país.
    case national(String)
    /// Só o número, sem DDD.
    case local(String)
    /// Número curto de serviço ("29000"): só casa igual.
    case short(String)

    init?(_ raw: String) {
        var d = raw.filter { $0.isASCII && $0.isNumber }
        guard !d.isEmpty else { return nil }
        var international = raw.trimmingCharacters(in: .whitespaces).hasPrefix("+")
        if !international, d.hasPrefix("00"), d.count > 10 { d.removeFirst(2); international = true }
        if international {
            guard d.count >= 8 else { self = .short(d); return }
            self = .international(Self.isBrazilian(d) ? "55" + Self.dropNinth(String(d.dropFirst(2))) : d)
            return
        }
        if d.count < 8 { self = .short(d); return }
        if d.hasPrefix("0") {
            d.removeFirst()
            // 0 + operadora (2) + DDD + número.
            if d.count == 12 || d.count == 13 { d.removeFirst(2) }
        }
        if Self.isBrazilian(d) { self = .international("55" + Self.dropNinth(String(d.dropFirst(2)))); return }
        switch d.count {
        case ..<8: self = .short(d)
        case 8: self = .local(d)
        case 9: self = .local(Self.hasNinth(d[...]) ? String(d.dropFirst()) : d)
        default: self = .national(Self.dropNinth(d))
        }
    }

    var digits: String {
        switch self { case .international(let d), .national(let d), .local(let d), .short(let d): d }
    }

    private static func isBrazilian(_ d: String) -> Bool { d.hasPrefix("55") && (d.count == 12 || d.count == 13) }

    /// O nono dígito foi posto na frente de celulares que começavam com 6 a 9. Um 9 seguido de 2 a 5 fica:
    /// tirá-lo confundiria o celular com um telefone fixo.
    private static func hasNinth(_ subscriber: Substring) -> Bool {
        subscriber.count == 9 && subscriber.first == "9" && (subscriber.dropFirst().first ?? "0") >= "6"
    }

    /// DDD + 9 dígitos → DDD + 8 dígitos.
    private static func dropNinth(_ d: String) -> String {
        d.count == 11 && hasNinth(d.dropFirst(2)) ? String(d.prefix(2) + d.suffix(8)) : d
    }

    /// Quão certo é que os dois são o mesmo número: 3 = idênticos por completo, 2 = um deles sem o código do país,
    /// 1 = um deles sem o DDD (pode ser de outra pessoa), 0 = diferentes.
    func match(_ other: PhoneNumber) -> Int {
        switch (self, other) {
        case (.international(let a), .international(let b)), (.short(let a), .short(let b)): return a == b ? 3 : 0
        case (.national(let a), .national(let b)): return a == b ? 3 : 0
        case (.international(let a), .national(let b)), (.national(let b), .international(let a)):
            return a.hasSuffix(b) && a.count - b.count <= 3 ? 2 : 0
        case (.short, _), (_, .short): return 0
        case (.local(let a), .local(let b)): return a == b ? 1 : 0
        case (.local(let a), let o), (let o, .local(let a)): return o.digits.hasSuffix(a) ? 1 : 0
        }
    }
}

/// Nomes por telefone e e-mail. Prefere o número completo; número sem DDD só vale se apontar para uma pessoa só.
struct ContactIndex: Sendable {
    private var emails: [String: String] = [:]
    /// Últimos 8 dígitos (ou o número curto inteiro) → candidatos.
    private var phones: [String: [(raw: String, name: String)]] = [:]

    /// Tudo o que foi indexado, para sugerir destinatários.
    private(set) var entries: [(name: String, handle: String)] = []

    /// Contatos cujo nome (sem ligar para acentos) ou número/e-mail casa com o que foi digitado.
    func search(_ query: String, limit: Int = 6) -> [(name: String, handle: String)] {
        var seen: Set<String> = []
        var out: [(name: String, handle: String)] = []
        // Filtra antes de ordenar: a agenda inteira não precisa ser ordenada a cada tecla.
        let found = entries.filter { Self.matches(query, name: $0.name, handle: $0.handle) }
        for e in found.sorted(by: { ($0.name, $0.handle) < ($1.name, $1.handle) }) {
            // O mesmo número aparece em várias grafias (e em contatos duplicados).
            let key = e.handle.contains("@") ? Self.email(e.handle)
                : "\(e.name)|\(PhoneNumber(e.handle)?.digits.suffix(8) ?? Substring(e.handle))"
            guard seen.insert(key).inserted else { continue }
            out.append(e)
            if out.count == limit { break }
        }
        return out
    }

    static func matches(_ query: String, name: String, handle: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return false }
        if name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil { return true }
        if handle.range(of: q, options: .caseInsensitive) != nil { return true }
        // Número digitado com espaços, parênteses ou traço.
        let digits = q.filter(\.isNumber)
        return digits.count >= 3 && q.allSatisfy { $0.isNumber || " ()-+.".contains($0) } && handle.filter(\.isNumber).contains(digits)
    }

    mutating func add(_ handle: String, name: String) {
        entries.append((name, handle))
        if handle.contains("@") { emails[Self.email(handle)] = name; return }
        guard let p = PhoneNumber(handle) else { return }
        phones[String(p.digits.suffix(8)), default: []].append((handle, name))
    }

    func name(for handle: String) -> String? {
        if handle.contains("@") { return emails[Self.email(handle)] }
        guard let p = PhoneNumber(handle), let candidates = phones[String(p.digits.suffix(8))] else { return nil }
        let scored = candidates.compactMap { c in PhoneNumber(c.raw).map { (score: $0.match(p), name: c.name) } }
        guard let best = scored.map(\.score).max(), best > 0 else { return nil }
        let names = Set(scored.filter { $0.score == best }.map(\.name))
        // Sem DDD e com mais de um dono possível: melhor mostrar o número do que o nome errado.
        if best == 1, names.count > 1 { return nil }
        return names.min()
    }

    private static func email(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces).lowercased() }
}

/// Fotos por telefone e e-mail, com o mesmo casamento de números dos nomes.
struct ContactPhotos: Sendable {
    private var index = ContactIndex()
    private var images: [String: Data] = [:]

    mutating func add(_ data: Data, name: String, handles: [String]) {
        let key = "\(name)\u{0}\(images.count)"
        images[key] = data
        for h in handles { index.add(h, name: key) }
    }

    /// Só vale a foto de quem tem o nome que o número resolveu: nunca a cara de outra pessoa.
    func data(for handle: String, name: String) -> Data? {
        guard let key = index.name(for: handle), key.hasPrefix(name + "\u{0}") else { return nil }
        return images[key]
    }
}
