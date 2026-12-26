import AppKit
import Testing
@testable import Beiral

struct Phase49Tests {
    @Test func scaleFactorAppliesOnlyToTheInternalScreenAndStaysBetween75And125() {
        let k = NotchGeometry.displayScale
        #expect(abs(k(1800, 1512, true) - 1.1905) < 0.001)
        #expect(k(1512, 1512, true) == 1)
        #expect(k(1800, 1512, false) == 1)
        #expect(k(3024, 1512, true) == 1.25)
        #expect(k(1024, 1512, true) == 0.75)
        #expect(k(1800, nil, true) == 1)
        #expect(k(1800, 0, true) == 1)
    }

    @Test func screenRectangleIncludesSizeAndPadding() {
        let screen = NSRect(x: 0, y: 0, width: 1800, height: 1169)
        let r = NotchGeometry.rect(for: CGSize(width: 400, height: 200), screen: screen, topGap: 6, scale: 1.25)
        #expect(r == NSRect(x: 650, y: 1169 - 7.5 - 250, width: 500, height: 250))
    }

    private func height(_ content: CGFloat, base: CGFloat = 232, limit: CGFloat = 900) -> CGFloat {
        CalendarLayout.areaHeight(content: content, header: 32, margin: 12, base: base, limit: limit)
    }

    @Test func calendarGrowsWithTheList() {
        // With no events (or few), uses the original height.
        #expect(height(0) == CalendarLayout.minHeight)
        #expect(height(80) == CalendarLayout.minHeight)
        // 7 rows of 36 with 4 spacing exceed the month height: the notch grows.
        #expect(height(276) == 354)
        #expect(height(2000) == CalendarLayout.maxHeight)
        // A short screen limits growth without going below the minimum.
        #expect(height(2000, limit: 360) == 360)
        #expect(height(2000, limit: 200) == CalendarLayout.minHeight)
        // Users who chose a taller height in Settings keep it.
        #expect(height(0, base: 320) == 320)
    }

    @Test func entireMonthFitsAtMinimumHeight() {
        // Notch header (32) + 6 above + margin 12 + 4 below.
        #expect(CalendarLayout.monthHeight + 32 + 22 <= CalendarLayout.minHeight)
    }

    @Test @MainActor func optionIsEnabledByDefault() {
        #expect(Preferences.factory[Pref.matchResolution] as? Bool == true)
    }
}
