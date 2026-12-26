import Foundation
import Testing
@testable import Beiral

@Test func languageFollowsTheFirstSupportedPreference() {
    #expect(AppLanguage.system.resolve(["de-DE"]) == .english)
    #expect(AppLanguage.system.resolve(["pt-PT", "en"]) == .portuguese)
    #expect(AppLanguage.system.resolve(["fr-FR", "pt-BR"]) == .portuguese)
    #expect(AppLanguage.system.resolve(["en-US", "pt-BR"]) == .english)
}
