import Foundation
import IOKit.ps
import SwiftUI

/// Notify when the charger connects or disconnects, when the battery reaches 100%, and when it runs low
/// (each notice is enabled separately; the low battery threshold is adjustable).
@MainActor
final class BatteryMonitor {
    static let shared = BatteryMonitor()
    enum Event { case pluggedIn, unplugged, full, low }

    private var source: CFRunLoopSource?
    private var last: Reading?
    private var lowWarned = false

    func start() {
        guard source == nil else { return }
        // No battery (desktop): nothing to observe.
        guard Self.read() != nil else { return }
        last = Self.read().map { Reading(percent: $0.percent, onAC: $0.onAC, full: $0.full) }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let me = Unmanaged<BatteryMonitor>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { me.changed() }
        }, ctx).takeRetainedValue()
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
        source = src
    }

    func stop() {
        if let src = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .defaultMode) }
        source = nil
    }

    static func read() -> (percent: Int, onAC: Bool, charging: Bool, full: Bool)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            let onAC = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            let charging = (d[kIOPSIsChargingKey] as? Bool) ?? false
            let full = (d[kIOPSIsChargedKey] as? Bool) ?? false
            return (Int((Double(cur) / Double(max) * 100).rounded()), onAC, charging, full)
        }
        return nil
    }

    struct Reading: Equatable { var percent: Int; var onAC: Bool; var full = false }

    /// Notices triggered by the change from `prev` to `now`. `warned` prevents repeated low battery notices.
    nonisolated static func event(from prev: Reading, to now: Reading, low: Int, warned: inout Bool) -> Event? {
        if now.onAC || now.percent > low + 5 { warned = false }
        let weak = !now.onAC && now.percent <= low && !warned
        if weak { warned = true }
        if now.onAC != prev.onAC {
            // Disconnecting below the threshold shows the more informative low battery notice instead of "On Battery".
            return now.onAC ? .pluggedIn : weak ? .low : .unplugged
        }
        if now.onAC, now.full || now.percent >= 100, prev.percent < 100 { return .full }
        return weak ? .low : nil
    }

    /// This notice was requested.
    nonisolated static func isOn(_ e: Event, _ d: UserDefaults = .standard) -> Bool {
        let key = switch e {
        case .pluggedIn: Pref.batteryPlugged
        case .unplugged: Pref.batteryUnplugged
        case .full: Pref.batteryFull
        case .low: Pref.batteryLowWarn
        }
        return d.bool(forKey: key)
    }

    private func changed() {
        guard let now = Self.read() else { return }
        let reading = Reading(percent: now.percent, onAC: now.onAC, full: now.full)
        defer { last = reading }
        guard let prev = last,
              var e = Self.event(from: prev, to: reading, low: Preferences.batteryLow, warned: &lowWarned) else { return }
        // With low battery notices disabled, disconnecting still shows a notice.
        if e == .low, !Self.isOn(.low), prev.onAC != reading.onAC { e = .unplugged }
        if Self.isOn(e) { announce(e, percent: e == .full ? 100 : now.percent) }
    }

    func announce(_ e: Event, percent: Int) {
        let (symbol, tint, title, seconds): (String, Color, String, TimeInterval) = switch e {
        case .pluggedIn: ("bolt.fill", .green, String(localized: "Charging"), 4)
        case .unplugged: (Self.batterySymbol(percent), .white, String(localized: "On battery"), 3.5)
        case .full: ("battery.100percent", .green, String(localized: "Battery charged"), 5)
        case .low: ("battery.25percent", .red, String(localized: "Low battery"), 7)
        }
        LiveActivityService.shared.post(
            LiveActivity(id: "battery", kind: .battery, symbol: symbol, tint: tint, title: title,
                         detail: "\(percent)%", progress: nil, priority: e == .low ? 60 : 40),
            duration: seconds)
    }

    static func batterySymbol(_ p: Int) -> String {
        switch p {
        case ..<13: "battery.0percent"
        case ..<38: "battery.25percent"
        case ..<63: "battery.50percent"
        case ..<88: "battery.75percent"
        default: "battery.100percent"
        }
    }
}
