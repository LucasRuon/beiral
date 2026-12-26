import Foundation
import Testing
@testable import Beiral

@Suite struct TourTests {
    @Test func fourteenPagesHaveTitlesAndText() {
        #expect(TourPage.allCases.count == 15)
        #expect(Set(TourPage.allCases.map(\.title)).count == 15)
        for page in TourPage.allCases {
            #expect(!page.title.isEmpty && !page.text.isEmpty)
            #expect(page.loop > 0)
        }
    }

    @Test func navigationStaysWithinBounds() {
        #expect(TourPage.welcome.moved(by: -1) == .welcome)
        #expect(TourPage.welcome.moved(by: 1) == .modules)
        #expect(TourPage.ready.moved(by: 1) == .ready)
        #expect(TourPage.welcome.isFirst && TourPage.ready.isLast)
    }

    @Test func animationDependsOnlyOnTime() {
        #expect(TourTime.ease(0, from: 1, to: 2) == 0)
        #expect(TourTime.ease(1.5, from: 1, to: 2) == 0.5)
        #expect(TourTime.ease(9, from: 1, to: 2) == 1)
        #expect(TourTime.ease(1, from: 1, to: 1) == 1)
        #expect(TourTime.instant(elapsed: 9, loop: 4, still: false) == 1)
        #expect(TourTime.instant(elapsed: -3, loop: 4, still: false) == 0)
        // With "Reduce Motion", the frame does not depend on the clock.
        #expect(TourTime.instant(elapsed: 1, loop: 10, still: true) == TourTime.instant(elapsed: 8, loop: 10, still: true))
    }
}
