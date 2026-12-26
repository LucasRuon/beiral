import CryptoKit
import Foundation
@testable import Beiral

/// Temporary directory deleted at the end of the test. No test touches real user files.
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

/// Preferences suite name for a test: a path in the temporary directory. A normal domain name would leave a
/// plist in ~/Library/Preferences on every run.
func testSuiteName() -> String {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("beiral-tests-prefs", isDirectory: true)
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent(UUID().uuidString).path
}

/// History key kept only in memory: no test depends on the real Keychain.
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
