import CryptoKit
import Foundation

/// History on disk: a user-only folder (0700), with the index and each image in 0600 files, all encrypted with the
/// key stored in Keychain.
final class ClipArchive {
    /// Why saved history could not be opened. None of these cases overwrites or deletes anything.
    enum Problem: Error, Equatable {
        case keyMissing
        case keyWrong
        case keyUnavailable(OSStatus)
        case writeFailed

        var canStartOver: Bool { self == .keyMissing || self == .keyWrong }

        var message: String {
            switch self {
            case .keyMissing: String(localized: "The key for the saved history isn’t in the Keychain.")
            case .keyWrong: String(localized: "The key in the Keychain isn’t the one that protected the saved history.")
            case .keyUnavailable(let status): String(localized: "macOS didn’t release the history key (error \(status)).")
            case .writeFailed: String(localized: "The encrypted history couldn’t be written. The old one was kept.")
            }
        }
    }

    let dir: URL
    private let keys: ClipKeyStore
    private var key: SymmetricKey?
    private var index: URL { dir.appendingPathComponent("historico.cifrado") }
    private var backup: URL { dir.appendingPathComponent("historico.corrompido.cifrado") }
    private var images: URL { dir.appendingPathComponent("imagens-cifradas", isDirectory: true) }
    // Legacy plaintext format: exists only until migration.
    private var plainIndex: URL { dir.appendingPathComponent("historico.json") }
    private var plainBackup: URL { dir.appendingPathComponent("historico.corrompido.json") }
    private var plainImages: URL { dir.appendingPathComponent("imagens", isDirectory: true) }

    init(dir: URL, keys: ClipKeyStore) {
        self.dir = dir
        self.keys = keys
    }

    static var standard: ClipArchive {
        ClipArchive(dir: JSONStore.directory.appendingPathComponent("Clipboard", isDirectory: true),
                    keys: KeychainKeyStore(account: KeychainKeyStore.account()))
    }

    var isOpen: Bool { key != nil }

    /// Gets the key (creating one only if nothing is encrypted), converts any remaining plaintext, and returns saved
    /// history.
    func open() throws(Problem) -> ClipLibrary {
        key = nil
        let fm = FileManager.default
        let sealedImages = files(in: images)
        let hasSealed = fm.fileExists(atPath: index.path) || fm.fileExists(atPath: backup.path) || !sealedImages.isEmpty
        let found: SymmetricKey
        switch keys.read() {
        case .found(let k): found = k
        case .notFound:
            guard !hasSealed else { throw .keyMissing }
            found = SymmetricKey(size: .bits256)
            let status = keys.add(found)
            guard status == errSecSuccess else { throw .keyUnavailable(status) }
        case .failed(let status): throw .keyUnavailable(status)
        }
        let samples = [index, backup] + sealedImages.prefix(1).map { images.appendingPathComponent($0) }
        if samples.contains(where: { (try? Data(contentsOf: $0)).map { ClipSealer.isForeign($0, key: found) } ?? false }) {
            throw .keyWrong
        }
        var library = ClipLibrary()
        if let data = try? Data(contentsOf: index) {
            if let saved = decode(ClipSealer.open(data, key: found)) {
                library = saved
            } else {
                // Corrupted: keeps a copy before the next save overwrites it.
                try? fm.removeItem(at: backup)
                try? fm.copyItem(at: index, to: backup)
                NSLog("Beiral: the encrypted history couldn’t be read; copy at %@", backup.lastPathComponent)
            }
        } else if fm.fileExists(atPath: index.path) {
            throw .writeFailed
        }
        key = found
        do { return try migrate(into: library) }
        catch { key = nil; throw error }
    }

    /// Merges plaintext history into encrypted history. Deletes the old copy only after rereading and verifying the new
    /// one.
    private func migrate(into current: ClipLibrary) throws(Problem) -> ClipLibrary {
        let fm = FileManager.default
        guard [plainIndex, plainBackup, plainImages].contains(where: { fm.fileExists(atPath: $0.path) }) else { return current }
        var library = current
        for name in files(in: plainImages) where !name.hasSuffix(".tmp") {
            guard let data = try? Data(contentsOf: plainImages.appendingPathComponent(name)),
                  saveImage(data, as: name), image(name) == data else { throw .writeFailed }
        }
        if fm.fileExists(atPath: plainIndex.path) {
            guard let raw = try? Data(contentsOf: plainIndex) else { throw .writeFailed }
            if var old = decode(raw) {
                old.maskSensitive()
                if library == ClipLibrary() {
                    library = old
                } else {
                    for b in old.pinboards where !library.pinboards.contains(where: { $0.id == b.id }) { library.pinboards.append(b) }
                    for item in old.items.reversed() { library.insert(item) }
                }
                guard save(library), let sealed = try? Data(contentsOf: index),
                      decode(ClipSealer.open(sealed, key: key!)) == library else { throw .writeFailed }
            } else {
                // An index that cannot be decoded still contains copied content: encrypt it byte for byte.
                try keepSealed(raw, as: "historico.ilegivel.cifrado")
            }
        }
        if let raw = try? Data(contentsOf: plainBackup) { try keepSealed(raw, as: "historico.antigo.cifrado") }
        for url in [plainIndex, plainBackup, plainImages, plainIndex.appendingPathExtension("tmp")] { try? fm.removeItem(at: url) }
        return library
    }

    private func keepSealed(_ raw: Data, as name: String) throws(Problem) {
        let file = dir.appendingPathComponent(name)
        guard let key, let sealed = ClipSealer.seal(raw, key: key), write(sealed, to: file),
              (try? Data(contentsOf: file)).flatMap({ ClipSealer.open($0, key: key) }) == raw else { throw .writeFailed }
    }

    private func decode(_ data: Data?) -> ClipLibrary? {
        data.flatMap { try? JSONDecoder().decode(ClipLibrary.self, from: $0) }
    }

    private func files(in folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    @discardableResult
    func save(_ library: ClipLibrary) -> Bool {
        guard let key, let data = try? JSONEncoder().encode(library), let sealed = ClipSealer.seal(data, key: key) else { return false }
        return write(sealed, to: index)
    }

    @discardableResult
    func saveImage(_ data: Data, as name: String) -> Bool {
        guard let key, let sealed = ClipSealer.seal(data, key: key) else { return false }
        return write(sealed, to: images.appendingPathComponent(name))
    }

    /// Reads and decrypts attachments off the main thread.
    func reader() -> @Sendable (String) -> Data? {
        let folder = images, key = key
        return { name in
            guard let key, let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
            return ClipSealer.open(data, key: key)
        }
    }

    func image(_ name: String) -> Data? {
        guard let key, let data = try? Data(contentsOf: images.appendingPathComponent(name)) else { return nil }
        return ClipSealer.open(data, key: key)
    }

    /// Stored size, without reading or decrypting the content.
    func imageSize(_ name: String) -> Int? {
        let path = images.appendingPathComponent(name).path
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int else { return nil }
        return max(size - ClipSealer.overhead, 0)
    }

    /// Unreadable indexes, kept encrypted.
    private var keptIndexes: [URL] {
        [backup, dir.appendingPathComponent("historico.ilegivel.cifrado"), dir.appendingPathComponent("historico.antigo.cifrado")]
    }

    /// Deletes images no item uses. Keeps all images if an unreadable index is retained: they may belong to it.
    func sweep(keeping names: Set<String>) {
        guard isOpen, !keptIndexes.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return }
        for name in files(in: images) where !names.contains(name) {
            try? FileManager.default.removeItem(at: images.appendingPathComponent(name))
        }
    }

    /// Retained copies of unreadable indexes also contain copied content.
    func removeBackups() {
        guard isOpen else { return }
        for url in keptIndexes { try? FileManager.default.removeItem(at: url) }
    }

    func destroy() {
        key = nil
        try? FileManager.default.removeItem(at: dir)
    }

    /// Moves the entire folder to the Trash when history cannot be opened.
    func setAside(trash: (URL) throws -> Void) -> Bool {
        key = nil
        guard FileManager.default.fileExists(atPath: dir.path) else { return true }
        return (try? trash(dir)) != nil
    }

    /// Moves unreadable encrypted history to the Trash (the key may reappear) to start fresh.
    func discardSealed(trash: (URL) throws -> Void) -> Bool {
        key = nil
        for url in [index, backup, images] where FileManager.default.fileExists(atPath: url.path) {
            do { try trash(url) } catch { return false }
        }
        return true
    }

    /// Created with 0600 permissions: other users can never read the content.
    private func write(_ data: Data, to file: URL) -> Bool {
        let fm = FileManager.default
        for folder in [dir, file.deletingLastPathComponent()] {
            guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return false }
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }
        // Copied content is excluded from Time Machine.
        var folder = dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        let tmp = file.appendingPathExtension("tmp")
        try? fm.removeItem(at: tmp)
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return false }
        if rename(tmp.path, file.path) == 0 { return true }
        try? fm.removeItem(at: tmp)
        return false
    }
}
