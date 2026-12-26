import AppKit
import SwiftUI

/// Physical notch dimensions (or a simulated notch on displays without one).
struct NotchGeometry {
    let screen: NSScreen
    let hasNotch: Bool
    /// Camera cutout size, in points.
    private(set) var notchSize: CGSize
    /// Floating island with rounded corners (camera island or selected in Settings), detached from the edge.
    let isIsland: Bool
    var topGap: CGFloat { isIsland ? 6 : 0 }
    /// Screen points per drawing point. Notch sizes use drawing points; `rect(for:)` converts to screen coordinates.
    let scale: CGFloat

    /// Open panel height (content + header at notch height). Width follows the Home row.
    static var openHeight: CGFloat { Tunable.openHeight.value() }
    /// Maximum open notch width on this display.
    var maxOpenWidth: CGFloat { (screen.frame.width - 48) / scale }
    var maxOpenHeight: CGFloat { screen.frame.height / scale - 120 }

    /// At a scaled resolution ("More Space"), everything shrinks; this factor restores the physical size. Applies only
    /// to the built-in display, between 75% and 125%.
    static func displayScale(currentWidth: CGFloat, defaultWidth: CGFloat?, isBuiltIn: Bool) -> CGFloat {
        guard isBuiltIn, let defaultWidth, defaultWidth > 0, currentWidth > 0 else { return 1 }
        return min(max(currentWidth / defaultWidth, 0.75), 1.25)
    }

    /// This display's factor, or 1 when the option is disabled.
    static func scale(of screen: NSScreen) -> CGFloat {
        // Do not even query display modes on an external display.
        guard Preferences.matchResolution, let id = screen.displayID, CGDisplayIsBuiltin(id) != 0 else { return 1 }
        return displayScale(currentWidth: screen.frame.width, defaultWidth: DefaultDisplayMode.width(id), isBuiltIn: true)
    }

    /// The window covers the largest state, spanning the screen width; outside the shape is transparent and ignores
    /// clicks.
    var windowSize: CGSize {
        CGSize(width: max(screen.frame.width, (NookLayout.minNotchWidth + 80) * scale),
               // Fixed room for the maximum height and floating menu: resizing in Settings does not recreate the window.
               height: (max(Tunable.openHeight.range.upperBound, CalendarLayout.maxHeight)
                   + MenuStyle.floatingHeight + 40) * scale)
    }

    init(screen: NSScreen) {
        self.screen = screen
        let top = screen.safeAreaInsets.top
        let scale = Self.scale(of: screen)
        self.scale = scale
        let hardwareIsland = top > 0 && (screen.auxiliaryTopLeftArea == nil || screen.auxiliaryTopRightArea == nil)
        switch Preferences.islandMode {
        case .auto: isIsland = hardwareIsland
        case .always: isIsland = true
        case .never: isIsland = false
        }
        if hardwareIsland {
            // Camera island: no wide cutout; use the island's approximate size.
            hasNotch = true
            notchSize = CGSize(width: 126 / scale, height: max(top, 34) / scale)
        } else if top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            hasNotch = true
            notchSize = CGSize(width: (screen.frame.width - left.width - right.width) / scale, height: top / scale)
        } else {
            hasNotch = false
            let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
            notchSize = CGSize(width: 190, height: max(menuBar, 24) / scale)
        }
        notchSize = Self.corrected(notchSize, width: Tunable.notchWidth.value(), height: Tunable.notchHeight.value())
    }

    static func corrected(_ size: CGSize, width: Double, height: Double) -> CGSize {
        CGSize(width: size.width + width, height: size.height + height)
    }

    /// The empty closed notch: on displays without a cutout, it can be just a handle.
    var idleSize: CGSize {
        guard !hasNotch, Preferences.emptyNotch != .full else { return notchSize }
        return CGSize(width: Tunable.handleWidth.value(), height: Tunable.handleHeight.value())
    }

    /// Same geometry (only the desktop position may have changed): no need to recreate the window.
    func sameShape(as other: NotchGeometry) -> Bool {
        hasNotch == other.hasNotch && isIsland == other.isIsland && notchSize == other.notchSize
            && screen.frame.size == other.screen.frame.size && scale == other.scale
    }

    var windowFrame: NSRect {
        let f = screen.frame
        return NSRect(x: f.midX - windowSize.width / 2, y: f.maxY - windowSize.height,
                      width: windowSize.width, height: windowSize.height)
    }

    /// The top inset on the display.
    var screenTopGap: CGFloat { topGap * scale }

    /// Rectangle in screen coordinates for a shape of drawing `size`, centered against the top edge.
    func rect(for size: CGSize) -> NSRect {
        Self.rect(for: size, screen: screen.frame, topGap: topGap, scale: scale)
    }

    static func rect(for size: CGSize, screen f: NSRect, topGap: CGFloat, scale: CGFloat) -> NSRect {
        let w = size.width * scale, h = size.height * scale
        return NSRect(x: f.midX - w / 2, y: f.maxY - topGap * scale - h, width: w, height: h)
    }
}

/// A display's default width (the mode macOS marks as its default). Querying modes is expensive and the answer does
/// not change, so cache it.
enum DefaultDisplayMode {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [CGDirectDisplayID: CGFloat] = [:]

    static func width(_ id: CGDirectDisplayID) -> CGFloat? {
        lock.lock(); defer { lock.unlock() }
        // 0 = already queried, with no default mode.
        if let w = cache[id] { return w > 0 ? w : nil }
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
        // kDisplayModeDefaultFlag.
        let width = modes.first(where: { $0.ioFlags & 0x4 != 0 }).map { CGFloat($0.width) }
        cache[id] = width ?? 0
        return width
    }
}

/// Draws in drawing points and scales to window points. Must use `scaleEffect`: changing AppKit bounds makes
/// SwiftUI draw correctly but deliver clicks to the wrong position.
struct NotchScaled: ViewModifier {
    let scale: CGFloat
    func body(content: Content) -> some View {
        GeometryReader { g in
            content
                .frame(width: g.size.width / scale, height: g.size.height / scale)
                .scaleEffect(scale, anchor: .top)
                .frame(width: g.size.width, height: g.size.height, alignment: .top)
        }
    }
}
