import Foundation

/// `Beiral --resolve-strings -AppleLanguages '(en)'`: prints what the built bundle resolves for every table key and
/// leaves before anything else starts. Used by `Tests/strings-tests.sh`.
enum LanguageProbe {
    static let flag = "--resolve-strings"
    static let tables = ["Localizable", "InfoPlist", "AppShortcuts", "ServicesMenu"]

    static func report(_ bundle: Bundle = .main) -> [String: Any] {
        var resolved: [String: [String: String]] = [:]
        for table in tables {
            // The Portuguese table lists every key; the value comes from whatever language macOS picked.
            guard let url = bundle.url(forResource: table, withExtension: "strings", subdirectory: nil,
                                       localization: "pt"),
                  let keys = NSDictionary(contentsOf: url)?.allKeys as? [String] else { continue }
            resolved[table] = Dictionary(uniqueKeysWithValues: keys.map {
                ($0, bundle.localizedString(forKey: $0, value: "\u{1}missing", table: table))
            })
        }
        return ["language": bundle.preferredLocalizations.first ?? "", "tables": resolved]
    }

    static func run() {
        let data = try? JSONSerialization.data(withJSONObject: report(), options: [.sortedKeys])
        FileHandle.standardOutput.write(data ?? Data())
    }
}
