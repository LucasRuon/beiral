import CryptoKit
import Foundation
import Security

/// Cifra do histórico (AES-GCM de 256 bits), portada da Prancheta. Cada arquivo começa com a marca e com o
/// identificador da chave: dá para saber que a chave é outra sem confundir com arquivo estragado.
enum ClipSealer {
    static let magic = Data("MNC1".utf8)
    private static let idLength = 8
    /// O que a cifra acrescenta: marca, identificador da chave, nonce e selo.
    static let overhead = 4 + idLength + 12 + 16

    /// Identifica a chave sem revelá-la.
    static func keyID(_ key: SymmetricKey) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data("meunotch-historico".utf8), using: key).prefix(idLength))
    }

    static func seal(_ data: Data, key: SymmetricKey) -> Data? {
        guard let combined = try? AES.GCM.seal(data, using: key).combined else { return nil }
        return magic + keyID(key) + combined
    }

    /// A chave que fechou este arquivo é outra.
    static func isForeign(_ sealed: Data, key: SymmetricKey) -> Bool {
        sealed.starts(with: magic) && sealed.count >= magic.count + idLength
            && Data(sealed.dropFirst(magic.count).prefix(idLength)) != keyID(key)
    }

    /// `nil` quando não é um arquivo cifrado, a chave é outra ou o conteúdo foi alterado.
    static func open(_ sealed: Data, key: SymmetricKey) -> Data? {
        guard sealed.starts(with: magic), !isForeign(sealed, key: key),
              let box = try? AES.GCM.SealedBox(combined: Data(sealed.dropFirst(magic.count + idLength))) else { return nil }
        return try? AES.GCM.open(box, using: key)
    }
}

enum ClipKeyRead {
    case found(SymmetricKey)
    case notFound
    case failed(OSStatus)
}

/// Onde a chave do histórico mora.
protocol ClipKeyStore {
    func read() -> ClipKeyRead
    func add(_ key: SymmetricKey) -> OSStatus
}

/// A chave nas Chaves do macOS. Só o Beiral lê sem perguntar (o macOS o reconhece pela assinatura).
struct KeychainKeyStore: ClipKeyStore {
    static let service = "com.lucasruon.Beiral.historico"
    let account: String
    /// A chave do tempo do nome antigo: copiada no primeiro uso, sem apagar a original.
    var service = KeychainKeyStore.service
    var legacyService: String? = Rename.oldKeychainService

    /// Uma pasta de teste (`BEIRAL_DATA_DIR`) usa outra chave: nunca toca na do histórico de verdade.
    static func account(for environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        guard environment["BEIRAL_DEBUG"] != nil, let dir = environment["BEIRAL_DATA_DIR"] else { return "chave" }
        let digest = SHA256.hash(data: Data(URL(fileURLWithPath: dir).standardizedFileURL.path.utf8))
        return "chave-teste-" + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func read() -> ClipKeyRead {
        let own = readItem()
        guard case .notFound = own, let legacyService else { return own }
        var old = self
        old.service = legacyService
        old.legacyService = nil
        // Negada no aviso das Chaves: é falha (nada é sobrescrito), e a próxima abertura tenta de novo.
        let found = old.readItem()
        if case .found(let key) = found {
            let status = add(key)
            guard status == errSecSuccess else { return .failed(status) }
        }
        return found
    }

    private func readItem() -> ClipKeyRead {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, data.count == 32 else { return .failed(errSecDecode) }
            return .found(SymmetricKey(data: data))
        case errSecItemNotFound:
            return .notFound
        default:
            return .failed(status)
        }
    }

    func add(_ key: SymmetricKey) -> OSStatus {
        var q = query
        q[kSecAttrLabel as String] = String(localized: "Beiral: history key")
        q[kSecAttrDescription as String] = String(localized: "Encrypts the clipboard history. Without it, the saved history can’t be read.")
        q[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        return SecItemAdd(q as CFDictionary, nil)
    }

    func delete() { SecItemDelete(query as CFDictionary) }
}
