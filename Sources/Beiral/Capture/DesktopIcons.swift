import AppKit

/// Hides desktop icons by covering them with the wallpaper: nothing is moved or changed.
@MainActor
final class DesktopIcons {
    static let shared = DesktopIcons()

    private(set) var windows: [NSWindow] = []
    /// Hidden at the user's request until asked to show them again.
    private(set) var isHidden = false
    private var observers: [NSObjectProtocol] = []
    /// The overlay windows changed.
    var onChange: (() -> Void)?

    func toggle() {
        isHidden.toggle()
        if isHidden {
            if windows.isEmpty { cover() }
            watch()
        } else {
            unwatch()
            remove()
        }
        onChange?()
    }

    /// Before a capture, if enabled in settings. `true` if just covered (the capture must uncover it afterward).
    func hideForCapture(_ d: UserDefaults = .standard) async -> Bool {
        guard d.bool(forKey: Pref.captureHideIcons), windows.isEmpty else { return false }
        cover()
        try? await Task.sleep(for: .milliseconds(150))
        return true
    }

    func restoreAfterCapture() {
        if !isHidden { remove() }
    }

    private func cover() {
        let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        for screen in NSScreen.screens {
            let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.setFrame(screen.frame, display: false)
            window.level = level
            window.ignoresMouseEvents = true
            window.isReleasedWhenClosed = false
            window.hasShadow = false
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            let view = NSView()
            view.wantsLayer = true
            if let image = WindowBackdrop.wallpaper(for: screen) {
                view.layer?.contents = image
                view.layer?.contentsGravity = .resizeAspectFill
            } else {
                let color = NSWorkspace.shared.desktopImageOptions(for: screen)?[.fillColor] as? NSColor
                view.layer?.backgroundColor = (color ?? .darkGray).cgColor
            }
            window.contentView = view
            window.orderFrontRegardless()
            windows.append(window)
        }
    }

    private func remove() {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
    }

    /// The overlay follows display, resolution, or Space changes (each Space may have different wallpaper).
    private func watch() {
        let refresh: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated {
                let icons = DesktopIcons.shared
                guard icons.isHidden else { return }
                icons.remove()
                icons.cover()
                icons.onChange?()
            }
        }
        observers = [
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                   object: nil, queue: .main, using: refresh),
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                              object: nil, queue: .main, using: refresh),
        ]
    }

    private func unwatch() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers = []
    }
}
