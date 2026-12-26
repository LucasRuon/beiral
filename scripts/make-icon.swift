// Generate Resources/AppIcon.icns: tiled eaves above the night, with the notch hanging below.
//   swift scripts/make-icon.swift
import AppKit

func draw(_ size: CGFloat) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: size / 1024, y: size / 1024)

    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
    }
    // macOS icon grid: an 824-point square with surrounding padding.
    let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    body.addClip()
    NSGradient(colors: [color(246, 176, 112), color(132, 82, 150), color(28, 32, 72)],
               atLocations: [0, 0.45, 1], colorSpace: .sRGB)!.draw(in: body.bounds, angle: 90)

    // Roof and tiles: semicircles along the bottom edge.
    let roof = NSBezierPath(rect: NSRect(x: 100, y: 700, width: 824, height: 224))
    color(190, 84, 58).setFill()
    roof.fill()
    let width: CGFloat = 824 / 6
    for i in 0..<6 {
        let x = 100 + CGFloat(i) * width
        let tile = NSBezierPath()
        tile.appendArc(withCenter: NSPoint(x: x + width / 2, y: 704), radius: width / 2, startAngle: 180, endAngle: 360)
        tile.close()
        color(i % 2 == 0 ? 214 : 199, i % 2 == 0 ? 101 : 91, 66).setFill()
        tile.fill()
        color(120, 48, 38, 0.55).setStroke()
        let seam = NSBezierPath()
        seam.move(to: NSPoint(x: x, y: 704))
        seam.line(to: NSPoint(x: x, y: 924))
        seam.lineWidth = 8
        seam.stroke()
    }

    // The notch, hanging below the eaves.
    let notch = NSBezierPath()
    notch.move(to: NSPoint(x: 262, y: 704))
    notch.line(to: NSPoint(x: 762, y: 704))
    notch.line(to: NSPoint(x: 762, y: 512))
    notch.appendArc(withCenter: NSPoint(x: 678, y: 512), radius: 84, startAngle: 0, endAngle: 270, clockwise: true)
    notch.line(to: NSPoint(x: 346, y: 428))
    notch.appendArc(withCenter: NSPoint(x: 346, y: 512), radius: 84, startAngle: 270, endAngle: 180, clockwise: true)
    notch.close()
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color(0, 0, 0, 0.45)
    shadow.shadowBlurRadius = 40 * size / 1024
    shadow.shadowOffset = NSSize(width: 0, height: -18 * size / 1024)
    shadow.set()
    color(10, 10, 14).setFill()
    notch.fill()
    NSGraphicsContext.restoreGraphicsState()
    // A light glowing in the notch.
    color(255, 204, 122).setFill()
    NSBezierPath(roundedRect: NSRect(x: 412, y: 534, width: 200, height: 40), xRadius: 20, yRadius: 20).fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(getpid()).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    try draw(CGFloat(points)).write(to: set.appendingPathComponent("icon_\(points)x\(points).png"))
    try draw(CGFloat(points * 2)).write(to: set.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
if let preview = ProcessInfo.processInfo.environment["ICONE_PNG"] { try draw(512).write(to: URL(fileURLWithPath: preview)) }
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try tool.run()
tool.waitUntilExit()
try FileManager.default.removeItem(at: set)
exit(tool.terminationStatus)
