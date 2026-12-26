import CryptoKit
import Foundation
@testable import Beiral

/// Pasta temporária apagada no fim do teste. Nenhum teste toca nos arquivos reais do usuário.
final class TempDir {
    let url: URL
    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("beiral-tests-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
    func path(_ name: String) -> String { url.appendingPathComponent(name).path }
    @discardableResult
    func write(_ name: String, _ text: String) -> URL {
        let f = url.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(text.utf8).write(to: f)
        return f
    }
}

/// Nome de preferências para um teste: um caminho na pasta temporária. Um nome de domínio comum deixaria um
/// plist em ~/Library/Preferences a cada execução.
func testSuiteName() -> String {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("beiral-tests-prefs", isDirectory: true)
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent(UUID().uuidString).path
}

/// Chave do histórico só na memória: nenhum teste depende das Chaves de verdade.
final class MemoryKeys: ClipKeyStore {
    var key: SymmetricKey?
    var readStatus: OSStatus?
    private(set) var added = 0
    func read() -> ClipKeyRead {
        if let readStatus { return .failed(readStatus) }
        return key.map { .found($0) } ?? .notFound
    }
    func add(_ new: SymmetricKey) -> OSStatus { key = new; added += 1; return errSecSuccess }
}
