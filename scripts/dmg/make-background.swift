import AppKit

// A mid-tone shelf with a notch silhouette, generated using only macOS. Finder draws black labels in light mode
// and white ones in dark mode: this tone keeps both at 4.5:1 or close.
let output = CommandLine.arguments[1]
let image = NSImage(size: NSSize(width: 660, height: 400))
image.lockFocus()
NSColor(srgbRed: 0x37 / 255, green: 0x80 / 255, blue: 0x7C / 255, alpha: 1).setFill()
NSBezierPath(rect: NSRect(x: 0, y: 0, width: 660, height: 400)).fill()
NSColor.black.setFill()
NSBezierPath(roundedRect: NSRect(x: 240, y: 365, width: 180, height: 70), xRadius: 22, yRadius: 22).fill()
func text(_ value: String, x: CGFloat? = nil, y: CGFloat, size: CGFloat) {
    let string = NSAttributedString(string: value, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: NSColor.white
    ])
    // Without an x position the line is centered.
    string.draw(at: NSPoint(x: x ?? (660 - string.size().width) / 2, y: y))
}
text("BEIRAL", x: 36, y: 330, size: 24)
text("Drag to Applications", y: 310, size: 16)
text("First time? Open the guide above.", y: 30, size: 14)
image.unlockFocus()
try image.tiffRepresentation!.write(to: URL(fileURLWithPath: output))
