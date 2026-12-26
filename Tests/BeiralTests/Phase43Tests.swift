import Foundation
import Testing
@testable import Beiral

@Suite struct NookEditingLayoutTests {
    private let row: [NookItem] = [.media, .calendar, .todos]

    @Test func previewMovesTheDraggedWidgetToWhereItWouldLand() {
        #expect(NookLayout.preview(row, drag: nil) == row)
        #expect(NookLayout.preview(row, drag: NookDrag(item: .todos, fromRow: true, index: 0)) == [.todos, .media, .calendar])
        // Outside the notch: the row closes the gap.
        #expect(NookLayout.preview(row, drag: NookDrag(item: .calendar, fromRow: true)) == [.media, .todos])
        #expect(NookLayout.preview(row, drag: NookDrag(item: .pulse, fromRow: false, index: 1)) == [.media, .pulse, .calendar, .todos])
        #expect(NookLayout.preview(row, drag: NookDrag(item: .pulse, fromRow: false, index: 9)) == row + [.pulse])
        #expect(NookLayout.preview(row, drag: NookDrag(item: .pulse, fromRow: false)) == row)
    }

    @Test func draggingACardAlreadyInUseOutsideTheNotchLeavesTheRowAlone() {
        let outside = NookDrag(item: .calendar, fromRow: false)
        #expect(NookLayout.preview(row, drag: outside) == row)
        #expect(!outside.isPlaceholder(.calendar))
        #expect(NookDrag(item: .calendar, fromRow: false, index: 0).isPlaceholder(.calendar))
        #expect(NookDrag(item: .calendar, fromRow: true).isPlaceholder(.calendar))
        #expect(!NookDrag(item: .calendar, fromRow: true).isPlaceholder(.todos))
    }

    @Test func insertionFollowsTheCursor() {
        let mids: [CGFloat] = [100, 300, 500]
        #expect(NookLayout.insertIndex(midXs: mids, x: 0) == 0)
        #expect(NookLayout.insertIndex(midXs: mids, x: 301) == 2)
        #expect(NookLayout.insertIndex(midXs: mids, x: 900) == 3)
        #expect(NookLayout.insertIndex(midXs: [], x: 10) == 0)
    }

    @Test func dropZoneIsTheNotchWithSomeSlack() {
        let notch = CGRect(x: 300, y: 0, width: 800, height: 200)
        #expect(NookLayout.isDropZone(CGPoint(x: 700, y: 100), notch: notch))
        #expect(NookLayout.isDropZone(CGPoint(x: 270, y: 225), notch: notch))
        #expect(!NookLayout.isDropZone(CGPoint(x: 700, y: 260), notch: notch))
        #expect(!NookLayout.isDropZone(CGPoint(x: 200, y: 100), notch: notch))
        #expect(!NookLayout.isDropZone(.zero, notch: .zero))
    }

    @Test func galleryShowsEveryWidgetOnce() async {
        let order = await NookGallery.order
        #expect(order.count == NookItem.allCases.count)
        #expect(Set(order) == Set(NookItem.allCases))
    }
}

@MainActor @Suite struct NookDropTests {
    private func store() -> (NookStore, UserDefaults) {
        let name = testSuiteName()
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        for k in WidgetKind.allCases { d.set(true, forKey: k.prefKey) }
        d.set(NookLayout.previousDefaults.map(\.rawValue), forKey: Pref.nookItems)
        return (NookStore(defaults: d), d)
    }

    @Test func droppingFromTheGalleryAddsAtThatPlaceAndTurnsTheWidgetOn() {
        let (s, d) = store()
        d.set(false, forKey: WidgetKind.pulse.prefKey)
        s.drop(NookDrag(item: .pulse, fromRow: false, index: 1))
        #expect(s.visible == [.media, .pulse, .calendar, .todos, .pomodoro])
        #expect(d.bool(forKey: WidgetKind.pulse.prefKey))
    }

    @Test func droppingOutsideRemovesOnlyWhatCameFromTheRow() {
        let (s, _) = store()
        s.drop(NookDrag(item: .pulse, fromRow: false))
        #expect(s.visible == NookLayout.previousDefaults)
        s.drop(NookDrag(item: .calendar, fromRow: true))
        #expect(s.visible == [.media, .todos, .pomodoro])
    }

    @Test func droppingAWidgetAlreadyInUseMovesIt() {
        let (s, _) = store()
        s.drop(NookDrag(item: .pomodoro, fromRow: false, index: 0))
        #expect(s.visible == [.pomodoro, .media, .calendar, .todos])
    }
}
