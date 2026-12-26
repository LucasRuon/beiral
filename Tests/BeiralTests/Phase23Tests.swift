import AppKit
import Testing
@testable import Beiral

@Suite struct Phase23Tests {
    /// Natural scrolling: fingers moving down produce positive `dy`.
    private func feed(_ r: inout SwipeRecognizer, _ dx: CGFloat, _ dy: CGFloat, inverted: Bool = true,
                      began: Bool = false, ended: Bool = false, momentum: Bool = false, at t: TimeInterval) -> Swipe? {
        r.feed(dx: dx, dy: dy, inverted: inverted, began: began, ended: ended, momentum: momentum, at: t)
    }

    @Test func gestureFiresOnceOnTheDominantAxis() {
        var r = SwipeRecognizer()
        #expect(feed(&r, 2, 20, began: true, at: 1) == nil)
        #expect(feed(&r, 2, 40, at: 1.01) == .down)
        #expect(feed(&r, 0, 90, at: 1.02) == nil)                    // same gesture
        #expect(feed(&r, 0, 90, momentum: true, at: 2) == nil)       // momentum
        #expect(feed(&r, -60, 5, began: true, at: 3) == .left)
        #expect(feed(&r, 60, 0, ended: true, at: 4) == .right)       // pause separates gestures
        #expect(feed(&r, 0, -60, at: 4.01) == .up)
    }

    @Test func disabledNaturalScrollingFollowsFingerDirection() {
        var r = SwipeRecognizer()
        #expect(feed(&r, 0, -60, inverted: false, began: true, at: 1) == .down)
        #expect(feed(&r, 60, 0, inverted: false, began: true, at: 2) == .left)
    }

    @Test func swipesPerformTheirAssignedActions() {
        var c = SwipeAction.Context(isOpen: false)
        #expect(SwipeAction.resolve(.down, c) == .open)
        #expect(SwipeAction.resolve(.up, c) == .dismiss)
        #expect(SwipeAction.resolve(.left, c) == .next)
        #expect(SwipeAction.resolve(.right, c) == .previous)
        c.invert = true
        #expect(SwipeAction.resolve(.left, c) == .previous)
        c.hasDismissed = true
        #expect(SwipeAction.resolve(.down, c) == .restore)
        c.isOpen = true
        #expect(SwipeAction.resolve(.up, c) == .close)
        #expect(SwipeAction.resolve(.down, c) == .restore)           // opened under the pointer before the swipe
        c.hasDismissed = false
        #expect(SwipeAction.resolve(.down, c) == nil)
        #expect(SwipeAction.resolve(.left, c) == nil)                // the player handles it
        c.isOpen = false; c.vertical = false; c.horizontal = false
        for s in [Swipe.up, .down, .left, .right] { #expect(SwipeAction.resolve(s, c) == nil) }
    }

    @Test func tabsAndCenterFitTheClosedNotch() {
        func z(_ x: CGFloat, _ y: CGFloat) -> ClosedZone {
            ClosedZone.at(CGPoint(x: x, y: y), midX: 500, top: 1000, notch: 200, strip: 32)
        }
        #expect(z(500, 990) == .center)
        #expect(z(380, 990) == .leading)
        #expect(z(620, 990) == .trailing)
        #expect(z(500, 950) == .card)
    }

    @Test func playerIsInTheForeground() {
        #expect(ClosedMusicService.isFront(source: "com.spotify.client", front: "com.spotify.client"))
        #expect(ClosedMusicService.isFront(source: "com.google.Chrome.helper", front: "com.google.Chrome"))
        #expect(ClosedMusicService.isFront(source: "com.apple.WebKit.GPU", front: "com.apple.Safari"))
        #expect(!ClosedMusicService.isFront(source: "com.apple.Music", front: "com.apple.Safari"))
        #expect(!ClosedMusicService.isFront(source: nil, front: "com.apple.Safari"))
    }

    /// Video progress only, which is independent of preferences: registering defaults here would leak into other tests.
    @Test @MainActor func activitiesCanBeDismissedAndRedisplayed() {
        let s = LiveActivityService.shared
        for a in s.all { s.remove(a.id) }
        func a(_ id: String, _ p: Int = 10) -> LiveActivity {
            LiveActivity(id: id, kind: .videoDownload, symbol: "timer", title: id, detail: "1", priority: p)
        }
        func ids() -> [String] { s.visible.map(\.id) }
        let approval = LiveActivity(id: "ap23", kind: .agentApproval, symbol: "", title: "", detail: "", priority: 90)
        #expect(!s.dismiss([approval]))                              // permission requests cannot be dismissed
        s.post(a("t23", 20))
        s.post(a("fila23", 1))
        #expect(s.dismiss([a("t23", 20)]))
        #expect(ids() == ["fila23"])                                 // items that were not visible remain
        var newer = a("t23", 20); newer.detail = "2"
        s.post(newer)                                                // progress does not bring it back
        #expect(ids() == ["fila23"])
        s.restoreDismissed()
        #expect(ids() == ["t23", "fila23"])
        s.dismiss(s.visible)
        s.post(a("t23", 20), duration: 60)                           // a temporary update brings it back
        #expect(ids() == ["t23"])
        s.dismiss(s.visible)
        s.remove("t23")
        s.post(a("t23", 20))                                         // finished and restarted
        #expect(ids() == ["t23"])
        for x in s.all { s.remove(x.id) }
    }

    @Test func defaultDelaysMatchTheOriginal() {
        #expect(Preferences.defaultOpenDelay == 0)
        #expect(Preferences.defaultCloseDelay == 0.18)
    }

    @Test @MainActor func movedScreenIsNotRecreated() throws {
        let screen = try #require(NSScreen.screens.first)
        #expect(NotchGeometry(screen: screen).sameShape(as: NotchGeometry(screen: screen)))
    }

    @Test @MainActor func lockIsReleasedOnClose() throws {
        let m = NotchModel(geometry: NotchGeometry(screen: try #require(NSScreen.screens.first)))
        m.open()
        m.isLocked = true
        m.close()
        #expect(!m.isLocked)
    }
}
