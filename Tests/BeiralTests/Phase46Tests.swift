import Foundation
import Testing
@testable import Beiral

@Suite struct TrayBesideStyleTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: testSuiteName())! }

    @Test func previouslyEnabledUsersKeepThumbnails() {
        let d = defaults()
        d.set(true, forKey: Pref.trayBeside)
        Preferences.migrateTrayBeside(d)
        #expect(d.string(forKey: Pref.trayBesideStyle) == TrayBesideStyle.thumbnails.rawValue)
    }

    @Test func previouslyDisabledUsersReceiveTheCounterEvenWhenEnabledLater() {
        let d = defaults()
        Preferences.migrateTrayBeside(d)
        d.set(true, forKey: Pref.trayBeside)
        Preferences.migrateTrayBeside(d)
        #expect(d.object(forKey: Pref.trayBesideStyle) == nil)
        #expect(Preferences.factory[Pref.trayBesideStyle] as? String == TrayBesideStyle.count.rawValue)
    }

    @Test func savedChoiceDoesNotChange() {
        let d = defaults()
        d.set(true, forKey: Pref.trayBeside)
        d.set(TrayBesideStyle.count.rawValue, forKey: Pref.trayBesideStyle)
        Preferences.migrateTrayBeside(d)
        #expect(d.string(forKey: Pref.trayBesideStyle) == TrayBesideStyle.count.rawValue)
    }

    @Test func resetDoesNotRepeatMigration() {
        let d = defaults()
        Preferences.migrateTrayBeside(d)
        d.set(TrayBesideStyle.thumbnails.rawValue, forKey: Pref.trayBesideStyle)
        Preferences.resetAll(d)
        #expect(d.object(forKey: Pref.trayBesideStyle) == nil)
        #expect(d.bool(forKey: Pref.migratedTrayBeside))
    }
}
