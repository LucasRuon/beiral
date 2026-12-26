import AppKit

/// Maximum download resolution. yt-dlp measures resolution by the shorter side (including portrait videos) and
/// picks the closest available if the requested resolution is missing.
enum VideoQuality: String, CaseIterable, Identifiable {
    case auto, p2160, p1440, p1080, p720, p480, p360
    var id: String { rawValue }
    var height: Int? {
        switch self {
        case .auto: nil
        case .p2160: 2160
        case .p1440: 1440
        case .p1080: 1080
        case .p720: 720
        case .p480: 480
        case .p360: 360
        }
    }
    var title: String { height.map { "\($0)p" + (converts ? String(localized: " (converts)") : "") } ?? String(localized: "automatic.feminine", defaultValue: "Automatic") }
    /// Above 1080p, YouTube only provides VP9 and AV1: `ffmpeg` converts to HEVC, which plays in any Mac app.
    var converts: Bool { (height ?? 0) > 1080 }
    /// Without `ffmpeg`, qualities requiring conversion are not offered.
    static func available(ffmpeg: Bool) -> [VideoQuality] { allCases.filter { ffmpeg || !$0.converts } }
}

/// Where downloaded videos are saved.
enum VideoFolder {
    static var downloads: URL { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }

    /// The chosen folder; fall back to Downloads if it is missing (disk disconnected or folder deleted).
    static func current(_ d: UserDefaults = .standard) -> URL {
        guard let path = d.string(forKey: Pref.videoFolder), !path.isEmpty else { return downloads }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue,
              FileManager.default.isWritableFile(atPath: path) else { return downloads }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func name(of folder: URL) -> String {
        folder.standardizedFileURL == downloads.standardizedFileURL ? String(localized: "Downloads") : folder.lastPathComponent
    }

    @MainActor static func choose(_ d: UserDefaults = .standard) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = current(d)
        panel.prompt = String(localized: "Choose")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        d.set(url.path, forKey: Pref.videoFolder)
    }
}

struct VideoRecord: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    /// Source website (nil for a trim saved from a file no longer in the list).
    var site: String?
    var path: String
    var size: Int64
    var date: Date

    var file: URL { URL(fileURLWithPath: path) }
    var exists: Bool { FileManager.default.fileExists(atPath: path) }

    init(file: URL, title: String? = nil, site: String? = nil, date: Date = Date()) {
        self.title = title.flatMap { $0.isEmpty ? nil : $0 } ?? file.deletingPathExtension().lastPathComponent
        self.site = site
        path = file.path
        size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        self.date = date
    }

    static func site(of url: URL) -> String? {
        let host = url.host?.lowercased().replacingOccurrences(of: "^(www|m)\\.", with: "", options: .regularExpression)
        return host == "youtu.be" ? "youtube.com" : host
    }

    /// "youtube.com · 12,3 MB · today".
    var summary: String {
        [site, size > 0 ? size.formatted(.byteCount(style: .file)) : nil, Self.when(date)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// "today", "yesterday", "2 days ago", in the interface language.
    static func when(_ date: Date, language: AppLanguage = .current) -> String {
        date.formatted(.relative(presentation: .named).locale(language.locale))
    }
}

/// Recent downloads and saved trims. Store file metadata only: never copy or delete the video.
@MainActor
final class VideoHistory: ObservableObject {
    static let shared = VideoHistory(file: TrayStore.supportDirectory.deletingLastPathComponent().appendingPathComponent("video-history.json"))
    nonisolated static let limit = 20

    @Published private(set) var records: [VideoRecord] = []
    private let file: URL

    init(file: URL) {
        self.file = file
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([VideoRecord].self, from: data) {
            records = saved
        }
    }

    /// Files still in place (a disconnected disk only hides entries; they return when it reconnects).
    var available: [VideoRecord] { records.filter(\.exists) }

    func add(_ record: VideoRecord) {
        records = [record] + records.filter { $0.path != record.path }
        if records.count > Self.limit { records.removeLast(records.count - Self.limit) }
        save()
    }

    func remove(_ record: VideoRecord) {
        records.removeAll { $0.id == record.id }
        save()
    }

    func clear() {
        records = []
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Names reveal what you watched: only your user account can read them.
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

/// The video file on the clipboard, ready to paste into Finder or a conversation.
enum VideoClipboard {
    @discardableResult
    static func copy(_ file: URL, to pasteboard: NSPasteboard = .general) -> Bool {
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        pasteboard.clearForOwnWrite()
        return pasteboard.writeObjects([file as NSURL])
    }
}
