import Foundation

/// Phone number reduced to the part identifying a person, based on how much was entered. Older Brazilian mobile
/// numbers appear with and without the ninth digit: both forms normalize to the same value.
enum PhoneNumber: Equatable {
    /// With country code (digits only).
    case international(String)
    /// With area code, without country code.
    case national(String)
    /// Number only, without area code.
    case local(String)
    /// Short service number ("29000"): exact matches only.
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
            // 0 + carrier (2) + area code + number.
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

    /// The ninth digit was prepended to mobile numbers starting with 6 through 9. Keep a 9 followed by 2 through 5:
    /// removing it would confuse a mobile number with a landline.
    private static func hasNinth(_ subscriber: Substring) -> Bool {
        subscriber.count == 9 && subscriber.first == "9" && (subscriber.dropFirst().first ?? "0") >= "6"
    }

    /// Area code + 9 digits → area code + 8 digits.
    private static func dropNinth(_ d: String) -> String {
        d.count == 11 && hasNinth(d.dropFirst(2)) ? String(d.prefix(2) + d.suffix(8)) : d
    }

    /// Match confidence: 3 = fully identical, 2 = one lacks the country code, 1 = one lacks the area code (may belong
    /// to someone else), 0 = different.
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

/// Names by phone number and email. Prefer full numbers; accept a number without an area code only for a unique
/// person.
struct ContactIndex: Sendable {
    private var emails: [String: String] = [:]
    /// Last 8 digits (or the entire short number) → candidates.
    private var phones: [String: [(raw: String, name: String)]] = [:]

    /// All indexed entries, for recipient suggestions.
    private(set) var entries: [(name: String, handle: String)] = []

    /// Contacts whose name (ignoring accents) or number/email matches the input.
    func search(_ query: String, limit: Int = 6) -> [(name: String, handle: String)] {
        var seen: Set<String> = []
        var out: [(name: String, handle: String)] = []
        // Filter before sorting: no need to sort the entire address book on every keystroke.
        let found = entries.filter { Self.matches(query, name: $0.name, handle: $0.handle) }
        for e in found.sorted(by: { ($0.name, $0.handle) < ($1.name, $1.handle) }) {
            // The same number appears in several formats (and in duplicate contacts).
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
        // Number entered with spaces, parentheses, or a hyphen.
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
        // No area code and multiple possible owners: show the number rather than the wrong name.
        if best == 1, names.count > 1 { return nil }
        return names.min()
    }

    private static func email(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces).lowercased() }
}

/// Photos by phone number and email, using the same number matching as names.
struct ContactPhotos: Sendable {
    private var index = ContactIndex()
    private var images: [String: Data] = [:]

    mutating func add(_ data: Data, name: String, handles: [String]) {
        let key = "\(name)\u{0}\(images.count)"
        images[key] = data
        for h in handles { index.add(h, name: key) }
    }

    /// Use only a photo matching the name resolved for the number: never someone else's face.
    func data(for handle: String, name: String) -> Data? {
        guard let key = index.name(for: handle), key.hasPrefix(name + "\u{0}") else { return nil }
        return images[key]
    }
}
