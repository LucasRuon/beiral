import CoreAudio
import Foundation

/// CoreAudio queries used by audio output and per-app volume.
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

    /// Observe a property on the main queue; release the returned object to stop.
    static func listen(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                       element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                       onChange: @escaping @MainActor () -> Void) -> AudioListener? {
        var a = address(selector, scope: scope)
        a.mElement = element
        return AudioListener(id: id, address: a, onChange: onChange)
    }
}

/// A CoreAudio observer that can actually be removed. The block variant (`…ListenerBlock`) does not work in Swift:
/// each closure conversion creates a new block, so `Remove` cannot find the registered one.
final class AudioListener: @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var handlers: [Int: @MainActor () -> Void] = [:]
    private nonisolated(unsafe) static var last = 0

    /// CoreAudio calls on its own thread with only the number: after release, a late notification finds no recipient.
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

    /// Our per-app volume aggregate devices are excluded from the list.
    static let privatePrefix = "com.lucasruon.Beiral.volume."
}

/// Mac audio outputs and default output switching. No permission required. AirPlay appears only once macOS exposes
/// it as a device (after it has been selected once in Control Center).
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
