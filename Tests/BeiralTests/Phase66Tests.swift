import Foundation
import Testing
@testable import Beiral

struct Phase66Tests {
    private func defaults(_ dir: TempDir) throws -> UserDefaults { try #require(UserDefaults(suiteName: dir.path("prefs"))) }

    @Test func chosenWidthOverridesTheRow() {
        let row = NookLayout.defaults
        let auto = NookLayout.notchWidth(for: row, limit: 1700)
        #expect(auto == NookLayout.width(of: row) + NookLayout.margins)
        // Widths smaller and larger than the row both take effect.
        #expect(NookLayout.notchWidth(for: row, limit: 1700, chosen: 800) == 800)
        #expect(NookLayout.notchWidth(for: row, limit: 1700, chosen: 1500) == 1500)
        #expect(NookLayout.notchWidth(for: row, limit: 1200, chosen: 1500) == 1200)
        // The header menu still determines the minimum width.
        #expect(NookLayout.notchWidth(for: row, limit: 1700, chosen: 700, headerFloor: 728) == 728)
    }

    @Test func homeIsAutomaticWithoutASavedChoice() throws {
        let dir = TempDir()
        let d = try defaults(dir)
        #expect(Tunable.nookWidth.chosen(d) == nil)
        #expect(Preferences.factory[Pref.nookWidth] == nil)
        d.set(5000.0, forKey: Pref.nookWidth)
        #expect(Tunable.nookWidth.chosen(d) == Tunable.nookWidth.range.upperBound)
        Preferences.resetAll(d)
        #expect(Tunable.nookWidth.chosen(d) == nil)
    }

    @Test func previewShowsTheAreaChangedByTheSetting() throws {
        let dir = TempDir()
        let d = try defaults(dir)
        #expect(NotchPreview.closed.workspace(current: .nook, isOpen: true, d) == nil)
        #expect(NotchPreview.area(.tray).workspace(current: .nook, isOpen: false, d) == .tray)
        #expect(NotchPreview.open.workspace(current: .calendar, isOpen: true, d) == .nook)
        #expect(NotchPreview.open.workspace(current: .agents, isOpen: true, d) == .agents)
        #expect(NotchPreview.generalWidth.workspace(current: .agents, isOpen: true, d) == .agents)
        for current in [Workspace.nook, .tray, .music] {
            #expect(NotchPreview.generalWidth.workspace(current: current, isOpen: true, d) == .capture)
        }
        for key in [Pref.captureModule, Pref.agents, Pref.messages] { d.set(false, forKey: key) }
        #expect(NotchPreview.generalWidth.workspace(current: .nook, isOpen: false, d) == .widgets)
    }

    @Test func settingsInTextBecomePageLinks() {
        let text = SettingsText.linked("Turn it on in Settings > Clipboard or Settings > Displays.")
        #expect(text.runs.compactMap(\.link).compactMap(SettingsText.page) == [.clipboard, .displays])
        #expect(SettingsText.linked("System Settings > Sound").runs.allSatisfy { $0.link == nil })
        #expect(SettingsText.page(URL(string: "https://x.com")!) == nil)
    }

    @Test func rowShrinksInsteadOfClipping() {
        let row = NookLayout.defaults
        let full = NookLayout.width(of: row)
        #expect(NookLayout.scale(for: row, available: full) == 1)
        #expect(NookLayout.scale(for: row, available: full + 200) == 1)
        #expect(abs(NookLayout.scale(for: row, available: full * 0.7) - 0.7) < 0.001)
        // At or above the minimum width accepted by the control, nothing scrolls or overflows.
        for items in [row, row + [.calendar, .notes], NookItem.allCases] {
            let space = NookLayout.notchWidth(for: items, limit: 5000, chosen: 640) - NookLayout.margins
            #expect(!NookLayout.scrolls(items, available: space))
            #expect(NookLayout.width(of: items) * NookLayout.scale(for: items, available: space) <= space + 0.5)
        }
        // The screen is too small for the row: scrolling is enabled.
        #expect(NookLayout.scrolls(NookItem.allCases, available: 1000))
    }

    @Test func homeControlOffersOnlyWhatFits() {
        let bounds = Tunable.nookWidth.range
        let row = NookLayout.defaults
        let wide = NookLayout.sliderRange(for: row, limit: 1455, bounds: bounds)
        #expect(wide == Double(NookLayout.minWidth(for: row))...1455)
        // Row wider than the screen: nothing exceeds the limit, and only one width is available.
        #expect(NookLayout.sliderRange(for: NookItem.allCases, limit: 1000, bounds: bounds) == 1000...1000)
        #expect(NookLayout.sliderRange(for: row, limit: 500, bounds: bounds) == 640...640)
        // Non-step-aligned endpoints are reachable; intermediate values move in steps of 10.
        let range = 826.0...1455.0
        #expect(NookLayout.snap(826, to: 10, in: range) == 826)
        #expect(NookLayout.snap(1455, to: 10, in: range) == 1455)
        #expect(NookLayout.snap(1452, to: 10, in: range) == 1455)
        #expect(NookLayout.snap(1003, to: 10, in: range) == 1000)
        // Range shorter than half a step: both endpoints remain reachable.
        #expect(NookLayout.snap(640, to: 10, in: 640...644) == 640)
        #expect(NookLayout.snap(641, to: 10, in: 640...644) == 640)
        #expect(NookLayout.snap(643, to: 10, in: 640...644) == 644)
        #expect(NookLayout.snap(644, to: 10, in: 640...644) == 644)
    }

    @Test func ghosttySessionIsRecognized() throws {
        let ref = try #require(TerminalRef(headers: ["x-meunotch-tty": "ttys008", "x-meunotch-pid": "42",
                                                     "x-meunotch-term": "ghostty"]))
        #expect(ref.host == .ghostty)
        let bare = try #require(TerminalRef(headers: ["x-meunotch-tty": "ttys013", "x-meunotch-pid": "42", "x-meunotch-term": ""]))
        #expect(bare.host == .ghostty)
    }

    @Test @MainActor func agentAreaGrowsWithTheQuestion() {
        let base = NotchGeometry.openHeight
        #expect(NotchModel.agentsHeight(overflow: 0, limit: 900) == base)
        #expect(NotchModel.agentsHeight(overflow: 60, limit: 900) == base + 60)
        #expect(NotchModel.agentsHeight(overflow: 900, limit: 900) == 440)
        #expect(NotchModel.agentsHeight(overflow: 900, limit: 100) == base)
    }

    @Test func closedNotchSidesArePositioned() {
        #expect(ActivityLayout.inlineSide(for: .recording) >= Tunable.closedInlineSide.standard)
        #expect(ActivityLayout.inlineSide(for: .battery) == ActivityLayout.inlineWing)
        #expect(NotchPreview.closedSides.workspace(current: .nook, isOpen: true) == nil)
        #expect(Set(Tunable.all.map(\.key)).isSuperset(of: ["closedInlineSide", "closedCompactExtra"]))
    }
}
