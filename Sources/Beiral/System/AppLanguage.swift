import Foundation

/// The interface language, English or Portuguese. macOS picks the tables from `AppleLanguages` in the app's own
/// domain or, without it, from the Mac's list.
enum AppLanguage: String, CaseIterable {
    case system, english = "en", portuguese = "pt-BR"

    /// The language on screen. Changing the choice only affects the next launch.
    static let current = running(localizations: Bundle.main.localizations, preferred: Bundle.main.preferredLocalizations)

    /// Without the app's tables (tests, tools) the interface is English, whatever the Mac speaks.
    static func running(localizations: [String], preferred: [String]) -> AppLanguage {
        guard localizations.contains("pt") else { return .english }
        return AppLanguage.system.resolve(preferred)
    }

    /// `.system` becomes the first supported language of the list, English when there is none.
    func resolve(_ preferences: [String]) -> AppLanguage {
        guard self == .system else { return self }
        let preferred = Bundle.preferredLocalizations(from: ["en", "pt"], forPreferences: preferences)
        return preferred.first == "pt" ? .portuguese : .english
    }

    /// Dates, lists and language names follow the interface, not the Mac's region.
    var locale: Locale { Locale(identifier: resolve(Locale.preferredLanguages) == .portuguese ? "pt_BR" : "en_US") }
}
