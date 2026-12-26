import Carbon.HIToolbox
import Foundation
import Testing
@testable import Beiral

@MainActor
struct Phase42Tests {
    @Test func musicAndCalendarFollowOriginalMenuOrder() {
        #expect(Array(Workspace.allCases.prefix(4)) == [.nook, .music, .calendar, .tray])
        #expect(Preferences.factory[Pref.musicArea] as? Bool == true)
        #expect(Preferences.factory[Pref.calendarArea] as? Bool == true)
    }

    @Test func disabledAreaDisappearsAndLosesItsShortcut() {
        let d = UserDefaults(suiteName: testSuiteName())!
        d.set(true, forKey: Pref.workspaceShortcuts)
        #expect(Workspace.music.isAvailable(d) && ShortcutAction.music.isEnabled(d))
        d.set(false, forKey: Pref.musicArea)
        d.set(false, forKey: Pref.calendarArea)
        #expect(!Workspace.music.isAvailable(d) && !Workspace.calendar.isAvailable(d))
        #expect(!ShortcutAction.music.isEnabled(d) && !ShortcutAction.calendar.isEnabled(d))
        #expect(ShortcutAction.tray.isEnabled(d))
    }

    @Test func legacyShortcutsRemainAndNewOnesRespectSavedBindings() {
        let d = UserDefaults(suiteName: testSuiteName())!
        let numbers: [ShortcutAction: Int] = [.nook: kVK_ANSI_1, .tray: kVK_ANSI_2, .widgets: kVK_ANSI_3, .music: kVK_ANSI_9, .calendar: kVK_ANSI_0]
        for (action, code) in numbers { #expect(action.current(d)?.code == code) }
        let all = ShortcutAction.allCases.map(\.standard)
        #expect(Set(all).count == all.count)
        // Users who already assigned ⌃⌘9 to the Shelf keep it; Music has no shortcut.
        d.set(ShortcutAction.music.standard.stored, forKey: ShortcutAction.tray.prefKey)
        // The app registers the default: simulated by writing the value, without `register(defaults:)`, which would leak.
        d.set(ShortcutAction.music.standard.stored, forKey: ShortcutAction.music.prefKey)
        #expect(ShortcutAction.tray.current(d) == ShortcutAction.music.standard)
        #expect(ShortcutAction.music.current(d) == nil)
    }

    @Test func musicUsesHalfWidthAndCalendarUsesGeneralWidth() {
        #expect(Workspace.music.widthCells == Tunable.trayWidth.standard)
        #expect(Workspace.calendar.widthCells == nil)
    }

    @Test func calendarWithItsOwnAreaDoesNotRepeatInWidgets() {
        let d = UserDefaults(suiteName: testSuiteName())!
        d.set(true, forKey: WidgetKind.calendar.prefKey)
        d.set([NookItem.media.rawValue], forKey: Pref.nookItems)
        let store = NookStore(defaults: d)
        #expect(!store.outside.contains(.calendar))
        d.set(false, forKey: Pref.calendarArea)
        #expect(store.outside.contains(.calendar))
    }
}
