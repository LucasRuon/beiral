import AppKit
import CoreGraphics

/// Detect which displays have a fullscreen app so the notch can hide. No permission needed: use only window bounds
/// (`CGWindowList`), not titles. Fullscreen = normal windows cover the entire display and its Space has no desktop
/// (Finder icons, Dock base). The menu bar alone is not a signal: on notched displays, its window remains present
/// in fullscreen.
@MainActor
final class FullscreenMonitor {
    static let shared = FullscreenMonitor()

    /// Displays (CGDirectDisplayID) currently showing a fullscreen app.
    private(set) var fullscreenDisplays: Set<CGDirectDisplayID> = []
    /// Called when the set changes.
    var onChange: (() -> Void)?
    /// Testing only (`beiral.debug.fullscreen`): simulate fullscreen on every display.
    var forced = false { didSet { refresh() } }

    private var timer: Timer?
    private var observers: [Any] = []

    private init() {}

    func start() {
        guard observers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTimer() }
        })
        updateTimer()
    }

    /// Space and active app changes arrive as events; the 1.5 s scan only catches fullscreen ending without an app
    /// switch (e.g., a video leaving fullscreen).
    private func updateTimer() {
        if Preferences.fullscreenMode != .all {
            if timer == nil {
                timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        // Display asleep or locked: nothing changes and no one sees it.
                        guard !LockScreenService.shared.isLocked, CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
                        self?.refresh()
                    }
                }
                timer?.tolerance = 0.5
                refresh()
            }
        } else if timer != nil {
            timer?.invalidate(); timer = nil
            if !fullscreenDisplays.isEmpty { fullscreenDisplays = []; onChange?() }
        }
    }

    func isFullscreen(_ screen: NSScreen) -> Bool {
        guard Preferences.fullscreenMode.hides(screenHasNotch: screen.safeAreaInsets.top > 0), let id = screen.displayID else { return false }
        return fullscreenDisplays.contains(id)
    }

    func refresh() {
        guard Preferences.fullscreenMode != .all else { return }
        let new = forced ? Set(NSScreen.screens.compactMap(\.displayID)) : Self.scan()
        if new != fullscreenDisplays {
            fullscreenDisplays = new
            onChange?()
        }
    }

    /// Scan onscreen windows and return displays covered by a fullscreen app.
    static func scan() -> Set<CGDirectDisplayID> {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let me = ProcessInfo.processInfo.processIdentifier
        let windows: [Window] = info.compactMap { w in
            guard let dict = w[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: dict),
                  w[kCGWindowOwnerPID as String] as? Int32 != me, (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01 else { return nil }
            return Window(rect: rect, layer: w[kCGWindowLayer as String] as? Int ?? 0)
        }
        let displays = NSScreen.screens.compactMap { s in s.displayID.map { Display(id: $0, bounds: CGDisplayBounds($0), notch: s.safeAreaInsets.top) } }
        return covered(displays, windows: windows, menuBarAutoHides: UserDefaults.standard.bool(forKey: "_HIHideMenuBar"))
    }

    struct Display { let id: CGDirectDisplayID; let bounds: CGRect; let notch: CGFloat }
    struct Window { let rect: CGRect; let layer: Int }

    /// Finder icons and the Dock base: present in every normal Space, absent from fullscreen Spaces.
    nonisolated private static let desktopLayers = Int(CGWindowLevelForKey(.desktopIconWindow))...Int(CGWindowLevelForKey(.desktopIconWindow)) + 1
    nonisolated private static let menuBarLayer = Int(CGWindowLevelForKey(.mainMenuWindow))

    nonisolated static func covered(_ displays: [Display], windows: [Window], menuBarAutoHides: Bool) -> Set<CGDirectDisplayID> {
        var result: Set<CGDirectDisplayID> = []
        for d in displays {
            let b = d.bounds
            let here = windows.filter { b.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }
            let hasDesktop = here.contains { desktopLayers.contains($0.layer) }
            let hasMenuBar = here.contains { $0.layer == menuBarLayer && abs($0.rect.minY - b.minY) < 2 && abs($0.rect.width - b.width) < 2 }
            // No desktop: fullscreen Space. Desktop but no menu bar: an app covering the display itself, unless the menu bar
            // auto-hides (then it is just a maximized window).
            guard !hasDesktop || (!hasMenuBar && !menuBarAutoHides) else { continue }
            // The window spans top to bottom (the camera cutout may remove the top strip) and reaches both sides, alone or
            // sharing the display with another window (Split View).
            let slack = max(d.notch, 0) + 4
            let tall = here.filter { $0.layer == 0 && $0.rect.minY < b.minY + slack && $0.rect.maxY > b.maxY - 2 }
            guard let left = tall.map(\.rect.minX).min(), let right = tall.map(\.rect.maxX).max() else { continue }
            if abs(left - b.minX) < 2, abs(right - b.maxX) < 2 { result.insert(d.id) }
        }
        return result
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// Stable display identifier across restarts (CoreGraphics UUID).
    var stableID: String? {
        guard let id = displayID, let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }
}
