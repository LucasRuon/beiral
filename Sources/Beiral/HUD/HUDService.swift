import AppKit
import SwiftUI
import ApplicationServices

enum HUDStyle: String, CaseIterable, Identifiable {
    case classic, inline
    var id: String { rawValue }
    var title: String { self == .classic ? String(localized: "Classic") : String(localized: "Inline") }
}

enum HUDKind { case volume, brightness, capsLock }

struct HUDEvent: Equatable {
    var kind: HUDKind
    /// 0...1 (volume and brightness).
    var value: Double
    var muted = false
    var capsOn = false

    var title: String {
        switch kind {
        case .volume: String(localized: "Volume")
        case .brightness: String(localized: "Brightness")
        case .capsLock: String(localized: "Caps Lock")
        }
    }

    var symbol: String {
        switch kind {
        case .volume:
            if muted || value <= 0 { return "speaker.slash.fill" }
            return value < 0.34 ? "speaker.wave.1.fill" : value < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        case .brightness: return value < 0.5 ? "sun.min.fill" : "sun.max.fill"
        case .capsLock: return capsOn ? "capslock.fill" : "capslock"
        }
    }
}

/// Observe volume, brightness, and Caps Lock, and publish the HUD shown by the notch. Without permissions, the HUD
/// appears alongside macOS's HUD; with Accessibility and "Replace system HUD", media keys are intercepted and only
/// the notch responds.
@MainActor
final class HUDService: ObservableObject {
    static let shared = HUDService()

    @Published private(set) var event: HUDEvent?

    private var audioObserver: SystemAudio.Observer?
    private var timer: Timer?
    private var hideWork: DispatchWorkItem?
    private var lastVolume: Float?
    private var lastMuted: Bool?
    private var lastBrightness: Float?
    private var lastCaps: Bool?
    private var ticks = 0
    private let keyTap = MediaKeyTap()
    private var startedAt = Date.distantPast

    private init() {}

    /// A HUD is being shown that the notch should draw.
    var isShowing: Bool { event != nil && Preferences.hudEnabled }

    static var hasAccessibility: Bool { AXIsProcessTrusted() }
    static func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    func start() {
        guard audioObserver == nil else { return }
        lastVolume = SystemAudio.volume()
        lastMuted = SystemAudio.isMuted()
        lastBrightness = DisplayBrightness.current()
        lastCaps = Self.capsLockOn
        audioObserver = SystemAudio.observe(
            onChange: { [weak self] in MainActor.assumeIsolated { self?.volumeChanged() } },
            onDeviceChange: { [weak self] in
                MainActor.assumeIsolated {
                    // A different device has a different volume: just resync without showing the HUD.
                    self?.lastVolume = SystemAudio.volume()
                    self?.lastMuted = SystemAudio.isMuted()
                }
            })
        keyTap.onKey = { [weak self] key in self?.route(key: key) ?? false }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncTimer() }
        }
        syncTimer()
        syncTap()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncTap() }
        }
    }

    /// With the HUD disabled, there is nothing to read: even the timer stops waking the app.
    private func syncTimer() {
        guard Preferences.hudEnabled else {
            if timer != nil { timer?.invalidate(); timer = nil; syncTap() }
            return
        }
        guard timer == nil else { return }
        startedAt = Date()
        lastBrightness = DisplayBrightness.current()
        lastCaps = Self.capsLockOn
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
        syncTap()
    }

    // MARK: Publishing

    func show(_ e: HUDEvent) {
        guard Preferences.hudEnabled else { return }
        switch e.kind {
        case .volume: guard Preferences.hudVolume else { return }
        case .brightness: guard Preferences.hudBrightness else { return }
        case .capsLock: guard Preferences.hudCapsLock else { return }
        }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { event = e }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { self.event = nil }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    // MARK: Readings

    private static var capsLockOn: Bool {
        CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
    }

    private func volumeChanged(force: Bool = false) {
        guard let v = SystemAudio.volume() else { return }
        let muted = SystemAudio.isMuted() ?? false
        defer { lastVolume = v; lastMuted = muted }
        guard force || v != lastVolume || muted != lastMuted else { return }
        show(HUDEvent(kind: .volume, value: Double(muted ? 0 : v), muted: muted))
    }

    private func tick() {
        ticks += 1
        // Reevaluate key interception (option toggled, permission granted) every ~2 s.
        if ticks % 8 == 0 { syncTap() }
        let warmedUp = Date().timeIntervalSince(startedAt) > 1.5
        if Preferences.hudBrightness {
            // Reading the brightness is a round trip to CoreBrightness, and a change only shows after recent input:
            // while idle, once a second is enough to keep the baseline.
            if !brightnessLooksUserDriven && ticks % 4 != 0 {
                // Keep the last value.
            } else if let b = DisplayBrightness.current() {
                if let last = lastBrightness, abs(b - last) > 0.005, warmedUp, brightnessLooksUserDriven {
                    show(HUDEvent(kind: .brightness, value: Double(b)))
                }
                lastBrightness = b
            }
        } else {
            lastBrightness = nil
        }
        if Preferences.hudCapsLock {
            let caps = Self.capsLockOn
            if caps != lastCaps, warmedUp { show(HUDEvent(kind: .capsLock, value: caps ? 1 : 0, capsOn: caps)) }
            lastCaps = caps
        }
    }

    /// Automatic brightness and idle dimming also change the value without a keypress: count it as user-driven only if
    /// there was a keypress or touch within the last 1.5 s.
    private var brightnessLooksUserDriven: Bool {
        let t = CGEventSourceStateID.combinedSessionState
        return [CGEventType.keyDown, .flagsChanged, .leftMouseDown, .scrollWheel].contains { CGEventSource.secondsSinceLastEventType(t, eventType: $0) < 1.5 }
            || CGEventSource.secondsSinceLastEventType(t, eventType: CGEventType(rawValue: 14)!) < 1.5
    }

    private func syncTap() {
        let want = Preferences.hudEnabled && Preferences.hudReplaceSystem
        if want && Self.hasAccessibility {
            keyTap.revive()
            keyTap.start()
        } else {
            keyTap.stop()
        }
    }

    // MARK: Media keys (only with the tap active)

    /// Return true when the key was handled here (consume the event and suppress the system HUD).
    private var passedDown: Set<Int> = []

    /// A key passed to the system on key-down must also pass on key-up, or the system gets a "down" without an "up".
    private func route(key: MediaKeyTap.Key) -> Bool {
        let id = Int(key.code.rawValue)
        if !key.isDown { if passedDown.remove(id) != nil { return false } }
        let consumed = handle(key: key)
        if key.isDown && !consumed { passedDown.insert(id) }
        return consumed
    }

    private func handle(key: MediaKeyTap.Key) -> Bool {
        // Type disabled in "What to show": pass the key to the system with its own HUD.
        switch key.code {
        case .mute, .volumeUp, .volumeDown: if !Preferences.hudVolume { return false }
        case .brightnessUp, .brightnessDown: if !Preferences.hudBrightness { return false }
        }
        switch key.code {
        case .mute:
            guard SystemAudio.volume() != nil else { return false }
            guard key.isDown else { return true }
            let muted = !(SystemAudio.isMuted() ?? false)
            guard SystemAudio.setMuted(muted) else { return false }
            volumeChanged()
            return true
        case .volumeUp, .volumeDown:
            guard let v = SystemAudio.volume() else { return false }
            // Play the sound on release: once per press, even when the key is held.
            guard key.isDown else { VolumeFeedback.play(shift: key.shift); return true }
            let step: Float = key.fine ? 1.0 / 64 : 1.0 / 16
            let delta = key.code == .volumeUp ? step : -step
            if key.code == .volumeUp, SystemAudio.isMuted() == true { SystemAudio.setMuted(false) }
            // Snap to the step grid before adding, as macOS does.
            let snapped = (v / step).rounded() * step
            let target = min(max(snapped + delta, 0), 1)
            guard SystemAudio.setVolume(target) else { return false }
            // Actually mute at zero: some devices still let a little sound through at volume 0.
            if target == 0 { SystemAudio.setMuted(true) }
            volumeChanged(force: true)  // at the limit (100%/0%) the value stays the same, but the key was consumed: show it anyway
            return true
        case .brightnessUp, .brightnessDown:
            guard let b = DisplayBrightness.current() else { return false }
            guard key.isDown else { return true }
            let step: Float = key.fine ? 1.0 / 64 : 1.0 / 16
            let delta = key.code == .brightnessUp ? step : -step
            let snapped = (b / step).rounded() * step
            guard DisplayBrightness.set(snapped + delta) else { return false }
            let nb = DisplayBrightness.current() ?? snapped + delta
            lastBrightness = nb
            show(HUDEvent(kind: .brightness, value: Double(nb)))
            return true
        }
    }
}
