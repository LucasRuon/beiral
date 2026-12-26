import Foundation
import IOBluetooth
import CoreBluetooth
import SwiftUI

/// Show headphone, AirPods and other Bluetooth accessory connections in the notch.
@MainActor
final class BluetoothMonitor: NSObject, CBCentralManagerDelegate {
    static let shared = BluetoothMonitor()
    private var connectToken: IOBluetoothUserNotification?
    private var startedAt = Date.distantPast
    private var lastAnnounced: [String: Date] = [:]

    private var central: CBCentralManager?

    /// Registering with IOBluetooth before macOS resolves permission blocks the main
    /// thread in the system prompt. Register only after permission is granted; while
    /// undecided, request through CoreBluetooth asynchronously and register after the response.
    func start() {
        guard connectToken == nil else { return }
        switch CBManager.authorization {
        case .allowedAlways: register()
        case .notDetermined: central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        default: break
        }
    }

    func stop() {
        connectToken?.unregister()
        connectToken = nil
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            if CBManager.authorization == .allowedAlways, UserDefaults.standard.bool(forKey: Pref.laBluetooth) { register() }
        }
    }

    private func register() {
        guard connectToken == nil else { return }
        startedAt = Date()
        connectToken = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(connected(_:device:)))
    }

    /// IOBluetooth notifies on its own queue: read only the device here, then dispatch the rest to the main queue.
    @objc private nonisolated func connected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        // Keyboards, mice and trackpads reconnect automatically after sleep: skip input peripherals.
        if device.deviceClassMajor == kBluetoothDeviceClassMajorPeripheral { return }
        let name = device.name
        let isAudio = device.deviceClassMajor == kBluetoothDeviceClassMajorAudio
        arrived(Arrival(address: device.addressString ?? name ?? "?", name: name ?? String(localized: "Bluetooth Device"),
                        symbol: Self.symbol(name: name ?? String(localized: "Bluetooth Device"), device: device), isAudio: isAudio))
    }

    struct Arrival: Sendable { var address, name, symbol: String; var isAudio: Bool }

    /// May be called from any queue.
    nonisolated func arrived(_ a: Arrival) {
        // Use arrival time: a busy main queue must not make the registration burst look like a new connection.
        let now = Date()
        DispatchQueue.main.async { MainActor.assumeIsolated { self.handle(a, now: now) } }
    }

    private func handle(_ a: Arrival, now: Date) {
        // The system resends connected devices on registration: ignore the initial burst.
        guard now.timeIntervalSince(startedAt) > 3 else { return }
        // Notify about the same device at most once every 60 s.
        if let last = lastAnnounced[a.address], now.timeIntervalSince(last) < 60 { return }
        lastAnnounced[a.address] = now
        connected(name: a.name, symbol: a.symbol, isAudio: a.isAudio)
    }

    /// When the device was last announced (for tests).
    func announced(_ address: String) -> Date? { lastAnnounced[address] }

    private var batteryLookup: Task<Void, Never>?

    /// Seconds the headphones card stays open before collapsing to the sides of the notch.
    static let cardSeconds = 4

    /// Notify immediately, then add battery levels when macOS reports them (headphones take a few seconds).
    /// Headphones get a card that later collapses.
    private func connected(name: String, symbol: String, isAudio: Bool) {
        batteryLookup?.cancel()
        let known = AccessoryBattery.headset(named: name)
        let card = isAudio && UserDefaults.standard.bool(forKey: Pref.bluetoothCard)
        announce(name: name, symbol: symbol, battery: known, card: card)
        batteryLookup = Task {
            var shown = known
            for second in 1...8 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                let now = AccessoryBattery.headset(named: name) ?? shown
                let collapses = card && second == Self.cardSeconds
                guard now != shown || collapses else { continue }
                // Dismissed or already hidden: reopen only on the first reading so the battery level is seen.
                if (shown != nil || collapses), !LiveActivityService.shared.visible.contains(where: { $0.id == "bluetooth" }) { return }
                shown = now
                announce(name: name, symbol: symbol, battery: now, card: card && second < Self.cardSeconds)
            }
        }
    }

    func announce(name: String, symbol: String, battery: AccessoryBattery.Headset? = nil, card: Bool = false) {
        guard LiveActivity.Kind.bluetooth.isAllowed(master: Preferences.liveActivitiesEnabled) else { return }
        let level = battery?.level
        LiveActivityService.shared.post(
            LiveActivity(id: "bluetooth", kind: .bluetooth, symbol: symbol,
                         tint: level.map(Self.tint) ?? .white, title: name,
                         detail: battery?.summary ?? name,   // Battery only: showing the name first kept the marquee from reaching the battery in time.
                         progress: level.map { Double($0) / 100 }, priority: 50,
                         inlineDetail: battery?.summary ?? String(localized: "Connected"),
                         card: card ? .headset(battery) : nil),
            // The `connected` clock collapses the card; the extra time is just a safety net.
            duration: card ? TimeInterval(Self.cardSeconds) + 1 : battery == nil ? 4.5 : 6)
    }

    static func tint(_ level: Int) -> Color { level <= 10 ? .red : level <= 20 ? .yellow : .green }

    private nonisolated static func symbol(name: String, device: IOBluetoothDevice) -> String {
        let n = name.lowercased()
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods") { return "airpods" }
        if n.contains("beats") { return "beats.headphones" }
        if n.contains("keyboard") || n.contains("teclado") { return "keyboard" }
        if n.contains("mouse") || n.contains("trackpad") { return "computermouse" }
        if device.deviceClassMajor == kBluetoothDeviceClassMajorAudio { return "headphones" }
        return "wave.3.right"
    }
}
