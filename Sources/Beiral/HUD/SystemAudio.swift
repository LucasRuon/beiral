import CoreAudio
import AudioToolbox

/// Default audio output volume and mute (CoreAudio). No permission required.
enum SystemAudio {
    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeOutput,
                                element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static var defaultOutput: AudioObjectID {
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var a = address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id)
        return id
    }

    private static func getFloat(_ dev: AudioObjectID, _ sel: AudioObjectPropertySelector, element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> Float? {
        var a = address(sel, element: element)
        guard AudioObjectHasProperty(dev, &a) else { return nil }
        var v = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &v) == noErr else { return nil }
        return v
    }

    private static func setFloat(_ dev: AudioObjectID, _ sel: AudioObjectPropertySelector, element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain, _ value: Float) -> Bool {
        var a = address(sel, element: element)
        var settable = DarwinBoolean(false)
        guard AudioObjectHasProperty(dev, &a),
              AudioObjectIsPropertySettable(dev, &a, &settable) == noErr, settable.boolValue else { return false }
        var v = Float32(value)
        return AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &v) == noErr
    }

    /// Volume from 0 to 1 (devices without master volume use the average of channels 1 and 2).
    static func volume() -> Float? {
        let dev = defaultOutput
        if let v = getFloat(dev, kAudioHardwareServiceDeviceProperty_VirtualMainVolume) { return v }
        let l = getFloat(dev, kAudioDevicePropertyVolumeScalar, element: 1)
        let r = getFloat(dev, kAudioDevicePropertyVolumeScalar, element: 2)
        switch (l, r) {
        case let (l?, r?): return (l + r) / 2
        case let (l?, nil): return l
        case let (nil, r?): return r
        default: return nil
        }
    }

    @discardableResult
    static func setVolume(_ value: Float) -> Bool {
        let v = min(max(value, 0), 1)
        let dev = defaultOutput
        if setFloat(dev, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, v) { return true }
        let a = setFloat(dev, kAudioDevicePropertyVolumeScalar, element: 1, v)
        let b = setFloat(dev, kAudioDevicePropertyVolumeScalar, element: 2, v)
        return a || b
    }

    static func isMuted() -> Bool? {
        let dev = defaultOutput
        var a = address(kAudioDevicePropertyMute)
        guard AudioObjectHasProperty(dev, &a) else { return nil }
        var v = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &v) == noErr else { return nil }
        return v != 0
    }

    @discardableResult
    static func setMuted(_ muted: Bool) -> Bool {
        let dev = defaultOutput
        var a = address(kAudioDevicePropertyMute)
        var settable = DarwinBoolean(false)
        guard AudioObjectHasProperty(dev, &a),
              AudioObjectIsPropertySettable(dev, &a, &settable) == noErr, settable.boolValue else { return false }
        var v = UInt32(muted ? 1 : 0)
        return AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v) == noErr
    }

    // MARK: Observation

    @MainActor final class Observer {
        fileprivate var listeners: [AudioListener] = []
        fileprivate var systemListener: AudioListener?
        /// Without calling `stop`, the observer stays alive: the device change notification retains it.
        func stop() {
            listeners = []
            systemListener = nil
        }
    }

    /// Notify on the main queue when volume or mute changes, or the default device changes.
    @MainActor static func observe(onChange: @escaping @MainActor () -> Void,
                                   onDeviceChange: @escaping @MainActor () -> Void) -> Observer {
        let observer = Observer()

        @MainActor func attach() {
            observer.listeners = []
            let dev = defaultOutput
            guard dev != kAudioObjectUnknown else { return }
            let selectors: [(AudioObjectPropertySelector, AudioObjectPropertyElement)] = [
                (kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain),
                (kAudioDevicePropertyMute, kAudioObjectPropertyElementMain),
                (kAudioDevicePropertyVolumeScalar, 1),
                (kAudioDevicePropertyVolumeScalar, 2),
            ]
            for (sel, el) in selectors {
                var a = address(sel, element: el)
                guard AudioObjectHasProperty(dev, &a),
                      let l = CoreAudioProperty.listen(dev, sel, scope: kAudioObjectPropertyScopeOutput, element: el,
                                                       onChange: onChange) else { continue }
                observer.listeners.append(l)
            }
        }

        attach()
        observer.systemListener = CoreAudioProperty.listen(AudioObjectID(kAudioObjectSystemObject),
                                                           kAudioHardwarePropertyDefaultOutputDevice) {
            attach()
            onDeviceChange()
        }
        return observer
    }
}
