import AppKit
import SwiftUI

/// Exclude the window from captures while the view is inside it (history within the notch).
private struct SharingGuard: NSViewRepresentable {
    let hidden: Bool

    func makeNSView(context: Context) -> GuardView { GuardView() }
    func updateNSView(_ view: GuardView, context: Context) { view.conceals = hidden }
    static func dismantleNSView(_ view: GuardView, coordinator: ()) { view.conceals = false }

    final class GuardView: NSView {
        var conceals = false { didSet { apply() } }
        /// How many views hide each window: the last to leave restores it.
        private static var holders: [ObjectIdentifier: Int] = [:]
        private weak var held: NSWindow?

        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); apply() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func apply() {
            let target = conceals ? window : nil
            guard target !== held else { return }
            if let old = held {
                let key = ObjectIdentifier(old)
                Self.holders[key, default: 1] -= 1
                if Self.holders[key] == 0 { Self.holders[key] = nil; old.sharingType = .readOnly }
            }
            held = target
            if let target {
                Self.holders[ObjectIdentifier(target), default: 0] += 1
                target.sharingType = .none
            }
        }
    }
}

extension View {
    func hiddenFromScreenSharing(_ hidden: Bool) -> some View { background(SharingGuard(hidden: hidden)) }
}
