import Foundation

/// Quais links copiados podem ser abertos sozinhos para buscar a prévia (portado da Prancheta).
enum LinkSafety {
    static func isWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host(), !host.isEmpty
        else { return false }
        return true
    }

    /// A prévia abre a página sem clique. Ficam de fora:
    /// - a rede local (roteador, `localhost`, `.local`, endereços IP), para o app não disparar nada na sua rede;
    /// - links que parecem de uso único ou com credencial (login, redefinição de senha, confirmação, URL
    ///   assinada), porque buscar a prévia poderia gastar o link antes de você usar.
    static func shouldFetchPreview(_ url: URL) -> Bool {
        guard isWebURL(url), url.user == nil, url.password == nil,
              let host = url.host(percentEncoded: false)
        else { return false }
        if isLocalHost(host) { return false }
        if looksLikeCredentialLink(url) { return false }
        return true
    }

    /// Nomes da rede local e endereços IP escritos direto no link.
    static func isLocalHost(_ rawHost: String) -> Bool {
        var host = rawHost.lowercased()
        if host.hasPrefix("[") { host = String(host.dropFirst().prefix { $0 != "]" }) }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return true }

        // Endereço IP: site público quase nunca usa, e é assim que se chega a roteadores e afins.
        if host.contains(":") { return true }
        if host.split(separator: ".").allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) { return true }

        // Nome sem ponto ("intranet", "nas") só existe na rede local.
        guard host.contains(".") else { return true }
        let localSuffixes = [".localhost", ".local", ".lan", ".home", ".home.arpa", ".internal", ".intranet", ".corp", ".ts.net"]
        return host == "localhost" || localSuffixes.contains { host.hasSuffix($0) }
    }

    /// Parâmetros que costumam levar credencial ou código de uso único.
    private static let credentialParameterParts = [
        "token", "secret", "signature", "password", "passwd", "apikey", "api_key", "api-key",
        "auth", "session", "ticket", "nonce", "otp", "magic", "credential",
    ]
    private static let credentialParameterNames: Set<String> = [
        "code", "key", "sig", "sid", "state", "reset", "hash", "jwt", "pin",
    ]
    /// Trechos de caminho típicos de login, confirmação e redefinição.
    private static let credentialPathWords: Set<String> = [
        "reset", "verify", "verification", "confirm", "confirmation", "magic", "login", "signin",
        "sign-in", "sign_in", "logout", "unsubscribe", "activate", "activation", "invite",
        "invitation", "auth", "oauth", "callback", "token", "password", "recover", "recovery",
        "redefinir", "recuperar", "confirmar", "ativar", "convite", "descadastrar",
    ]

    static func looksLikeCredentialLink(_ url: URL) -> Bool {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)

        for item in components?.queryItems ?? [] {
            let name = item.name.lowercased()
            if credentialParameterNames.contains(name)
                || credentialParameterParts.contains(where: { name.contains($0) }) { return true }
            if let value = item.value, hasRandomToken(value) { return true }
        }

        let segments = url.pathComponents.map { $0.lowercased() }.filter { $0 != "/" }
        if segments.contains(where: { segment in
            credentialPathWords.contains(segment)
                || credentialPathWords.contains(where: { segment.hasPrefix($0 + "-") || segment.hasPrefix($0 + "_") })
        }) { return true }
        if segments.contains(where: hasRandomToken) { return true }

        if let fragment = url.fragment(percentEncoded: false), fragment.contains("=") {
            let lower = fragment.lowercased()
            if credentialParameterParts.contains(where: lower.contains) { return true }
            for pair in lower.split(whereSeparator: { $0 == "&" || $0 == "?" }) {
                let parts = pair.split(separator: "=", maxSplits: 1)
                if parts.count == 2, credentialParameterNames.contains(String(parts[0]))
                    || hasRandomToken(String(parts[1])) { return true }
            }
        }
        return false
    }

    /// 24 ou mais letras e números seguidos, misturados, parecem um token. Palavras de um endereço legível
    /// ("como-fazer-bolo-2024") ficam curtas porque são separadas por hífen.
    static func hasRandomToken(_ text: String) -> Bool {
        var run = 0, hasLetter = false, hasDigit = false
        for scalar in text.unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                run += 1
                if CharacterSet.decimalDigits.contains(scalar) { hasDigit = true } else { hasLetter = true }
                if run >= 24, hasLetter, hasDigit { return true }
            } else {
                run = 0; hasLetter = false; hasDigit = false
            }
        }
        return false
    }
}
