import CoreAudio
import Foundation

/// Leituras do CoreAudio usadas pela saída de áudio e pelo volume por app.
enum CoreAudioProperty {
    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func value<T: BitwiseCopyable>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T,
                                          scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        var a = address(selector, scope: scope)
        var v = initial
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var a = address(selector)
        var v: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr else { return nil }
        return v?.takeRetainedValue() as String?
    }

    static func objects(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var a = address(selector, scope: scope)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &list) == noErr else { return [] }
        return Array(list.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// Vigia uma propriedade na fila principal; solte o objeto devolvido para parar.
    static func listen(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                       element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                       onChange: @escaping @MainActor () -> Void) -> AudioListener? {
        var a = address(selector, scope: scope)
        a.mElement = element
        return AudioListener(id: id, address: a, onChange: onChange)
    }
}

/// Um observador do CoreAudio que de fato sai. A variante com bloco (`…ListenerBlock`) não serve no Swift: cada
/// passagem da closure vira um bloco novo, e o `Remove` não encontra o que foi registrado.
final class AudioListener: @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var handlers: [Int: @MainActor () -> Void] = [:]
    private nonisolated(unsafe) static var last = 0

    /// O CoreAudio chama numa thread dele e leva só o número: depois de solto, um aviso atrasado não acha ninguém.
    private static let proc: AudioObjectPropertyListenerProc = { _, _, _, data in
        let token = Int(bitPattern: data)
        DispatchQueue.main.async {
            lock.lock(); let handler = handlers[token]; lock.unlock()
            MainActor.assumeIsolated { handler?() }
        }
        return noErr
    }

    private let id: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let token: Int

    init?(id: AudioObjectID, address: AudioObjectPropertyAddress, onChange: @escaping @MainActor () -> Void) {
        self.id = id
        self.address = address
        Self.lock.lock()
        Self.last += 1
        token = Self.last
        Self.handlers[token] = onChange
        Self.lock.unlock()
        guard AudioObjectAddPropertyListener(id, &self.address, Self.proc, UnsafeMutableRawPointer(bitPattern: token)) == noErr
        else { return nil }
    }

    deinit {
        AudioObjectRemovePropertyListener(id, &address, Self.proc, UnsafeMutableRawPointer(bitPattern: token))
        Self.lock.lock(); Self.handlers[token] = nil; Self.lock.unlock()
    }
}

struct AudioOutput: Identifiable, Equatable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let transport: UInt32

    var symbol: String {
        let n = name.lowercased()
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods") { return "airpods" }
        return switch transport {
        case kAudioDeviceTransportTypeBuiltIn: n.contains("fone") || n.contains("headphone") ? "headphones" : "laptopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "headphones"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: "display"
        case kAudioDeviceTransportTypeAirPlay: "airplayaudio"
        default: "hifispeaker"
        }
    }

    /// Os aparelhos agregados do volume por app são nossos e não aparecem na lista.
    static let privatePrefix = "com.lucasruon.Beiral.volume."
}

/// Saídas de áudio do Mac e a troca da saída padrão. Não precisa de permissão. O AirPlay só entra na lista quando
/// o macOS já o expõe como aparelho (depois de escolhido uma vez no Centro de Controle).
@MainActor
final class AudioOutputs: ObservableObject {
    static let shared = AudioOutputs()

    @Published private(set) var devices: [AudioOutput] = []
    @Published private(set) var current: AudioObjectID = 0
    private var listeners: [AudioListener] = []
    private var viewers = 0

    func appear() {
        viewers += 1
        if listeners.isEmpty {
            let system = AudioObjectID(kAudioObjectSystemObject)
            listeners = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice].compactMap {
                CoreAudioProperty.listen(system, $0) { [weak self] in self?.refresh() }
            }
        }
        refresh()
    }

    func disappear() {
        viewers = max(viewers - 1, 0)
        if viewers == 0 { listeners = [] }
    }

    func refresh() {
        let list = Self.list()
        if devices != list { devices = list }
        let now = SystemAudio.defaultOutput
        if current != now { current = now }
    }

    func select(_ device: AudioOutput) {
        var id = device.id
        var a = CoreAudioProperty.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil,
                                   UInt32(MemoryLayout<AudioObjectID>.size), &id)
        refresh()
    }

    static func list() -> [AudioOutput] {
        CoreAudioProperty.objects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices).compactMap { id in
            guard !CoreAudioProperty.objects(id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput).isEmpty,
                  CoreAudioProperty.value(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, UInt32(0),
                                          scope: kAudioObjectPropertyScopeOutput) != 0,
                  CoreAudioProperty.value(id, kAudioDevicePropertyIsHidden, UInt32(0)) != 1,
                  let uid = CoreAudioProperty.string(id, kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix(AudioOutput.privatePrefix) else { return nil }
            return AudioOutput(id: id, uid: uid,
                               name: CoreAudioProperty.string(id, kAudioObjectPropertyName) ?? uid,
                               transport: CoreAudioProperty.value(id, kAudioDevicePropertyTransportType, UInt32(0)) ?? 0)
        }
    }
}
