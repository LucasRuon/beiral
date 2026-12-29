import AppKit
import Testing
@testable import Beiral

/// The mouse shortcut in `handleMouse` must never cut off part of the closed notch.
struct ClosedDepthTests {
    let notch = CGSize(width: 200, height: 32)

    @Test func coversEveryClosedShape() {
        let depth = NotchWindowController.closedDepth(notchHeight: notch.height)
        for style in [HUDStyle.inline, .classic] {
            #expect(HUDLayout.size(notch: notch, style: style, labels: true).height + ActivityLayout.peekHeight <= depth)
        }
        for extra in [ActivityLayout.cardExtraHeight + 8, ActivityLayout.approvalExtraHeight] {
            #expect(notch.height + extra + ActivityLayout.peekHeight <= depth)
        }
    }

    @Test func awayOnlyBelowOrBesideTheNotch() {
        let window = NSRect(x: 0, y: 400, width: 1440, height: 500)
        func away(_ x: CGFloat, _ y: CGFloat) -> Bool {
            NotchWindowController.isAway(NSPoint(x: x, y: y), window: window, screenTop: 900, depth: 160)
        }
        #expect(!away(720, 900))
        #expect(!away(720, 740))
        #expect(away(720, 739))
        #expect(away(720, 901))
        #expect(away(-1, 890))
        #expect(away(1441, 890))
    }
}
