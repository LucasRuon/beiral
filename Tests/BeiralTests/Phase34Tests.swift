import Carbon.HIToolbox
import Foundation
import Testing
@testable import Beiral

@Suite struct Phase34Tests {
    private func defaults(_ dir: TempDir) throws -> (UserDefaults, String) {
        let name = dir.path("prefs")
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    @Test func existingUsersSeeNoChanges() throws {
        let dir = TempDir()
        let (d, _) = try defaults(dir)
        d.set(false, forKey: Pref.hideInFullscreen)
        Preferences.migrateAppearance(d, existing: true)
        #expect(d.string(forKey: Pref.menuStyle) == MenuStyle.notch.rawValue)
        #expect(d.string(forKey: Pref.emptyNotch) == EmptyNotch.full.rawValue)
        #expect(d.string(forKey: Pref.fullscreenMode) == FullscreenMode.all.rawValue)
        #expect(d.object(forKey: Pref.roundButtons) as? Bool == false)
    }

    @Test func newUsersReceiveOriginalDefaults() throws {
        let dir = TempDir()
        let (d, _) = try defaults(dir)
        Preferences.migrateAppearance(d, existing: false)
        #expect(d.object(forKey: Pref.menuStyle) == nil)
        // A second launch, with data already present, does not change the selection.
        Preferences.migrateAppearance(d, existing: true)
        #expect(d.object(forKey: Pref.menuStyle) == nil)
        #expect(Preferences.factory[Pref.menuStyle] as? String == MenuStyle.compact.rawValue)
        #expect(Preferences.factory[Pref.fullscreenMode] as? String == FullscreenMode.notch.rawValue)
        #expect(Preferences.factory[Tunable.handleWidth.key] as? Double == 184)
        #expect(Preferences.factory[Tunable.handleHeight.key] as? Double == 8)
        #expect(Preferences.factory[Tunable.contentMargin.key] as? Double == 12)
    }

    @Test func fullscreenVisibilityFollowsTheMode() {
        #expect(!FullscreenMode.all.hides(screenHasNotch: false))
        #expect(!FullscreenMode.notch.hides(screenHasNotch: true))
        #expect(FullscreenMode.notch.hides(screenHasNotch: false))
        #expect(FullscreenMode.never.hides(screenHasNotch: true))
    }

    @Test func outOfRangeValueIsClamped() throws {
        let dir = TempDir()
        let (d, _) = try defaults(dir)
        #expect(Tunable.openHeight.value(d) == 232)
        d.set(9000.0, forKey: Tunable.openHeight.key)
        #expect(Tunable.openHeight.value(d) == 340)
        d.set(-9000.0, forKey: Tunable.openHeight.key)
        #expect(Tunable.openHeight.value(d) == 220)
        #expect(NotchGeometry.corrected(CGSize(width: 200, height: 38), width: -10, height: 4) == CGSize(width: 190, height: 42))
    }

    @Test @MainActor func openNotchHasAMinimumWidth() {
        #expect(NookLayout.notchWidth(for: [], limit: 1400, minimum: 900) == 900)
        #expect(NookLayout.notchWidth(for: [], limit: 800, minimum: 900) == 800)
        #expect(NookLayout.notchWidth(for: [], limit: 1400, minimum: 100) == NookLayout.minNotchWidth)
    }

    @Test func glassAlwaysHasABackground() {
        #expect(NotchGlass.tint(level: 0) == 1)
        #expect(abs(NotchGlass.tint(level: 0.65) - 0.35) < 0.0001)
        #expect(NotchGlass.tint(level: 1) == 0.08)
    }

    @Test func recorderRejectsSystemAndOtherActionShortcuts() {
        let others = ShortcutAction.allCases.reduce(into: [ShortcutAction: KeyShortcut]()) { $0[$1] = $1.standard }
        let system: Set<KeyShortcut> = [KeyShortcut(code: kVK_Space, modifiers: cmdKey | optionKey)]
        func problem(_ code: Int, _ mods: Int, _ action: ShortcutAction = .nook) -> KeyShortcut.Problem? {
            KeyShortcut(code: code, modifiers: mods).problem(for: action, others: others, system: system)
        }
        #expect(problem(kVK_ANSI_K, 0) == .needsModifier)
        #expect(problem(kVK_ANSI_K, optionKey | shiftKey) == .needsModifier)
        #expect(problem(kVK_ANSI_C, cmdKey) == .apps)
        #expect(problem(kVK_ANSI_Q, controlKey | cmdKey) == .system)
        #expect(problem(kVK_Space, cmdKey | optionKey) == .system)
        #expect(problem(kVK_ANSI_2, controlKey | cmdKey) == .taken(.tray))
        #expect(problem(kVK_ANSI_1, controlKey | cmdKey) == nil)      // itself
        #expect(problem(kVK_ANSI_K, controlKey | optionKey) == nil)
        #expect(problem(kVK_F6, 0) == nil)
    }

    @Test func savedShortcutIsRestoredAndMissingShortcutStaysAbsent() throws {
        let dir = TempDir()
        let (d, _) = try defaults(dir)
        #expect(ShortcutAction.pocket.current(d) == ShortcutAction.pocket.standard)
        let keys = KeyShortcut(code: kVK_ANSI_P, modifiers: controlKey | shiftKey)
        d.set(keys.stored, forKey: ShortcutAction.pocket.prefKey)
        #expect(ShortcutAction.pocket.current(d) == keys)
        d.set("", forKey: ShortcutAction.pocket.prefKey)
        #expect(ShortcutAction.pocket.current(d) == nil)
        #expect(ShortcutAction.all(d)[.pocket] == nil)
        #expect(KeyShortcut(code: kVK_Space, modifiers: controlKey | optionKey | shiftKey | cmdKey).label == "⌃⌥⇧⌘Space")
    }

    @Test func searchIgnoresAccentsAndMatchesWords() {
        #expect(SettingsIndex.search("").count == SettingsPage.allCases.count)
        #expect(SettingsIndex.search("level GLASS").map(\.page) == [.appearance])
        #expect(SettingsIndex.search("clipboard").contains { $0.page == .shortcuts })
        #expect(SettingsIndex.search("handle").map(\.page) == [.displays])
        #expect(SettingsIndex.search("xyzzy").isEmpty)
    }

    @Test func settingsSearchIgnoresAccentsInPortuguese() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/pt.lproj/Localizable.strings")
        let table = try #require(NSDictionary(contentsOf: file) as? [String: String])
        func pages(_ query: String) -> [SettingsPage] { SettingsIndex.search(query, table: table).map(\.page) }
        #expect(pages("nivel VIDRO") == [.appearance])
        #expect(pages("area de transferencia").contains(.shortcuts))
        #expect(pages("alça") == [.displays])
        #expect(pages("xyzzy").isEmpty)
    }

    @Test func resetPreservesDataAndPrivacy() throws {
        let dir = TempDir()
        let (d, name) = try defaults(dir)
        d.set("glass", forKey: Pref.style)
        d.set(300.0, forKey: Tunable.openHeight.key)
        d.set(["pulse"], forKey: Pref.nookItems)
        d.set(true, forKey: Pref.clipboardPersist)
        d.set(0, forKey: Pref.clipboardLimit)
        d.set(false, forKey: Pref.messages)
        d.set(true, forKey: Pref.migratedAppearance)
        d.set(false, forKey: Pref.agentApprovals)
        d.set(false, forKey: Pref.trayVideoDownload)
        d.set("roteiro", forKey: "prompterScript")
        Preferences.resetAll(d)
        let left = Set((d.persistentDomain(forName: name) ?? [:]).keys)
        #expect(left == [Pref.clipboardPersist, Pref.clipboardLimit, Pref.messages, Pref.migratedAppearance, "prompterScript",
                         Pref.agentApprovals, Pref.trayVideoDownload])
    }
}
