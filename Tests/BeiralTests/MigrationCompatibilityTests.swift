import CryptoKit
import Foundation
import Darwin
import Testing
@testable import Beiral

// Fixtures were written by a temporary test with the untouched 0.66 module before renaming.
@MainActor @Suite struct MigrationCompatibilityTests {
    private var fixtures: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures") }
    private func data(_ name: String) throws -> Data { try Data(contentsOf: fixtures.appendingPathComponent(name)) }

    private func source(_ path: String) throws -> String {
        let root = fixtures.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Sources/Beiral/\(path)"), encoding: .utf8)
    }

    @Test func sealedHistoryFrom066StillOpens() throws {
        let sealed = try data("history066.bin")
        let key = SymmetricKey(data: Data(0..<32))
        #expect(ClipSealer.open(sealed, key: key) == Data("Invented clipboard history from 0.66".utf8))
        #expect(!ClipSealer.isForeign(sealed, key: key))
    }

    @Test func preferencesNotesAndShelfFrom066StillLoad() throws {
        let domain = testSuiteName()
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let values = try #require(PropertyListSerialization.propertyList(from: data("preferences066.plist"), format: nil) as? [String: Any])
        defaults.setPersistentDomain(values, forName: domain)
        #expect(defaults.double(forKey: Pref.openDelay) == 0.5)
        #expect(defaults.string(forKey: "agentUsageMetric").flatMap(UsageMetric.init(rawValue:)) == .cost)
        // These two names are written inside private declarations of the app: read there that they are still the 0.66 ones.
        #expect(try source("Agents/AgentUsageViews.swift").contains(#"@AppStorage("agentUsageMetric")"#))
        #expect(try source("Widgets/NotesWidget.swift").contains(#"JSONStore.load("notes")"#))
        let notes = try #require(JSONStore.load("notes066", as: [Note].self, in: fixtures))
        #expect(notes.count == 1)
        #expect(notes.first?.id == UUID(uuidString: "3EB3E6F5-8472-49CF-AA09-C2E0A762B452"))
        #expect(notes.first?.rtf == nil)
        #expect(notes.first?.text == "Invented note")
        #expect(notes.first?.modified == Date(timeIntervalSince1970: 1700000000))
        #expect(notes.first?.color == "blue")
        let temp = TempDir()
        let shelf = temp.url.appendingPathComponent("Shelf")
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent("Shelf066"), to: shelf)
        // Git does not preserve extended attributes; restore the captured 0.66 value on the temporary copy.
        let item = shelf.appendingPathComponent("sample.txt")
        let origin = try data("origin066.bin")
        let status = origin.withUnsafeBytes { bytes in
            item.withUnsafeFileSystemRepresentation { path in
                setxattr(path!, "com.meunotch.tray.origin", bytes.baseAddress, bytes.count, 0, 0)
            }
        }
        #expect(status == 0)
        #expect(TrayOrigin.of(item) == .text)
        let store = TrayStore(directory: shelf)
        #expect(store.items.map(\.name) == ["sample.txt"])
        #expect(store.entries.first?.pinned == true)
        #expect(try String(contentsOf: shelf.appendingPathComponent("sample.txt"), encoding: .utf8) == "Invented shelf item")
    }

    @Test func hooksInstalledBy066StillReachTheApp() throws {
        let body = #"{"hook_event_name":"Stop","session_id":"fixture066","cwd":"/tmp/invented"}"#
        let wire = "POST /hook/claude HTTP/1.1\r\nHost: meunotch\r\nX-Meunotch-Tty: ttys013\r\nX-Meunotch-Pid: 4242\r\nX-Meunotch-Term: Apple_Terminal\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        let request = try #require(HookServer.parse(Data(wire.utf8)))
        let event = try #require(HookEvent(request))
        #expect(request.agent == "claude")
        #expect(request.terminal?.tty == "ttys013" && request.terminal?.pid == 4242)
        #expect(event.name == "Stop" && event.sessionId == "fixture066")
        let temp = TempDir()
        let script = temp.path("Beiral/agent-hook.sh")
        try HookInstaller.install(.claude, config: temp.path("settings.json"), script: script)
        let text = try String(contentsOfFile: script, encoding: .utf8)
        #expect(text.contains("http://meunotch/hook/"))
        #expect(text.contains("X-Meunotch-Tty:") && text.contains("X-Meunotch-Pid:"))
    }

    @Test func reinstallingOverOldHooksKeepsOnePerEvent() throws {
        for kind in AgentKind.allCases {
            let temp = TempDir()
            let config = temp.path("hooks.json")
            let bytes = try data("hook066-\(kind.rawValue).json")
            try bytes.write(to: URL(fileURLWithPath: config))
            let original = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            let key = kind == .antigravity ? "meunotch" : "hooks"
            let expected = try #require(original[key] as? [String: Any])
            #expect(!expected.isEmpty)
            let script = temp.path("Beiral/agent-hook.sh")
            try HookInstaller.install(kind, config: config, script: script)
            try HookInstaller.install(kind, config: config, script: script)
            let updated = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: config))) as? [String: Any])
            let events = try #require(updated[key] as? [String: Any])
            #expect(Set(events.keys) == Set(expected.keys))
            for event in expected.keys {
                let entries = try #require(events[event] as? [[String: Any]])
                #expect(entries.count == 1)
                if let nested = entries.first?["hooks"] as? [[String: Any]] {
                    #expect(nested.count == 1 && (nested.first?["command"] as? String)?.contains(script) == true)
                } else { #expect(((entries.first?["command"] ?? entries.first?["bash"]) as? String)?.contains(script) == true) }
            }
            try HookInstaller.uninstall(kind, config: config)
            if FileManager.default.fileExists(atPath: config) {
                let removed = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: config))) as? [String: Any])
                #expect((removed[key] as? [String: Any] ?? [:]).isEmpty)
            }
            #expect(!HookInstaller.isInstalled(kind, config: config))
        }
    }
}
