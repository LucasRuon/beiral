import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Screenshot options. Values live in app preferences (`Preferences.factory` provides the defaults).
protocol CaptureOption: RawRepresentable, CaseIterable, Identifiable, Hashable where RawValue == String, AllCases: RandomAccessCollection {
    var title: String { get }
}

extension CaptureOption {
    var id: String { rawValue }
}

enum CaptureFormat: String, CaptureOption {
    case png, jpeg, heic
    var title: String { rawValue.uppercased() }
    var fileExtension: String { self == .jpeg ? "jpg" : rawValue }
    var type: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .heic: .heic
        }
    }
}

enum CaptureShutter: String, CaptureOption {
    case system, shutter, grab, tink, pop
    var title: String {
        switch self {
        case .system: String(localized: "macOS Capture")
        case .shutter: String(localized: "Shutter")
        case .grab: String(localized: "Click")
        case .tink: "Tink"
        case .pop: "Pop"
        }
    }

    private static let folder = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/"

    /// Sounds bundled with macOS.
    @MainActor func play() {
        let sound: NSSound? = switch self {
        case .system: NSSound(contentsOfFile: Self.folder + "Screen Capture.aif", byReference: true)
        case .shutter: NSSound(contentsOfFile: Self.folder + "Shutter.aif", byReference: true)
        case .grab: NSSound(contentsOfFile: Self.folder + "Grab.aif", byReference: true)
        case .tink: NSSound(named: "Tink")
        case .pop: NSSound(named: "Pop")
        }
        (sound ?? NSSound(named: "Tink"))?.play()
    }
}

/// What appears behind a captured window.
enum WindowBackground: String, CaptureOption {
    case transparent, wallpaper, sunset, ocean, forest, graphite
    var title: String {
        switch self {
        case .transparent: String(localized: "Transparent")
        case .wallpaper: String(localized: "Wallpaper")
        case .sunset: String(localized: "Sunset")
        case .ocean: String(localized: "Ocean")
        case .forest: String(localized: "Forest")
        case .graphite: String(localized: "Graphite")
        }
    }
}

/// Text recognition language.
enum CaptureTextLanguage: String, CaptureOption {
    case auto, portuguese, english
    var title: String {
        switch self {
        case .auto: String(localized: "Automatic")
        case .portuguese: String(localized: "Portuguese")
        case .english: String(localized: "English")
        }
    }
    var codes: [String] {
        switch self {
        case .auto: ["pt-BR", "en-US"]
        case .portuguese: ["pt-BR"]
        case .english: ["en-US"]
        }
    }
}

enum QuickAccessSide: String, CaptureOption {
    case left, right
    var title: String { self == .left ? String(localized: "Left") : String(localized: "Right") }
}

enum QuickAccessTimeout: String, CaptureOption {
    case never, close, save
    var title: String {
        switch self {
        case .never: String(localized: "Stay on screen")
        case .close: String(localized: "Close by itself")
        case .save: String(localized: "Save and close")
        }
    }
}

/// What to do with the capture; `fromSettings` uses the Settings choices.
struct AfterCapture: Equatable {
    /// Copying alone needs no file: nothing is left on disk.
    var needsFile: Bool { quickAccess || save || tray || annotate || pin || !copy }

    var quickAccess = false
    var copy = false
    var save = false
    var tray = false
    /// Open the editor instead of the thumbnail.
    var annotate = false
    /// Pin on screen.
    var pin = false

    static func fromSettings(_ d: UserDefaults = .standard) -> AfterCapture {
        AfterCapture(quickAccess: d.bool(forKey: Pref.captureQuickAccess), copy: d.bool(forKey: Pref.captureCopy),
                     save: d.bool(forKey: Pref.captureSave), tray: d.bool(forKey: Pref.captureToTray), annotate: d.bool(forKey: Pref.captureAnnotate))
    }

    /// Notice text in the notch when no thumbnail is on screen.
    var summary: String {
        var done: [String] = []
        if copy { done.append(String(localized: "copied.capture", defaultValue: "copied")) }
        if save { done.append(String(localized: "saved.capture", defaultValue: "saved")) }
        if tray { done.append(String(localized: "in the Shelf")) }
        return done.isEmpty ? String(localized: "Captured") : done.joined(separator: ", ").capitalizingFirst
    }
}

private extension String {
    var capitalizingFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Where captures are written.
enum CaptureFolders {
    private static var testDirectory: URL? {
        let env = ProcessInfo.processInfo.environment
        guard env["BEIRAL_DEBUG"] != nil, let p = env["BEIRAL_DATA_DIR"] else { return nil }
        return URL(fileURLWithPath: p, isDirectory: true)
    }

    /// `~/Pictures/Beiral`, which does not require folder permission as Desktop would.
    static var standard: URL {
        if let testDirectory { return testDirectory.appendingPathComponent("Capturas", isDirectory: true) }
        return FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Beiral", isDirectory: true)
    }

    static func save(_ d: UserDefaults = .standard) -> URL {
        if testDirectory == nil, let p = d.string(forKey: Pref.captureFolder), !p.isEmpty {
            return URL(fileURLWithPath: p, isDirectory: true)
        }
        return standard
    }

    /// Unsaved captures: kept so they can be dragged and saved later. The capture is not saved yet: its file will be
    /// deleted after a few days.
    static func isTemporary(_ url: URL, in folder: URL = temporary) -> Bool {
        url.resolvingSymlinksInPath().path.hasPrefix(folder.resolvingSymlinksInPath().path + "/")
    }

    static var temporary: URL {
        if let testDirectory { return testDirectory.appendingPathComponent("captura-temporaria", isDirectory: true) }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Beiral/Capturas", isDirectory: true)
    }

    /// Deletes temporary files older than `days` days.
    static func cleanTemporary(in folder: URL = temporary, days: Int = 3, now: Date = Date()) {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let limit = now.addingTimeInterval(-Double(days) * 24 * 3600)
        for file in files {
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if date.map({ $0 < limit }) ?? false { try? fm.removeItem(at: file) }
        }
    }
}
