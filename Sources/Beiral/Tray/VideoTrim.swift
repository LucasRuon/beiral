import AppKit

/// The range selected in the trim editor, in seconds.
struct TrimRange: Equatable {
    /// Shortest range that can be saved.
    static let minimum: Double = 1

    private(set) var start: Double
    private(set) var end: Double
    let duration: Double

    init(duration: Double) {
        self.duration = max(duration, 0)
        start = 0
        end = self.duration
    }

    var length: Double { end - start }
    var isWhole: Bool { start < 0.05 && duration - end < 0.05 }
    // Tolerance accounts for floating-point arithmetic: (0.4 + 1) - 0.4 falls short of 1.
    var isValid: Bool { length >= min(Self.minimum, duration) - 0.001 && length > 0 }

    mutating func setStart(_ t: Double) { start = min(max(t, 0), max(end - Self.minimum, 0)) }
    mutating func setEnd(_ t: Double) { end = max(min(t, duration), min(start + Self.minimum, duration)) }

    /// "1:02.5" or "1:01:02.5", with the interface's decimal separator.
    static func label(_ t: Double, language: AppLanguage = .current) -> String {
        let tenths = Int((max(t, 0) * 10).rounded())
        let s = tenths / 10, h = s / 3600, m = s / 60 % 60
        let tail = String(format: "%02d", s % 60) + (language.locale.decimalSeparator ?? ".") + String(tenths % 10)
        return h > 0 ? "\(h):\(String(format: "%02d", m)):\(tail)" : "\(m):\(tail)"
    }
}

/// Trim using the installed `ffmpeg`. Never modify the original: save the clip as a new file beside it.
enum VideoTrimmer {
    enum Failure: LocalizedError {
        case noFFmpeg, failed
        var errorDescription: String? {
            switch self {
            case .noFFmpeg: String(localized: "Install ffmpeg to trim (brew install ffmpeg).")
            case .failed: String(localized: "ffmpeg couldn’t save the cut.")
            }
        }
    }

    static var ffmpeg: URL? { Tools.find("ffmpeg") }

    /// Write each trim to its own temporary folder here; only the finished file moves beside the original.
    nonisolated static let workRoot = FileManager.default.temporaryDirectory.appendingPathComponent("Beiral-corte", isDirectory: true)

    /// Re-encode with the Mac encoder (trim at the selected frame rather than the preceding keyframe).
    nonisolated static func arguments(source: URL, output: URL, start: Double, length: Double, videoBitrate: Int) -> [String] {
        func seconds(_ t: Double) -> String { String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), t) }
        return ["-nostdin", "-v", "error", "-ss", seconds(start), "-i", source.path, "-t", seconds(length),
                "-map", "0:v:0", "-map", "0:a:0?", "-c:v", "h264_videotoolbox", "-b:v", String(videoBitrate),
                "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", "-y", output.path]
    }

    /// Slightly above the original bitrate to avoid visible quality loss when re-encoding.
    nonisolated static func videoBitrate(bytes: Int64, duration: Double) -> Int {
        guard bytes > 0, duration > 0 else { return 8_000_000 }
        let total = Double(bytes) * 8 / duration
        return Int(min(max(total * 1.2, 1_000_000), 40_000_000))
    }

    nonisolated static func name(for source: URL) -> String {
        String(localized: "\(source.deletingPathExtension().lastPathComponent) (trimmed).mp4")
    }

    /// Save the clip beside the original (or in Downloads if its folder is not writable).
    static func export(_ source: URL, range: TrimRange, tool: URL? = ffmpeg,
                       started: (@Sendable (Process) -> Void)? = nil) async throws -> URL {
        guard let tool else { throw Failure.noFFmpeg }
        let fm = FileManager.default
        let work = workRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let output = work.appendingPathComponent("corte.mp4")
        let bytes = Int64((try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        let bitrate = videoBitrate(bytes: bytes, duration: range.duration)
        do {
            try await Tools.run(tool, arguments(source: source, output: output, start: range.start, length: range.length,
                                                videoBitrate: bitrate), failure: "corte", started: started)
        } catch { throw Failure.failed }
        try Task.checkCancellation()
        var folder = source.deletingLastPathComponent()
        if !fm.isWritableFile(atPath: folder.path) { folder = VideoFolder.downloads }
        guard let saved = TrayStore.place(name(for: source), in: folder, { TrayStore.copy(output, to: $0) }) else { throw Failure.failed }
        return saved
    }
}

/// The active trim, one at a time. Lives outside the window: closing it preserves the result or error and still
/// allows cancellation.
@MainActor
final class VideoExporter: ObservableObject {
    static let shared = VideoExporter()

    struct Request: Equatable { var source: URL; var range: TrimRange }
    enum State: Equatable {
        case idle
        case running(Request)
        case done(Request, URL)
        case failed(Request, String)
    }

    @Published private(set) var state = State.idle
    private var task: Task<Void, Never>?
    private var process: Process?
    /// Identify the current trim: a canceled trim finishing must not affect the next one.
    private var runID = 0
    private let history: VideoHistory
    private let pasteboard: NSPasteboard

    init(history: VideoHistory? = nil, pasteboard: NSPasteboard = .general) {
        self.history = history ?? .shared
        self.pasteboard = pasteboard
    }

    var isRunning: Bool { if case .running = state { true } else { false } }

    /// Quitting the app during trimming stops ffmpeg and deletes the partial file.
    func start() {
        VideoDownloader.removeStalePartials(in: VideoTrimmer.workRoot)
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                if let p = self.process, p.isRunning { kill(p.processIdentifier, SIGKILL) }
                try? FileManager.default.removeItem(at: VideoTrimmer.workRoot)
            }
        }
    }

    /// `false` if a trim is already running.
    @discardableResult
    func export(_ source: URL, range: TrimRange, copy: Bool) -> Bool {
        guard !isRunning else { return false }
        let request = Request(source: source, range: range)
        state = .running(request)
        runID += 1
        let run = runID
        // If you copy something else while the trim is being saved, do not overwrite it.
        let changes = pasteboard.changeCount
        task = Task {
            do {
                let file = try await VideoTrimmer.export(source, range: range) { process in
                    DispatchQueue.main.async { MainActor.assumeIsolated {
                        if self.runID == run { self.process = process } else { process.terminate() }
                    } }
                }
                guard runID == run else { return }
                let original = history.records.first { $0.path == source.path }
                history.add(VideoRecord(file: file, title: original.map { String(localized: "\($0.title) (trimmed)") }, site: original?.site))
                if copy, pasteboard.changeCount == changes { VideoClipboard.copy(file, to: pasteboard) }
                state = .done(request, file)
            } catch {
                guard runID == run else { return }
                state = .failed(request, error.localizedDescription)
            }
            process = nil
        }
        return true
    }

    func cancel() {
        guard isRunning else { return }
        runID += 1
        task?.cancel()
        if let process, process.isRunning { process.terminate() }
        process = nil
        state = .idle
    }
}
