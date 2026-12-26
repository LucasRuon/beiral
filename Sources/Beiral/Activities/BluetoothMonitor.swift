import Foundation
import IOBluetooth
import CoreBluetooth
import SwiftUI

/// Mostra no notch quando fones, AirPods ou outros acessórios Bluetooth conectam.
@MainActor
final class BluetoothMonitor: NSObject, CBCentralManagerDelegate {
    static let shared = BluetoothMonitor()
    private var connectToken: IOBluetoothUserNotification?
    private var startedAt = Date.distantPast
    private var lastAnnounced: [String: Date] = [:]

    private var central: CBCentralManager?

    /// Registrar no IOBluetooth antes de o macOS ter a resposta da permissão trava a thread
    /// principal no aviso do sistema. Por isso só registra com a permissão concedida; sem
    /// resposta ainda, pede pelo CoreBluetooth (assíncrono) e registra quando chegar.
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

    /// O IOBluetooth avisa numa fila dele, não na principal: aqui só se lê o aparelho, e o resto passa para a principal.
    @objc private nonisolated func connected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        // Teclados, mouses e trackpads reconectam sozinhos ao acordar do repouso: não avisa periféricos de entrada.
        if device.deviceClassMajor == kBluetoothDeviceClassMajorPeripheral { return }
        let name = device.name
        let isAudio = device.deviceClassMajor == kBluetoothDeviceClassMajorAudio
        arrived(Arrival(address: device.addressString ?? name ?? "?", name: name ?? String(localized: "Bluetooth Device"),
                        symbol: Self.symbol(name: name ?? String(localized: "Bluetooth Device"), device: device), isAudio: isAudio))
    }

    struct Arrival: Sendable { var address, name, symbol: String; var isAudio: Bool }

    /// Pode ser chamada de qualquer fila.
    nonisolated func arrived(_ a: Arrival) {
        // A hora é a da chegada: a principal ocupada não pode fazer a rajada do registro parecer conexão nova.
        let now = Date()
        DispatchQueue.main.async { MainActor.assumeIsolated { self.handle(a, now: now) } }
    }

    private func handle(_ a: Arrival, now: Date) {
        // O sistema reenvia os dispositivos já conectados ao registrar: ignora a primeira rajada.
        guard now.timeIntervalSince(startedAt) > 3 else { return }
        // Só avisa pelo mesmo dispositivo a cada 60 s.
        if let last = lastAnnounced[a.address], now.timeIntervalSince(last) < 60 { return }
        lastAnnounced[a.address] = now
        connected(name: a.name, symbol: a.symbol, isAudio: a.isAudio)
    }

    /// Quando o aparelho foi anunciado pela última vez (para os testes).
    func announced(_ address: String) -> Date? { lastAnnounced[address] }

    private var batteryLookup: Task<Void, Never>?

    /// Segundos que o cartão dos fones fica aberto antes de recolher para os lados do notch.
    static let cardSeconds = 4

    /// Avisa na hora e completa com a bateria quando o macOS a informar (os fones levam alguns segundos).
    /// Fones ganham um cartão, que depois recolhe.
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
                // Você mandou embora (ou já sumiu): só volta na primeira leitura, para a bateria não ficar sem ser vista.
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
                         detail: battery?.summary ?? name,   // só a bateria: com o nome antes, o letreiro não chegava nela a tempo
                         progress: level.map { Double($0) / 100 }, priority: 50,
                         inlineDetail: battery?.summary ?? String(localized: "Connected"),
                         card: card ? .headset(battery) : nil),
            // O cartão é recolhido pelo relógio de `connected`; a sobra é só a rede de segurança.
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
