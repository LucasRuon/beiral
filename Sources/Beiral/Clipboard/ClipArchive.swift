import CryptoKit
import Foundation

/// O histórico em disco: uma pasta só do usuário (0700), com o índice e cada imagem em arquivos 0600, todos
/// cifrados com a chave guardada nas Chaves.
final class ClipArchive {
    /// Por que o histórico salvo não pôde ser aberto. Em nenhum destes casos algo é sobrescrito ou apagado.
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
    // Formato anterior, em claro: só existe até a migração.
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

    /// Pega a chave (cria uma só quando não há nada cifrado), converte o que ainda estiver em claro e devolve o
    /// histórico salvo.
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
                // Estragado: guarda uma cópia antes que o próximo save escreva por cima.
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

    /// Junta o histórico em claro ao cifrado. O antigo só é apagado depois de o novo ser relido e conferido.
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
                // Índice que não decodifica ainda tem o que foi copiado: vai cifrado, byte a byte.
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

    /// Lê e decifra anexos fora da thread principal.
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

    /// O tamanho do que foi guardado, sem ler nem decifrar.
    func imageSize(_ name: String) -> Int? {
        let path = images.appendingPathComponent(name).path
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int else { return nil }
        return max(size - ClipSealer.overhead, 0)
    }

    /// Índices que não puderam ser lidos, guardados cifrados.
    private var keptIndexes: [URL] {
        [backup, dir.appendingPathComponent("historico.ilegivel.cifrado"), dir.appendingPathComponent("historico.antigo.cifrado")]
    }

    /// Apaga as imagens que nenhum item usa mais. Com um índice ilegível guardado, nenhuma: podem ser as dele.
    func sweep(keeping names: Set<String>) {
        guard isOpen, !keptIndexes.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return }
        for name in files(in: images) where !names.contains(name) {
            try? FileManager.default.removeItem(at: images.appendingPathComponent(name))
        }
    }

    /// As cópias guardadas de índices que não puderam ser lidos também têm o que foi copiado.
    func removeBackups() {
        guard isOpen else { return }
        for url in keptIndexes { try? FileManager.default.removeItem(at: url) }
    }

    func destroy() {
        key = nil
        try? FileManager.default.removeItem(at: dir)
    }

    /// A pasta inteira para a Lixeira: é o que se faz com um histórico que não abriu.
    func setAside(trash: (URL) throws -> Void) -> Bool {
        key = nil
        guard FileManager.default.fileExists(atPath: dir.path) else { return true }
        return (try? trash(dir)) != nil
    }

    /// Manda o cifrado que não abre para a Lixeira (a chave pode reaparecer), para começar outro.
    func discardSealed(trash: (URL) throws -> Void) -> Bool {
        key = nil
        for url in [index, backup, images] where FileManager.default.fileExists(atPath: url.path) {
            do { try trash(url) } catch { return false }
        }
        return true
    }

    /// Nasce com 0600: em nenhum instante o conteúdo fica legível por outros.
    private func write(_ data: Data, to file: URL) -> Bool {
        let fm = FileManager.default
        for folder in [dir, file.deletingLastPathComponent()] {
            guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return false }
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }
        // O que se copiou não vai para o Time Machine.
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
