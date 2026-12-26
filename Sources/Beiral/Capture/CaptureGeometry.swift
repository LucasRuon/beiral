import AppKit
import SwiftUI

/// Conversions between Cocoa coordinates (origin at the bottom), Quartz coordinates (origin at the top of the main
/// screen), and capture pixels.
extension NSScreen {
    static var primaryHeight: CGFloat { screens.first?.frame.height ?? 0 }

    /// The screen rectangle in global Quartz coordinates.
    var cgFrame: CGRect {
        CGRect(x: frame.minX, y: NSScreen.primaryHeight - frame.maxY, width: frame.width, height: frame.height)
    }

    static func underMouse() -> NSScreen? {
        let p = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(p, $0.frame, false) } ?? main ?? screens.first
    }

    static func with(displayID: CGDirectDisplayID) -> NSScreen? {
        screens.first { $0.displayID == displayID }
    }

    /// Points from the top of the screen → global Cocoa coordinates.
    func cocoaRect(fromTopLeft r: CGRect) -> CGRect {
        CGRect(x: frame.minX + r.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height)
    }
}

extension CGRect {
    init(p1: CGPoint, p2: CGPoint) {
        self.init(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p1.x - p2.x), height: abs(p1.y - p2.y))
    }

    func scaled(_ s: CGFloat) -> CGRect {
        CGRect(x: minX * s, y: minY * s, width: width * s, height: height * s)
    }
}

extension CGImage {
    var pixelSize: CGSize { CGSize(width: width, height: height) }
}

/// An RGBA context with a top origin, matching capture coordinates.
func makeTopLeftContext(width: Int, height: Int) -> CGContext? {
    guard width > 0, height > 0, let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: 1, y: -1)
    return ctx
}

func drawImageTopLeft(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
    ctx.saveGState()
    ctx.translateBy(x: rect.minX, y: rect.maxY)
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
    ctx.restoreGState()
}

/// A custom window excluded from captures (selector, countdown, thumbnails).
class CaptureChromePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var worksWhenModal: Bool {
        get { true }
        set {}
    }
}

/// Buttons respond to the first click without activating the window first.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}

/// Decoration over the selector: does not intercept mouse events.
final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
