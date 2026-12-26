@preconcurrency import AVFoundation
import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A dashed border around the recording area. Belongs to Beiral, so it is excluded from the video.
@MainActor
final class AreaBorderWindow: CaptureChromePanel {
    init(cocoaRect: CGRect) {
        let frame = cocoaRect.insetBy(dx: -4, dy: -4)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .statusBar
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = BorderView(frame: CGRect(origin: .zero, size: frame.size))
    }

    override var canBecomeKey: Bool { false }

    private final class BorderView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(rect: bounds.insetBy(dx: 2, dy: 2))
            path.lineWidth = 2
            NSColor.white.withAlphaComponent(0.9).setStroke()
            path.stroke()
            path.setLineDash([6, 4], count: 2, phase: 0)
            NSColor.systemRed.setStroke()
            path.stroke()
        }
    }
}

/// Listens for keystrokes without changing them. Requires Input Monitoring (or Accessibility).
@MainActor
final class KeyTap {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    var onKeyDown: ((CGEvent) -> Void)?

    static var hasPermission: Bool { CGPreflightListenEventAccess() }

    func start() -> Bool {
        guard Self.hasPermission else { return false }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                // The source is on the main run loop: the callback already runs on the main thread.
                nonisolated(unsafe) let pressed = event
                MainActor.assumeIsolated {
                    let me = Unmanaged<KeyTap>.fromOpaque(refcon).takeUnretainedValue()
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        if let t = me.tap { CGEvent.tapEnable(tap: t, enable: true) }
                    } else if type == .keyDown {
                        me.onKeyDown?(pressed)
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap) // without this, each recording would leak a port
        }
        tap = nil
        source = nil
    }
}

/// How a keystroke appears in the video.
enum KeystrokeFormatter {
    struct Stroke: Equatable {
        var text: String
        var isShortcut: Bool
    }

    private static let special: [Int: String] = [
        kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥", kVK_Space: "␣", kVK_Delete: "⌫",
        kVK_ForwardDelete: "⌦", kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_DownArrow: "↓", kVK_UpArrow: "↑", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
    ]

    /// `name` is the unmodified key (for shortcuts); `typed` is the text it produced.
    static func format(code: Int, flags: CGEventFlags, name: String, typed: String) -> Stroke? {
        var mods = ""
        if flags.contains(.maskControl) { mods += "⌃" }
        if flags.contains(.maskAlternate) { mods += "⌥" }
        if flags.contains(.maskShift) { mods += "⇧" }
        if flags.contains(.maskCommand) { mods += "⌘" }
        // ⌥ alone also types characters (accents, symbols): only ⌘ and ⌃ make a shortcut.
        let isShortcut = flags.contains(.maskCommand) || flags.contains(.maskControl)
        if let s = special[code] { return Stroke(text: mods + s, isShortcut: !mods.isEmpty || s.hasPrefix("F")) }
        if isShortcut { return name.isEmpty ? nil : Stroke(text: mods + name, isShortcut: true) }
        guard !typed.isEmpty, typed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return Stroke(text: typed, isShortcut: false)
    }

    @MainActor static func format(_ event: CGEvent) -> Stroke? {
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let typed = NSEvent(cgEvent: event)?.characters ?? ""
        let name = NSEvent(cgEvent: event)?.charactersIgnoringModifiers?.uppercased() ?? ""
        return format(code: code, flags: event.flags, name: name, typed: typed)
    }
}

@MainActor
final class InputOverlayModel: ObservableObject {
    struct Click: Identifiable {
        let id = UUID()
        let point: CGPoint
        let right: Bool
    }

    @Published private(set) var clicks: [Click] = []
    @Published private(set) var keys = ""
    @Published private(set) var keysVisible = false
    private var lastWasTyping = false
    private var hideWork: DispatchWorkItem?

    func addClick(at p: CGPoint, right: Bool) {
        let click = Click(point: p, right: right)
        clicks.append(click)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            MainActor.assumeIsolated { self?.clicks.removeAll { $0.id == click.id } }
        }
    }

    /// Typed text accumulates; a shortcut appears on its own.
    func add(_ stroke: KeystrokeFormatter.Stroke, mode: KeystrokeMode) {
        guard mode == .all || (mode == .shortcuts && stroke.isShortcut) else { return }
        keys = !stroke.isShortcut && lastWasTyping && keysVisible ? String((keys + stroke.text).suffix(32)) : stroke.text
        lastWasTyping = !stroke.isShortcut
        keysVisible = true
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.keysVisible = false }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }
}

/// Transparent window over the recorded screen, showing clicks and keystrokes. Included in the video.
@MainActor
final class InputOverlayWindow: NSWindow {
    let model = InputOverlayModel()
    private let keyTap = KeyTap()
    private var mouseMonitor: Any?
    private let screenFrame: CGRect

    /// `area` is in points from the top of the screen: keystrokes appear at its bottom.
    init(screen: NSScreen, area: CGRect) {
        screenFrame = screen.frame
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = NSHostingView(rootView: InputOverlayView(model: model, area: area))
    }

    /// `false` when keystrokes were requested but permission is missing.
    func startListening(clicks: Bool, keys: KeystrokeMode) -> Bool {
        if clicks {
            mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                let right = event.type == .rightMouseDown
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let p = NSEvent.mouseLocation
                    guard self.screenFrame.contains(p) else { return }
                    self.model.addClick(at: CGPoint(x: p.x - self.screenFrame.minX, y: self.screenFrame.maxY - p.y), right: right)
                }
            }
        }
        guard keys != .off else { return true }
        keyTap.onKeyDown = { [weak self] event in
            guard let stroke = KeystrokeFormatter.format(event) else { return }
            self?.model.add(stroke, mode: keys)
        }
        return keyTap.start()
    }

    func stopListening() {
        keyTap.stop()
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
    }
}

private struct InputOverlayView: View {
    @ObservedObject var model: InputOverlayModel
    let area: CGRect

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(model.clicks) { click in
                ClickRipple(color: click.right ? .orange : .accentColor).position(click.point)
            }
            if model.keysVisible {
                Text(model.keys)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 22).padding(.vertical, 12)
                    .glassEffect(.regular, in: .capsule)
                    .position(x: area.midX, y: area.maxY - 60)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.keysVisible)
    }
}

private struct ClickRipple: View {
    let color: Color
    @State private var expanded = false

    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.35))
            Circle().strokeBorder(color, lineWidth: 3)
        }
        .frame(width: 56, height: 56)
        .scaleEffect(expanded ? 1.1 : 0.35)
        .opacity(expanded ? 0 : 1)
        .onAppear { withAnimation(.easeOut(duration: 0.6)) { expanded = true } }
    }
}

/// Your camera image in a bubble, included in the video. Drag to move; scroll to resize.
@MainActor
final class CameraWindow: NSPanel {
    private let session: AVCaptureSession?
    private var diameter: CGFloat = 200

    /// Without `device` (fake recording only), shows a drawing instead of the camera image.
    init?(near cocoaRect: CGRect, deviceID: String, fake: Bool) {
        if fake {
            session = nil
        } else {
            let session = AVCaptureSession()
            guard let device = AVCaptureDevice(uniqueID: deviceID) ?? AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return nil }
            session.addInput(input)
            self.session = session
        }
        let frame = CGRect(x: cocoaRect.maxX - 224, y: cocoaRect.minY + 24, width: 200, height: 200)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        worksWhenModal = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = CameraView(frame: CGRect(origin: .zero, size: frame.size), window: self)
        if let session {
            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.videoGravity = .resizeAspectFill
            preview.connection?.automaticallyAdjustsVideoMirroring = false
            preview.connection?.isVideoMirrored = true
            view.content = preview
            nonisolated(unsafe) let running = session
            DispatchQueue.global(qos: .userInitiated).async { running.startRunning() }
        } else {
            let drawing = CALayer()
            drawing.contents = CaptureSource.drawing(CGSize(width: 200, height: 200), label: String(localized: "Fake camera"))
            view.content = drawing
        }
        contentView = view
    }

    override var canBecomeKey: Bool { false }

    func resize(by delta: CGFloat) {
        diameter = min(480, max(100, diameter * (1 + delta)))
        let c = CGPoint(x: frame.midX, y: frame.midY)
        setFrame(CGRect(x: c.x - diameter / 2, y: c.y - diameter / 2, width: diameter, height: diameter), display: true)
    }

    func shutdown() {
        if let session {
            nonisolated(unsafe) let running = session
            DispatchQueue.global(qos: .userInitiated).async { running.stopRunning() }
        }
        orderOut(nil)
    }

    private final class CameraView: NSView {
        unowned let owner: CameraWindow
        var content: CALayer? {
            didSet {
                guard let content else { return }
                layer?.addSublayer(content)
                needsLayout = true
            }
        }

        init(frame: CGRect, window: CameraWindow) {
            owner = window
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            layer?.borderWidth = 3
            layer?.borderColor = NSColor.white.withAlphaComponent(0.85).cgColor
            autoresizingMask = [.width, .height]
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            layer?.cornerRadius = bounds.width / 2
            content?.frame = bounds
        }

        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { owner.performDrag(with: event) }

        override func scrollWheel(with event: NSEvent) {
            owner.resize(by: event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? 200 : 20))
        }
    }
}
