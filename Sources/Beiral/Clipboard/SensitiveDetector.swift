import Foundation

/// Tipos de dado sensível reconhecidos (portado da Prancheta).
enum SensitiveKind: String, CaseIterable {
    case password, apiKey, card, cpf, cnpj

    var label: String {
        switch self {
        case .password: String(localized: "Password")
        case .apiKey: String(localized: "Key or token")
        case .card: String(localized: "Card")
        case .cpf: "CPF"
        case .cnpj: "CNPJ"
        }
    }
}

/// O que procurar (Ajustes > Área de transferência).
struct SensitiveCategories {
    var passwords = true
    var tokens = true
    var cards = true
    var documents = true

    static let all = SensitiveCategories()

    /// O que você deixou ligado em Ajustes > Área de transferência.
    static func current(_ d: UserDefaults = .standard) -> SensitiveCategories {
        func on(_ key: String) -> Bool { d.object(forKey: key) as? Bool ?? true }
        return SensitiveCategories(passwords: on(Pref.clipboardDetectPasswords), tokens: on(Pref.clipboardDetectTokens),
                                   cards: on(Pref.clipboardDetectCards), documents: on(Pref.clipboardDetectDocuments))
    }
}

/// Reconhece senhas, chaves de API, cartões, CPF e CNPJ num texto copiado.
enum SensitiveDetector {
    static func detect(_ text: String, categories: SensitiveCategories = .all) -> SensitiveKind? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Chaves conhecidas contam mesmo no meio de um texto maior.
        if categories.tokens, containsKnownSecret(trimmed) { return .apiKey }

        // O resto só conta quando o item inteiro é o dado (um texto longo que cita um CPF não some por isso).
        guard trimmed.count <= 256 else { return nil }
        if categories.documents, isCPF(trimmed) { return .cpf }
        if categories.documents, isCNPJ(trimmed) { return .cnpj }
        if categories.cards, isCardNumber(trimmed) { return .card }
        if categories.tokens, isGenericToken(trimmed) { return .apiKey }
        if categories.passwords, looksLikePassword(trimmed) { return .password }
        return nil
    }

    /// O que aparece no lugar do texto, com o fim quando ajuda a reconhecer.
    static func masked(_ text: String, kind: SensitiveKind) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.filter(\.isNumber)
        switch kind {
        case .password:
            return String(repeating: "•", count: min(max(trimmed.count, 8), 16))
        case .apiKey:
            if trimmed.count > 64 || trimmed.contains(where: \.isWhitespace) { return String(localized: "Text with a key or token") }
            return String(trimmed.prefix(4)) + String(repeating: "•", count: 12)
        case .card:
            return "•••• •••• •••• " + String(digits.suffix(4))
        case .cpf:
            return "•••.•••.•••-" + String(digits.suffix(2))
        case .cnpj:
            return "••.•••.•••/••••-" + String(trimmed.suffix(2))
        }
    }

    // MARK: - Chaves e tokens

    private static let secretPatterns: [NSRegularExpression] = [
        #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,                     // chave privada
        #"\bsk-(?:proj-|ant-[a-z0-9]+-)?[A-Za-z0-9_\-]{20,}"#,     // OpenAI, Anthropic
        #"\b[spr]k_(?:live|test)_[A-Za-z0-9]{16,}"#,               // Stripe
        #"\bgh[pousr]_[A-Za-z0-9]{30,}"#,                          // GitHub
        #"\bgithub_pat_[A-Za-z0-9_]{40,}"#,                        // GitHub
        #"\bglpat-[A-Za-z0-9_\-]{20,}"#,                           // GitLab
        #"\bxox[abposr]-[A-Za-z0-9\-]{10,}"#,                      // Slack
        #"\bAKIA[0-9A-Z]{16}\b"#,                                  // AWS
        #"\bAIza[0-9A-Za-z_\-]{35}"#,                              // Google
        #"\bya29\.[0-9A-Za-z_\-]{20,}"#,                           // Google OAuth
        #"\bEAA[A-Za-z0-9]{80,}"#,                                 // Meta (Facebook/Instagram)
        #"\bnpm_[A-Za-z0-9]{36}\b"#,                               // npm
        #"\bhf_[A-Za-z0-9]{30,}"#,                                 // Hugging Face
        #"\beyJ[A-Za-z0-9_\-]{10,}\.eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}"#, // JWT
        #"(?i)\bbearer\s+[A-Za-z0-9_\-\.=]{20,}"#,                 // cabeçalho Authorization
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    static func containsKnownSecret(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return secretPatterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }

    /// Sequência longa e aleatória (maiúsculas, minúsculas e números), típica de token. Hash do Git e UUID ficam de fora.
    static func isGenericToken(_ text: String) -> Bool {
        guard text.count >= 32, !text.contains("://"), !text.hasPrefix("/") else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-.=+/"))
        guard text.unicodeScalars.allSatisfy({ allowed.contains($0) && $0.isASCII }) else { return false }
        return text.contains(where: \.isUppercase) && text.contains(where: \.isLowercase)
            && text.contains(where: \.isNumber)
    }

    // MARK: - Senhas

    /// Pontuação comum em nomes de arquivo, domínios e código: não conta como símbolo de senha.
    private static let neutralSymbols: Set<Character> = [".", "-", "_", "/"]

    /// Uma palavra só, de 8 a 64 caracteres, com 3 tipos entre maiúsculas, minúsculas, números e símbolos, e 3 letras.
    static func looksLikePassword(_ text: String) -> Bool {
        guard (8...64).contains(text.count),
              !text.contains(where: \.isWhitespace),
              !text.contains("://"), !text.hasPrefix("/"), !text.hasPrefix("~"),
              !isEmail(text)
        else { return false }

        let letters = text.filter(\.isLetter).count
        guard letters >= 3 else { return false }

        let hasLower = text.contains(where: \.isLowercase)
        let hasUpper = text.contains(where: \.isUppercase)
        let hasDigit = text.contains(where: \.isNumber)
        let hasSymbol = text.contains { !$0.isLetter && !$0.isNumber && !neutralSymbols.contains($0) }
        return [hasLower, hasUpper, hasDigit, hasSymbol].filter { $0 }.count >= 3
    }

    private static func isEmail(_ text: String) -> Bool {
        text.range(of: #"^[^@\s]+@[^@\s]+\.[A-Za-z]{2,}\.?$"#, options: .regularExpression) != nil
    }

    // MARK: - Documentos

    /// Só dígitos e a pontuação de sempre (". - /" e espaço).
    private static func onlyDocumentCharacters(_ text: String, allowLetters: Bool = false) -> Bool {
        text.allSatisfy { $0.isNumber || ".-/ ".contains($0) || (allowLetters && $0.isASCII && $0.isLetter) }
    }

    static func isCPF(_ text: String) -> Bool {
        guard onlyDocumentCharacters(text) else { return false }
        let digits = text.compactMap(\.wholeNumberValue)
        guard digits.count == 11, Set(digits).count > 1 else { return false }

        func checkDigit(_ slice: ArraySlice<Int>, startWeight: Int) -> Int {
            let sum = zip(slice, stride(from: startWeight, to: 1, by: -1)).reduce(0) { $0 + $1.0 * $1.1 }
            let rest = (sum * 10) % 11
            return rest == 10 ? 0 : rest
        }
        return checkDigit(digits[0..<9], startWeight: 10) == digits[9]
            && checkDigit(digits[0..<10], startWeight: 11) == digits[10]
    }

    /// CNPJ numérico e alfanumérico (desde julho de 2026): 12 caracteres de 0–9/A–Z e 2 dígitos. O valor de cada
    /// um é o código ASCII menos 48, o que mantém a conta antiga para números.
    static func isCNPJ(_ text: String) -> Bool {
        guard onlyDocumentCharacters(text.uppercased(), allowLetters: true) else { return false }
        let characters = text.uppercased().filter { $0.isNumber || ($0.isASCII && $0.isLetter) }
        guard characters.count == 14 else { return false }

        let values = characters.map { Int($0.asciiValue ?? 0) - 48 }
        let checkDigits = values.suffix(2)
        guard checkDigits.allSatisfy({ (0...9).contains($0) }), Set(values).count > 1 else { return false }

        func checkDigit(_ slice: ArraySlice<Int>) -> Int {
            let weights = slice.count == 12 ? [5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2]
                                            : [6, 5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2]
            let sum = zip(slice, weights).reduce(0) { $0 + $1.0 * $1.1 }
            let rest = sum % 11
            return rest < 2 ? 0 : 11 - rest
        }
        return checkDigit(values[0..<12]) == values[12] && checkDigit(values[0..<13]) == values[13]
    }

    /// 13 a 19 dígitos (com espaços ou traços), bandeira conhecida e dígito de Luhn certo.
    static func isCardNumber(_ text: String) -> Bool {
        guard text.allSatisfy({ $0.isNumber || $0 == " " || $0 == "-" }) else { return false }
        let digits = text.compactMap(\.wholeNumberValue)
        guard (13...19).contains(digits.count), let first = digits.first, (3...6).contains(first) else { return false }

        let sum = digits.reversed().enumerated().reduce(0) { total, pair in
            let (index, digit) = pair
            guard index % 2 == 1 else { return total + digit }
            let doubled = digit * 2
            return total + (doubled > 9 ? doubled - 9 : doubled)
        }
        return sum % 10 == 0
    }
}
