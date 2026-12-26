import AppKit
import Combine
import SwiftUI

/// Windows over the lock screen: artwork backdrop, cards, edge controls and the notch padlock. They exist only
/// while visible, never receive keyboard input (the password stays in the macOS field), and disappear on unlock,
/// display sleep or user switching.
@MainActor
final class LockScreenOverlay {
    static let shared = LockScreenOverlay()

    /// The private API responded: the overlay can be shown.
    var isAvailable: Bool { SkyLightSpace.shared != nil }

    private var panels: [NSPanel] = []
    /// Screen frames when the windows were created.
    private var screenFrames: [CGRect] = []
    private var watchdog: Timer?
    /// The system has confirmed the current lock: from then on, a lack of confirmation means unlocked.
    private var confirmed = false
    private var previewEnd: DispatchWorkItem?
    private var screensAsleep = false
    private var sessionInactive = false
    private var observers: [Any] = []
    private var playing: AnyCancellable?
    private let awake = LockAwake()
    private var levels: LockLevels?

    private init() {}

    func start() {
        guard observers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        func on(_ name: Notification.Name, _ center: NotificationCenter, _ run: @escaping @MainActor (LockScreenOverlay) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { run(self) } }
            })
        }
        on(NSWorkspace.screensDidSleepNotification, ws) { $0.screensAsleep = true; $0.update() }
        on(NSWorkspace.screensDidWakeNotification, ws) { $0.screensAsleep = false; $0.update() }
        on(NSWorkspace.sessionDidResignActiveNotification, ws) { $0.sessionInactive = true; $0.update() }
        on(NSWorkspace.sessionDidBecomeActiveNotification, ws) { $0.sessionInactive = false; $0.update() }
        on(NSApplication.didChangeScreenParametersNotification, .default) {
            // Brightness also triggers this notification: recreating the bar would remove it mid-drag.
            if !$0.panels.isEmpty, $0.screenFrames != NSScreen.screens.map(\.frame) { $0.dismiss(); $0.update() }
        }
        playing = NowPlayingService.shared.$isPlaying.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.updateAwake() } }
    }

    nonisolated static func shouldPresent(enabled: Bool, locked: Bool, preview: Bool, asleep: Bool, inactive: Bool) -> Bool {
        !asleep && !inactive && (preview || (enabled && locked))
    }

    /// Show for a few seconds while unlocked to preview the appearance.
    func preview(seconds: TimeInterval = 10) {
        previewEnd?.cancel()
        let end = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.previewEnd = nil
                self?.dismiss()
                self?.update()
            }
        }
        previewEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: end)
        dismiss()   // recreate with the preview notice
        update()
    }

    func update() {
        let locked = LockScreenService.shared.isLocked
        // Locked during preview: use the Settings preferences.
        if locked, previewEnd != nil { previewEnd?.cancel(); previewEnd = nil; dismiss() }
        if !locked { confirmed = false }
        updateAwake()
        if Self.shouldPresent(enabled: Preferences.lockWidgets, locked: locked, preview: previewEnd != nil,
                              asleep: screensAsleep, inactive: sessionInactive) {
            present()
        } else {
            dismiss()
        }
    }

    private func updateAwake() {
        awake.set(Preferences.lockAwake.wants(enabled: Preferences.lockWidgets, locked: LockScreenService.shared.isLocked,
                                              playing: NowPlayingService.shared.isPlaying,
                                              asleep: screensAsleep, inactive: sessionInactive))
    }

    private func present() {
        // Centered on the main screen: that is where macOS puts the password field.
        guard panels.isEmpty, let space = SkyLightSpace.shared, let screen = NSScreen.screens.first else { return }
        let d = UserDefaults.standard
        let preview = previewEnd != nil
        screenFrames = NSScreen.screens.map(\.frame)
        let media = NowPlayingService.shared
        let artwork = d.bool(forKey: Pref.lockMusic) && d.bool(forKey: Pref.lockArtwork)

        func show(_ frame: CGRect, clicks: Bool = true, _ view: some View) {
            let p = LockScreenPanel()
            let host = NotchHostingView(rootView: view.environment(\.colorScheme, .dark).environmentObject(media))
            host.sizingOptions = []
            p.contentView = host
            // Only change this to ignore events: setting `false` would disable click-through in transparent areas.
            if !clicks { p.ignoresMouseEvents = true }
            p.setFrame(frame, display: true)
            panels.append(p)
            p.orderFrontRegardless()
            space.add(p)
        }

        // Use layer order: backdrop first.
        if artwork { show(screen.frame, clicks: false, LockBackdrop()) }
        let wide = artwork && d.bool(forKey: Pref.lockLyrics) && Preferences.lockLayout == .coverLyrics
        show(LockLayoutMath.cards(in: screen.frame, position: d.double(forKey: Pref.lockPosition), wide: wide),
             LockScreenView(isPreview: preview, wide: wide, coverSide: LockLayoutMath.cover(screenHeight: screen.frame.height)))

        let levels = LockLevels(
            volumeControl: d.bool(forKey: Pref.lockVolumeControl), volumeIndicator: d.bool(forKey: Pref.lockVolumeIndicator),
            brightnessControl: d.bool(forKey: Pref.lockBrightnessControl), brightnessIndicator: d.bool(forKey: Pref.lockBrightnessIndicator))
        if levels.volumeControl || levels.volumeIndicator {
            show(LockLayoutMath.edge(in: screen.frame, left: false), LockEdgeSlider(levels: levels, kind: .volume))
        }
        if (levels.brightnessControl || levels.brightnessIndicator), DisplayBrightness.isAvailable {
            show(LockLayoutMath.edge(in: screen.frame, left: true), LockEdgeSlider(levels: levels, kind: .brightness))
        }
        levels.start()
        self.levels = levels

        if Preferences.unlockAnimation, let notch = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }),
           let left = notch.auxiliaryTopLeftArea, let right = notch.auxiliaryTopRightArea {
            let height = notch.safeAreaInsets.top
            let width = notch.frame.width - left.width - right.width + 2 * LockNotch.wing
            show(CGRect(x: notch.frame.midX - width / 2, y: notch.frame.maxY - height, width: width, height: height),
                 clicks: false, LockNotch())
        }
        watch()
    }

    private func dismiss() {
        watchdog?.invalidate(); watchdog = nil
        levels?.stop(); levels = nil
        for panel in panels {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        panels = []
    }

    /// Fallback for a missed unlock notification: these windows sit above everything and must not remain on the
    /// desktop.
    private func watch() {
        guard previewEnd == nil, watchdog == nil else { return }
        // Confirm now: an unlock before the first tick must not go unrecorded.
        if LockScreenService.sessionIsLocked == true { confirmed = true }
        watchdog = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if LockScreenService.sessionIsLocked == true {
                    self.confirmed = true
                } else if self.confirmed {
                    LockScreenService.shared.didUnlock()
                }
            }
        }
        watchdog?.tolerance = 0.5
    }
}

/// Never becomes active or receives keyboard input: clicking controls keeps focus in the password field.
private final class LockScreenPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
