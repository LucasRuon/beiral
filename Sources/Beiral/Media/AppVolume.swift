import AppKit
import CoreAudio

/// An app playing audio (or with adjusted volume), along with its audio processes.
struct AudioApp: Identifiable, Equatable {
    let id: String
    let name: String
    var objects: [AudioObjectID]
    var playing: Bool
    /// Devices (UIDs) on which the app is playing.
    var devices: [String] = []
}

/// "System Audio Recording" permission. No public API can query it, and muting an app without it would leave the
/// app silent; query private TCC instead. If it disappears, per-app volume becomes unavailable.
enum AudioCapturePermission {
    enum Status { case granted, denied, notAsked, unavailable }

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @convention(block) (Bool) -> Void) -> Void
    private nonisolated(unsafe) static let library = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_NOW)
    private static let service = "kTCCServiceAudioCapture" as CFString

    static var status: Status {
        guard let library, let symbol = dlsym(library, "TCCAccessPreflight") else { return .unavailable }
        return switch unsafeBitCast(symbol, to: Preflight.self)(service, nil) {
        case 0: .granted
        case 1: .denied
        default: .notAsked
        }
    }

    static func request(_ done: @escaping @MainActor (Bool) -> Void) {
        guard let library, let symbol = dlsym(library, "TCCAccessRequest") else {
            DispatchQueue.main.async { MainActor.assumeIsolated { done(false) } }
            return
        }
        unsafeBitCast(symbol, to: Request.self)(service, nil) { granted in
            DispatchQueue.main.async { MainActor.assumeIsolated { done(granted) } }
        }
    }
}

/// Per-app volume. Only apps playing below 100% have taps: at 100%, audio bypasses Beiral, and permission is
/// requested only on the first adjustment.
@MainActor
final class AppVolumeService: ObservableObject {
    static let shared = AppVolumeService()

    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var volumes: [String: Double]
    @Published private(set) var permission = AudioCapturePermission.Status.notAsked
    /// Apps for which a tap could not be created.
    @Published private(set) var failed: Set<String> = []

    private let defaults: UserDefaults
    private var taps: [String: AppTap] = [:]
    private var listeners: [AudioListener] = []
    private var processListeners: [AudioObjectID: [AudioListener]] = [:]
    private var teardowns: [String: DispatchWorkItem] = [:]
    private var viewers = 0
    private var requesting = false
    private var settingsObserver: Any?
    private var enabled = true

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        volumes = Self.parse(defaults.dictionary(forKey: Pref.appVolumes))
    }

    nonisolated static func parse(_ saved: [String: Any]?) -> [String: Double] {
        (saved ?? [:]).compactMapValues { ($0 as? NSNumber)?.doubleValue }
            .filter { $0.value >= 0 && $0.value < 1 }
    }

    /// The slider is linear but hearing is not: gain follows the square.
    nonisolated static func gain(for volume: Double) -> Float { Float(min(max(volume, 0), 1) * min(max(volume, 0), 1)) }

    /// Apps shown in the widget: those playing or with an adjustment, sorted by name.
    nonisolated static func listed(_ apps: [AudioApp], volumes: [String: Double]) -> [AudioApp] {
        apps.filter { $0.playing || volumes[$0.id] != nil }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var visible: [AudioApp] { Self.listed(apps, volumes: volumes) }

    func volume(of id: String) -> Double { volumes[id] ?? 1 }

    /// At launch: saved adjustments take effect as soon as the apps play.
    func start() {
        enabled = WidgetKind.volume.isEnabled
        // Disabling the widget must not leave an app turned down without a visible control.
        settingsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.enabled != WidgetKind.volume.isEnabled else { return }
                self.enabled.toggle()
                self.apply()
            }
        }
        if !volumes.isEmpty { watch() }
    }

    /// Where to return audio: the default output if the app uses it; otherwise, its selected device.
    nonisolated static func output(for devices: [String], default fallback: String, known: Set<String>) -> String {
        devices.contains(fallback) ? fallback : devices.first(where: known.contains) ?? fallback
    }

    func appear() {
        viewers += 1
        permission = AudioCapturePermission.status
        watch()
    }

    func disappear() {
        viewers = max(viewers - 1, 0)
        if viewers == 0 && volumes.isEmpty { unwatch() }
    }

    func setVolume(_ value: Double, for id: String) {
        let v = min(max(value, 0), 1)
        volumes[id] = v >= 0.995 ? nil : v
        defaults.set(volumes, forKey: Pref.appVolumes)
        failed.remove(id)
        permission = AudioCapturePermission.status
        if permission == .notAsked && volumes[id] != nil && !requesting {
            requesting = true
            AudioCapturePermission.request { [weak self] _ in
                guard let self else { return }
                self.requesting = false
                self.permission = AudioCapturePermission.status
                self.apply()
            }
        }
        apply()
    }

    // MARK: Processos

    private func watch() {
        if listeners.isEmpty {
            let system = AudioObjectID(kAudioObjectSystemObject)
            listeners = [
                CoreAudioProperty.listen(system, kAudioHardwarePropertyProcessObjectList) { [weak self] in self?.refresh() },
                CoreAudioProperty.listen(system, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in self?.apply() },
            ].compactMap { $0 }
        }
        refresh()
    }

    private func unwatch() {
        listeners = []
        processListeners = [:]
        apps = []
    }

    private func refresh() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let objects = CoreAudioProperty.objects(system, kAudioHardwarePropertyProcessObjectList)
        processListeners = processListeners.filter { objects.contains($0.key) }
        let uids = Dictionary(AudioOutputs.list().map { ($0.id, $0.uid) }, uniquingKeysWith: { a, _ in a })
        var found: [String: AudioApp] = [:]
        for object in objects {
            guard let pid = CoreAudioProperty.value(object, kAudioProcessPropertyPID, pid_t(0)), pid > 0,
                  let app = Self.owner(of: pid), let bundle = app.bundleIdentifier else { continue }
            if processListeners[object] == nil {
                processListeners[object] = [
                    CoreAudioProperty.listen(object, kAudioProcessPropertyIsRunningOutput) { [weak self] in self?.refresh() },
                    CoreAudioProperty.listen(object, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput) { [weak self] in self?.refresh() },
                ].compactMap { $0 }
            }
            let playing = CoreAudioProperty.value(object, kAudioProcessPropertyIsRunningOutput, UInt32(0)) == 1
            var entry = found[bundle] ?? AudioApp(id: bundle, name: app.localizedName ?? bundle, objects: [], playing: false)
            entry.objects.append(object)
            entry.playing = entry.playing || playing
            if playing {
                let used = CoreAudioProperty.objects(object, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput)
                entry.devices += used.compactMap { uids[$0] }.filter { !entry.devices.contains($0) }
            }
            found[bundle] = entry
        }
        let list = found.values.sorted { $0.id < $1.id }
        if apps != list { apps = list }
        apply()
    }

    private typealias Responsible = @convention(c) (pid_t) -> pid_t
    private static let responsible: Responsible? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: Responsible.self) }

    /// The app that owns the process (Safari and Chrome play audio through helper processes). Exclude Beiral itself.
    private static func owner(of pid: pid_t) -> NSRunningApplication? {
        let parent = responsible?(pid) ?? pid
        let app = NSRunningApplication(processIdentifier: parent > 0 ? parent : pid) ?? NSRunningApplication(processIdentifier: pid)
        guard let app, app.processIdentifier != getpid(), pid != getpid(), app.activationPolicy != .prohibited else { return nil }
        return app
    }

    // MARK: Taps

    private func apply() {
        let outputUID = CoreAudioProperty.string(SystemAudio.defaultOutput, kAudioDevicePropertyDeviceUID)
        let allowed = enabled && !volumes.isEmpty && AudioCapturePermission.status == .granted
        let known = Set(AudioOutputs.list().map(\.uid))
        var wanted = Set<String>()
        for app in apps {
            guard allowed, let fallback = outputUID, let volume = volumes[app.id] else { continue }
            // Paused apps do not report a device: use the existing tap's device.
            let outputUID = app.playing ? Self.output(for: app.devices, default: fallback, known: known)
                                        : taps[app.id]?.outputUID ?? fallback
            let current = taps[app.id].flatMap { $0.objects == app.objects && $0.outputUID == outputUID ? $0 : nil }
            if !app.playing {
                // On pause, keep the tap for a few seconds to avoid a brief burst at full volume on resume.
                if let current { current.gain = Self.gain(for: volume); wanted.insert(app.id); scheduleTeardown(app.id) }
                continue
            }
            teardowns.removeValue(forKey: app.id)?.cancel()
            wanted.insert(app.id)
            if let current {
                current.gain = Self.gain(for: volume)
            } else {
                taps[app.id] = nil   // remove the old tap first: two taps on the same app would add their audio together
                taps[app.id] = AppTap(objects: app.objects, outputUID: outputUID, gain: Self.gain(for: volume))
                if taps[app.id] == nil { failed.insert(app.id) } else { failed.remove(app.id) }
            }
        }
        for id in taps.keys where !wanted.contains(id) {
            taps[id] = nil
            teardowns.removeValue(forKey: id)?.cancel()
        }
    }

    private func scheduleTeardown(_ id: String) {
        guard teardowns[id] == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.teardowns[id] = nil
                if self?.apps.first(where: { $0.id == id })?.playing != true { self?.taps[id] = nil }
            }
        }
        teardowns[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }
}
