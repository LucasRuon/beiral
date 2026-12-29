import SwiftUI
import Testing
@testable import Beiral

@Suite struct NotchMotionTests {
    /// Going past the target and back makes the notch wobble under the content.
    @Test(arguments: [NotchMotion.open, NotchMotion.close, NotchMotion.area])
    func shapeStopsAtItsTarget(_ spring: Spring) {
        let path = stride(from: 0.0, through: 1.5, by: 1.0 / 120).map { spring.value(target: 1.0, time: $0) }
        // 1/500 of the way: one point in an area change of 500.
        #expect(path.allSatisfy { $0 <= 1.002 })
    }

    @Test(arguments: [NotchMotion.open, NotchMotion.close, NotchMotion.area])
    func shapeArrivesQuickly(_ spring: Spring) {
        #expect(spring.value(target: 1.0, time: 0.3) > 0.9)
        #expect(spring.value(target: 1.0, time: 0.6) > 0.99)
    }
}
