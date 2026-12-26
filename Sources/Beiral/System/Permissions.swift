import AppKit
import AVFoundation
import Contacts
import CoreBluetooth
import CoreLocation
import EventKit
import Speech

/// A macOS permission's state. `off` and `on` cover permissions the system does not let us query:
/// we can only report whether the feature is enabled in Beiral.
enum PermissionState: Equatable {
    case granted, denied, notAsked, on, off, unknown

    var title: String {
        switch self {
        case .granted: String(localized: "Granted")
        case .denied: String(localized: "Denied")
        case .notAsked: String(localized: "Not granted")
        case .on: String(localized: "Feature on")
        case .off: String(localized: "Feature off")
        case .unknown: String(localized: "macOS asks on first use")
        }
    }
}

/// What the row's button does.
enum PermissionAction: Equatable {
    case request(String), openSettings, none
}

/// Permissions Beiral uses. Nothing here requests access automatically: only a click does.
enum AppPermission: String, CaseIterable, Identifiable {
    case accessibility, fullDisk, screenAudio, calendar, reminders, contacts
    case bluetooth, location, downloads, camera, microphone, speech, automation

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accessibility: String(localized: "Accessibility")
        case .fullDisk: String(localized: "Full Disk Access")
        case .screenAudio: String(localized: "Screen & System Audio Recording")
        case .calendar: String(localized: "Calendar")
        case .reminders: String(localized: "Reminders")
        case .contacts: String(localized: "Contacts")
        case .bluetooth: String(localized: "Bluetooth")
        case .location: String(localized: "Location")
        case .downloads: String(localized: "Downloads Folder")
        case .camera: String(localized: "Camera")
        case .microphone: String(localized: "Microphone")
        case .speech: String(localized: "Speech Recognition")
        case .automation: String(localized: "Automation")
        }
    }

    var symbol: String {
        switch self {
        case .accessibility: "accessibility"
        case .fullDisk: "internaldrive"
        case .screenAudio: "waveform"
        case .calendar: "calendar"
        case .reminders: "checklist"
        case .contacts: "person.crop.circle"
        case .bluetooth: "headphones"
        case .location: "location"
        case .downloads: "arrow.down.circle"
        case .camera: "camera"
        case .microphone: "mic"
        case .speech: "text.bubble"
        case .automation: "gearshape.2"
        }
    }

    var why: String {
        switch self {
        case .accessibility: String(localized: "HUD: use the volume and brightness keys without the macOS HUD. Clipboard: paste directly into the app.")
        case .fullDisk: String(localized: "Messages: read the Messages app database, read-only.")
        case .screenAudio: String(localized: "Screen and window capture. Music: bars that follow the actual sound, and per-app volume.")
        case .calendar: String(localized: "Calendar: show and create events.")
        case .reminders: String(localized: "Calendar: show, create and complete reminders.")
        case .contacts: String(localized: "Messages: names instead of numbers.")
        case .bluetooth: String(localized: "Live Activities: tell you when headphones and AirPods connect.")
        case .location: String(localized: "Weather: the forecast where you are, with an approximate position.")
        case .downloads: String(localized: "Live Activities: download progress.")
        case .camera: String(localized: "Mirror (without recording) and the camera in screen recordings.")
        case .microphone: String(localized: "Voice Prompter, voice notes and screen recording.")
        case .speech: String(localized: "Voice Prompter, recognized on your Mac.")
        case .automation: String(localized: "Control Music and Spotify and send through Messages.")
        }
    }

    func title(for state: PermissionState) -> String {
        // Unknown only when no Messages database exists to try opening.
        if self == .fullDisk && state == .unknown { return String(localized: "Couldn’t check") }
        if self == .screenAudio && state == .denied { return String(localized: "Not granted") }
        return state.title
    }

    var settingsPane: String {
        switch self {
        case .accessibility: "Privacy_Accessibility"
        case .fullDisk: "Privacy_AllFiles"
        case .screenAudio: "Privacy_ScreenCapture"
        case .calendar: "Privacy_Calendars"
        case .reminders: "Privacy_Reminders"
        case .contacts: "Privacy_Contacts"
        case .bluetooth: "Privacy_Bluetooth"
        case .location: "Privacy_LocationServices"
        case .downloads: "Privacy_FilesAndFolders"
        case .camera: "Privacy_Camera"
        case .microphone: "Privacy_Microphone"
        case .speech: "Privacy_SpeechRecognition"
        case .automation: "Privacy_Automation"
        }
    }

    var settingsURL: URL { URL(string: "x-apple.systempreferences:com.apple.preference.security?\(settingsPane)")! }

    /// macOS will not prompt again after a permission is denied: open System Settings instead.
    func action(for state: PermissionState) -> PermissionAction {
        switch state {
        case .granted: .none
        case .denied: .openSettings
        case .unknown: .openSettings
        case .on: .openSettings
        case .off: .request(String(localized: "Turn On"))
        case .notAsked:
            switch self {
            // The user grants these two in the System Settings list.
            case .accessibility, .screenAudio: .request(String(localized: "Grant"))
            case .fullDisk: .openSettings
            default: .request(String(localized: "Allow"))
            }
        }
    }

    // MARK: State (querying never triggers a macOS prompt)

    @MainActor func state(_ d: UserDefaults = .standard) -> PermissionState {
        switch self {
        case .accessibility:
            HUDService.hasAccessibility
                ? Self.feature(on: (d.bool(forKey: Pref.hudEnabled) && d.bool(forKey: Pref.hudReplaceSystem))
                               || (d.bool(forKey: Pref.clipboardHistory) && d.bool(forKey: Pref.clipboardPasteDirect))) : .notAsked
        case .fullDisk: Self.diskState(path: NSString(string: "~/Library/Messages/chat.db").expandingTildeInPath)
        case .screenAudio:
            // macOS only returns yes or no and prompts once: after the first request, use Settings.
            SpectrumAnalyzer.hasPermission ? .granted
                : d.bool(forKey: Pref.screenAudioAsked) ? .denied : .notAsked
        case .calendar: Self.eventState(.event)
        case .reminders: Self.eventState(.reminder)
        case .contacts:
            switch CNContactStore.authorizationStatus(for: .contacts) {
            case .authorized, .limited: .granted
            case .notDetermined: .notAsked
            default: .denied
            }
        case .bluetooth:
            switch CBManager.authorization {
            case .allowedAlways: d.bool(forKey: Pref.laBluetooth) ? .granted : .off
            case .notDetermined: .notAsked
            default: .denied
            }
        case .location:
            switch LocationProvider.shared.authorization {
            case .notDetermined: .notAsked
            case .denied, .restricted: .denied
            // With a city selected, the feature is in use: the row does not offer to switch to the current location.
            default: Self.feature(on: d.bool(forKey: WidgetKind.weather.prefKey) && !(d.string(forKey: Pref.weatherSource) ?? "").isEmpty)
            }
        // Reading the folder to find out would itself trigger a macOS prompt.
        case .downloads: d.bool(forKey: Pref.laDownloads) && d.bool(forKey: Pref.liveActivities) ? .on : .off
        case .camera: Self.captureState(.video)
        case .microphone: Self.captureState(.audio)
        case .speech:
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: .granted
            case .notDetermined: .notAsked
            default: .denied
            }
        case .automation: .unknown
        }
    }

    /// Permission is useless with the feature disabled: the row offers to enable it.
    static func feature(on: Bool) -> PermissionState { on ? .granted : .off }

    /// `open` on a protected file fails without prompting; without the file, there is no way to tell.
    static func diskState(path: String) -> PermissionState {
        let fd = open(path, O_RDONLY | O_NONBLOCK)
        if fd >= 0 { close(fd); return .granted }
        return errno == EPERM || errno == EACCES ? .notAsked : .unknown
    }

    private static func eventState(_ type: EKEntityType) -> PermissionState {
        switch EKEventStore.authorizationStatus(for: type) {
        case .fullAccess: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    private static func captureState(_ type: AVMediaType) -> PermissionState {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    // MARK: Request

    @MainActor func request() {
        switch self {
        // The button promises the feature, not just permission: enable the option that uses it.
        case .accessibility:
            UserDefaults.standard.set(true, forKey: Pref.hudEnabled)
            UserDefaults.standard.set(true, forKey: Pref.hudReplaceSystem)
            if !HUDService.hasAccessibility { HUDService.requestAccessibility() }
        case .screenAudio:
            // Permission only: capture uses it too, and the spectrum has its own toggle in Settings > Music.
            if !SpectrumAnalyzer.hasPermission {
                UserDefaults.standard.set(true, forKey: Pref.screenAudioAsked)
                SpectrumAnalyzer.requestPermission()
            }
        case .calendar: CalendarService.shared.requestAccess()
        case .reminders: CalendarService.shared.requestReminderAccess()
        case .contacts: ContactNames.shared.request()
        case .bluetooth:
            // Enabling the notification triggers the permission request.
            UserDefaults.standard.set(true, forKey: Pref.liveActivities)
            UserDefaults.standard.set(true, forKey: Pref.laBluetooth)
            BluetoothMonitor.shared.start()
        case .location:
            UserDefaults.standard.set(true, forKey: WidgetKind.weather.prefKey)
            LocationProvider.shared.requestAuthorization()
            if WeatherService.shared.source == .none { WeatherService.shared.use(.current) }
        case .downloads:
            UserDefaults.standard.set(true, forKey: Pref.liveActivities)
            UserDefaults.standard.set(true, forKey: Pref.laDownloads)
        case .camera: Self.requestCapture(.video)
        case .microphone: Self.requestCapture(.audio)
        case .speech: Self.requestSpeech()
        case .fullDisk, .automation: NSWorkspace.shared.open(settingsURL)
        }
    }

    // Outside MainActor: completion blocks arrive on another queue.
    private nonisolated static func requestCapture(_ type: AVMediaType) {
        AVCaptureDevice.requestAccess(for: type) { _ in }
    }

    private nonisolated static func requestSpeech() {
        SFSpeechRecognizer.requestAuthorization { _ in }
    }
}
