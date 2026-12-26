import Foundation
import Testing
@testable import Beiral

struct Phase41Tests {
    @Test func shelfHasItsOwnWidthInCells() {
        let tray = NookLayout.areaWidth(cells: 10, general: 640, headerFloor: 0, limit: 1700)
        #expect(tray == 10 * NookLayout.cell + NookLayout.margins)
        // About half the default Home width.
        let nook = NookLayout.notchWidth(for: NookLayout.defaults, limit: 1700)
        #expect(tray / nook > 0.45 && tray / nook < 0.55)
        #expect(NookLayout.areaWidth(cells: 20, general: 640, headerFloor: 0, limit: 800) == 800)
    }

    @Test func otherAreasUseGeneralWidth() {
        #expect(NookLayout.areaWidth(cells: nil, general: 900, headerFloor: 0, limit: 1700) == 900)
        #expect(NookLayout.areaWidth(cells: nil, general: 100, headerFloor: 0, limit: 1700) == NookLayout.minNotchWidth)
    }

    @Test func headerMenuPreventsExcessiveNarrowing() {
        #expect(NookLayout.headerFloor(side: 0, notch: 200) == 0)
        let floor = NookLayout.headerFloor(side: 230, notch: 200)
        #expect(floor == 728)
        #expect(NookLayout.areaWidth(cells: 10, general: 640, headerFloor: floor, limit: 1700) == floor)
    }

    @Test func hudAndLockWidenTheNarrowShelf() {
        // HUD (132) + lock + gear around a 200 pt cutout do not fit in 584.
        let floor = NookLayout.headerFloor(side: 132 + 8 + 36 + 28, notch: 200)
        #expect(floor > NookLayout.areaWidth(cells: 10, general: 640, headerFloor: 0, limit: 1700))
    }

    // Without `register(defaults:)`: the registration domain is process-wide and would leak into other tests.
    @Test func defaultsMatchTheOriginal() {
        #expect(Preferences.factory[Pref.openWorkspace] as? String == Workspace.nook.rawValue)
        #expect(Preferences.factory[Pref.displays] as? String == DisplayChoice.allScreens.rawValue)
        #expect(Preferences.factory[Tunable.trayWidth.key] as? Double == 10)
    }
}
