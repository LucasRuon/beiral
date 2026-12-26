import CryptoKit
import Foundation
import Security

/// History encryption (256-bit AES-GCM). Each file starts with a marker and key identifier, distinguishing a
/// different key from a corrupted file.
enum ClipSealer {
    static let magic = Data("MNC1".utf8)
    private static let idLength = 8
    /// Encryption overhead: marker, key identifier, nonce, and authentication tag.
    static let overhead = 4 + idLength + 12 + 16

    /// Identifies the key without revealing it.
    static func keyID(_ key: SymmetricKey) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data("meunotch-historico".utf8), using: key).prefix(idLength))
    }

    static func seal(_ data: Data, key: SymmetricKey) -> Data? {
        guard let combined = try? AES.GCM.seal(data, using: key).combined else { return nil }
        return magic + keyID(key) + combined
    }

    /// This file was encrypted with a different key.
    static func isForeign(_ sealed: Data, key: SymmetricKey) -> Bool {
        sealed.starts(with: magic) && sealed.count >= magic.count + idLength
            && Data(sealed.dropFirst(magic.count).prefix(idLength)) != keyID(key)
    }

    /// `nil` if the file is not encrypted, the key differs, or the content was modified.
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

/// Where the history key is stored.
protocol ClipKeyStore {
    func read() -> ClipKeyRead
    func add(_ key: SymmetricKey) -> OSStatus
}

/// Key in the macOS Keychain. Only Beiral reads it without prompting (macOS recognizes its signature).
struct KeychainKeyStore: ClipKeyStore {
    static let service = "com.lucasruon.Beiral.historico"
    let account: String
    /// Key from the old app name: copied on first use without deleting the original.
    var service = KeychainKeyStore.service
    var legacyService: String? = Rename.oldKeychainService

    /// A test folder (`BEIRAL_DATA_DIR`) uses a separate key: never touches the real history key.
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
        // Denied at the Keychain prompt: treat as failure (nothing is overwritten), and retry on the next open.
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
