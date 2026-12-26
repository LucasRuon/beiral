import AppKit
import AVFoundation
import Darwin
import SwiftUI

extension Notification.Name {
    /// Request opening the notch in the Shelf area.
    static let beiralShowTray = Notification.Name("beiral.showTray")
}

/// Watch the clipboard: copying a video link (YouTube, etc.) offers to download it on the Shelf. Downloads use
/// `yt-dlp` already installed on the Mac (Beiral neither bundles nor installs anything).
@MainActor
final class VideoDownloader: ObservableObject {
    static let shared = VideoDownloader()

    enum Phase: Equatable {
        case offer
        case downloading(Double?)
        case done(URL)
        case failed(String)
    }
    struct Job: Equatable { var url: URL; var phase: Phase; var title: String? = nil; var converting = false }

    @Published private(set) var job: Job?

    nonisolated private static let hosts = ["youtube.com", "youtu.be", "vimeo.com", "tiktok.com", "instagram.com",
                                "x.com", "twitter.com", "facebook.com", "fb.watch", "reddit.com", "twitch.tv", "dailymotion.com"]

    private var timer: Timer?
    private var started = false
    private var lastChange = NSPasteboard.general.changeCount
    private var process: Process?
    private var activityID = "videodl"
    /// Identify the current download: a canceled process finishing must not complete the next download.
    private var runID = 0

    /// Path to yt-dlp, if installed.
    static var ytdlp: URL? {
        let home = NSHomeDirectory()
        for p in ["/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp", "\(home)/.local/bin/yt-dlp", "/usr/bin/yt-dlp"]
        where FileManager.default.isExecutableFile(atPath: p) { return URL(fileURLWithPath: p) }
        return nil
    }

    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncTimer() }
        }
        syncTimer()
        // Quitting the app during a download stops yt-dlp and removes its partial files.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let p = self.process, p.isRunning else { return }
                // The app is quitting: there is no time to wait for yt-dlp and its ffmpeg to exit on their own.
                for pid in Self.processTree(p.processIdentifier) { kill(pid, SIGKILL) }
                if let d = self.partialDir { try? FileManager.default.removeItem(at: d) }
            }
        }
        // Detect yt-dlp installed while the app was open when switching from Terminal to another app.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.timer == nil { self?.syncTimer() } }
        }
        DispatchQueue.global(qos: .utility).async { Self.removeStalePartials(in: Self.partialsRoot) }
    }

    /// Beiral just wrote to the clipboard (history): this is not a newly copied link.
    func ignoreCurrentPasteboard() { lastChange = NSPasteboard.general.changeCount }

    /// Watch the clipboard only when enabled and yt-dlp is installed (avoid unnecessary app wakeups).
    private func syncTimer() {
        guard AppModule.tray.isOn(), UserDefaults.standard.bool(forKey: Pref.trayVideoDownload), Self.ytdlp != nil else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        // Ignore anything copied while disabled.
        lastChange = NSPasteboard.general.changeCount
        let t = Timer(timeInterval: 0.8, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// The process and all descendants (yt-dlp's ffmpeg). Read before signaling: orphaned processes can no longer be
    /// found.
    nonisolated static func processTree(_ pid: pid_t) -> [pid_t] {
        var children = [pid_t](repeating: 0, count: 256)
        let size = Int32(children.count * MemoryLayout<pid_t>.stride)
        _ = proc_listchildpids(pid, &children, size)
        return [pid] + children.filter { $0 > 0 }.flatMap { processTree($0) }
    }

    /// Each download keeps partial files (`.part`, `.ytdl`, separate tracks) in its own temporary folder; only the
    /// finished file goes to Downloads. Delete the folder on cancellation or failure.
    nonisolated static let partialsRoot = FileManager.default.temporaryDirectory.appendingPathComponent("Beiral-video", isDirectory: true)
    private var partialDir: URL?

    /// Leftovers from a run that died without cleanup (unchanged for more than a day).
    nonisolated static func removeStalePartials(in root: URL, olderThan age: TimeInterval = 86400) {
        let fm = FileManager.default
        for d in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let m = (try? d.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantFuture
            if Date().timeIntervalSince(m) > age { try? fm.removeItem(at: d) }
        }
    }

    nonisolated static func arguments(url: URL, output: URL, partials: URL, quality: VideoQuality = .auto,
                                      ffmpeg: URL? = nil) -> [String] {
        // Best resolution the Mac plays without conversion (H.264 + AAC in MP4). For a chosen quality, `res` sorting
        // selects it or the closest available. Include quality in the filename: otherwise yt-dlp would find a previously
        // downloaded resolution and skip downloading again.
        let limit = quality.height.map { ["-S", "res:\($0)"] } ?? []
        let suffix = quality.height.map { " \($0)p" } ?? ""
        // Above 1080p, allow any codec: convert formats the Mac cannot play after the download finishes.
        let format = quality.converts ? "bv*+ba/b" : "bv*[vcodec^=avc1]+ba[acodec^=mp4a]/b[ext=mp4]/b"
        // Use the same `ffmpeg` the app found, even outside the PATH passed to yt-dlp.
        let location = ffmpeg.map { ["--ffmpeg-location", $0.path] } ?? []
        return ["-f", format] + limit + location + ["--merge-output-format", "mp4",
         "--no-playlist", "--newline", "--no-quiet", "--progress", "--progress-template", "PCT:%(progress._percent_str)s",
         "--print", "after_move:TITLE:%(title)s", "--print", "after_move:FILE:%(filepath)s",
         "-P", "home:" + output.path, "-P", "temp:" + partials.path,
         "-o", "%(title).120B [%(id).64B]\(suffix).%(ext)s", url.absoluteString]
    }

    enum OutputLine: Equatable { case progress(Double), title(String), file(URL) }
    /// A yt-dlp line in the format requested by `arguments`.
    nonisolated static func parse(_ line: String) -> OutputLine? {
        if line.hasPrefix("PCT:") {
            let v = line.dropFirst(4).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")
            return Double(v).map { .progress($0 / 100) }
        }
        if line.hasPrefix("TITLE:") { return .title(String(line.dropFirst(6))) }
        if line.hasPrefix("FILE:") { return .file(URL(fileURLWithPath: String(line.dropFirst(5)))) }
        return nil
    }

    nonisolated static func isVideoLink(_ s: String) -> URL? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.contains(" "), !t.contains("\n"), let u = URL(string: t), u.scheme == "http" || u.scheme == "https",
              let host = u.host?.lowercased() else { return nil }
        guard hosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return nil }
        // Only links to ONE video (profiles, home pages, and feeds do not open the notch).
        let path = u.path.lowercased()
        let parts = path.split(separator: "/").map(String.init)
        func h(_ d: String) -> Bool { host == d || host.hasSuffix("." + d) }
        let ok: Bool
        if h("youtu.be") { ok = parts.count == 1 }
        else if h("youtube.com") { ok = path == "/watch" && u.query?.contains("v=") == true || ["shorts", "live", "embed"].contains(parts.first ?? "") && parts.count >= 2 }
        else if h("vimeo.com") { ok = parts.last.map { !$0.isEmpty && $0.allSatisfy(\.isNumber) } ?? false }
        else if h("tiktok.com") { ok = parts.contains("video") || host.hasPrefix("vm.") || host.hasPrefix("vt.") }
        else if h("instagram.com") { ok = ["p", "reel", "reels", "tv"].contains(parts.first ?? "") && parts.count >= 2 }
        else if h("x.com") || h("twitter.com") { ok = parts.count >= 3 && parts[1] == "status" }
        else if h("facebook.com") { ok = path.contains("/videos/") || parts.first == "watch" && u.query != nil || parts.first == "reel" }
        else if h("fb.watch") { ok = parts.count == 1 }
        else if h("reddit.com") { ok = parts.contains("comments") }
        else if h("twitch.tv") { ok = parts.contains("videos") || parts.contains("clip") || host.hasPrefix("clips.") }
        else if h("dailymotion.com") { ok = parts.first == "video" }
        else { ok = false }
        return ok ? u : nil
    }

    private func check() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChange else { return }
        lastChange = pb.changeCount
        guard UserDefaults.standard.bool(forKey: Pref.trayVideoDownload), Self.ytdlp != nil else { return }
        // Copied from a password manager (concealed/transient): do not even read the contents.
        let types = Set(pb.types?.map(\.rawValue) ?? [])
        if !types.isDisjoint(with: ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword"]) { return }
        guard let s = pb.string(forType: .string), s.count < 2048, let url = Self.isVideoLink(s) else { return }
        offer(url)
    }

    /// Offer to download the link (copied or dropped onto the Shelf). Do not replace an active download.
    private func offer(_ url: URL) {
        if case .downloading = job?.phase { return }
        job = Job(url: url, phase: .offer)
        NotificationCenter.default.post(name: .beiralShowTray, object: nil)
    }

    /// A `.webloc` just created on the Shelf from a dropped link. Keep the link; if it points to a video, the card
    /// offers a download.
    func offer(droppedLink file: URL) {
        guard UserDefaults.standard.bool(forKey: Pref.trayVideoDownload), Self.ytdlp != nil,
              let url = Self.videoLink(inWebloc: file) else { return }
        offer(url)
    }

    nonisolated static func videoLink(inWebloc file: URL) -> URL? {
        guard file.pathExtension.lowercased() == "webloc", let data = try? Data(contentsOf: file),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String],
              let link = plist["URL"] else { return nil }
        return isVideoLink(link)
    }

    func dismiss() {
        if case .downloading = job?.phase { return }
        withAnimation { job = nil }
    }

    func cancel() {
        runID += 1
        if let p = process, p.isRunning {
            // SIGINT lets yt-dlp and ffmpeg exit cleanly; kill anything still running after 5 s.
            let pids = Self.processTree(p.processIdentifier)
            for pid in pids { kill(pid, SIGINT) }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) {
                for pid in pids where kill(pid, 0) == 0 { kill(pid, SIGKILL) }
            }
        }
        process = nil
        LiveActivityService.shared.remove(activityID)
        withAnimation { job = nil }
    }

    func download() {
        guard let job, let tool = Self.ytdlp else { return }
        let url = job.url
        self.job = Job(url: url, phase: .downloading(nil))
        let outDir = VideoFolder.current()
        let ffmpeg = VideoTrimmer.ffmpeg
        let quality = Self.usable(VideoQuality(rawValue: UserDefaults.standard.string(forKey: Pref.videoQuality) ?? "") ?? .auto,
                                  ffmpeg: ffmpeg != nil)

        let p = Process()
        p.executableURL = tool
        let partials = Self.partialsRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: partials, withIntermediateDirectories: true)
        partialDir = partials
        p.arguments = Self.arguments(url: url, output: outDir, partials: partials, quality: quality, ffmpeg: ffmpeg)
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let box = OutputBox()
        runID += 1
        let run = runID
        // Read each pipe to EOF on its own thread, buffering lines; check the result only after both reach EOF (the FILE:
        // line is last and used to be lost in a race).
        let group = DispatchGroup()
        func drain(_ pipe: Pipe, line: @escaping @Sendable (String) -> Void) {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                var pending = Data()
                while true {
                    let chunk = pipe.fileHandleForReading.availableData
                    if chunk.isEmpty { break }
                    pending.append(chunk)
                    while let nl = pending.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                        line(String(decoding: pending[pending.startIndex..<nl], as: UTF8.self))
                        pending.removeSubrange(pending.startIndex...nl)
                    }
                }
                if !pending.isEmpty { line(String(decoding: pending, as: UTF8.self)) }
                group.leave()
            }
        }
        drain(out) { line in
            switch Self.parse(line) {
            case .progress(let f): DispatchQueue.main.async { MainActor.assumeIsolated { if self.runID == run { self.progress(f) } } }
            case .title(let t): box.set(title: t)
            case .file(let u): box.set(file: u)
            case nil: break
            }
        }
        drain(err) { line in box.append(error: line + "\n") }
        p.terminationHandler = { proc in
            let ok = proc.terminationStatus == 0
            DispatchQueue.global(qos: .utility).async {
                group.wait()
                // Both pipes closed: neither yt-dlp nor its ffmpeg writes here anymore.
                try? FileManager.default.removeItem(at: partials)
                let file = box.file
                let title = box.title
                let msg = box.error.split(whereSeparator: \.isNewline).last.map(String.init) ?? String(localized: "The download failed")
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard self.runID == run else { return }
                    if ok, let file, quality.converts { self.checkCodec(file, title: title, run: run) }
                    else { self.finish(ok: ok, file: file, title: title, error: msg) }
                } }
            }
        }
        do { try p.run(); process = p } catch {
            try? FileManager.default.removeItem(at: partials)
            finish(ok: false, file: nil, title: nil, error: error.localizedDescription)
            return
        }
        post(progress: nil, detail: String(localized: "Downloading"))
    }

    private func progress(_ f: Double) {
        guard case .downloading = job?.phase else { return }
        job?.phase = .downloading(f)
        post(progress: f, detail: "\(Int((f * 100).rounded()))%")
    }

    /// Without `ffmpeg`, merging or converting above 1080p is unavailable.
    nonisolated static func usable(_ quality: VideoQuality, ffmpeg: Bool) -> VideoQuality {
        quality.converts && !ffmpeg ? .p1080 : quality
    }

    /// H.264 and HEVC play in any Mac app. `nil`: AVFoundation could not even read the file (WebM).
    nonisolated static func playsNatively(_ codec: FourCharCode?) -> Bool {
        codec.map { [kCMVideoCodecType_H264, kCMVideoCodecType_HEVC, FourCharCode(0x68657631) /* hev1 */].contains($0) } ?? false
    }

    nonisolated static func videoCodec(of file: URL) async -> FourCharCode? {
        guard let track = try? await AVURLAsset(url: file).loadTracks(withMediaType: .video).first,
              let format = try? await track.load(.formatDescriptions).first else { return nil }
        return CMFormatDescriptionGetMediaSubType(format)
    }

    private func checkCodec(_ file: URL, title: String?, run: Int) {
        process = nil
        Task {
            let codec = await Self.videoCodec(of: file)
            guard runID == run else { return }
            if Self.playsNatively(codec) { finish(ok: true, file: file, title: title, error: "") }
            else { convert(file, title: title, run: run) }
        }
    }

    /// Convert to HEVC in a temporary folder; remove the download only after the converted file is beside it.
    /// Cancellation or failure leaves the downloaded file intact.
    private func convert(_ file: URL, title: String?, run: Int) {
        let work = Self.partialsRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        partialDir = work
        let output = work.appendingPathComponent("convertido.mp4")
        let p = Process()
        p.executableURL = VideoTrimmer.ffmpeg
        p.arguments = Self.conversionArguments(input: file, output: output)
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { proc in
            let ok = proc.terminationStatus == 0
            DispatchQueue.main.async { MainActor.assumeIsolated {
                let current = self.runID == run
                DispatchQueue.global(qos: .utility).async {
                    let done = current && ok ? Self.replace(file, with: output) : nil
                    try? FileManager.default.removeItem(at: work)
                    DispatchQueue.main.async { MainActor.assumeIsolated {
                        guard self.runID == run else { return }
                        self.finish(ok: done != nil, file: done, title: title,
                                    error: String(localized: "The conversion failed; the video stayed as it came in \(VideoFolder.name(of: file.deletingLastPathComponent()))."))
                    } }
                }
            } }
        }
        do { try p.run(); process = p } catch {
            try? FileManager.default.removeItem(at: work)
            finish(ok: false, file: nil, title: title, error: error.localizedDescription)
            return
        }
        converting()
    }

    nonisolated static func conversionArguments(input: URL, output: URL) -> [String] {
        ["-nostdin", "-y", "-i", input.path, "-map", "0:v:0", "-map", "0:a:0?",
         "-c:v", "hevc_videotoolbox", "-q:v", "60", "-tag:v", "hvc1", "-c:a", "aac", "-movflags", "+faststart", output.path]
    }

    /// Replace the download with the converted file (with an .mp4 extension). Return the final path; `nil` deletes
    /// nothing.
    nonisolated static func replace(_ original: URL, with converted: URL) -> URL? {
        let fm = FileManager.default
        let folder = original.deletingLastPathComponent()
        let name = original.deletingPathExtension().lastPathComponent + ".mp4"
        // First move to the same folder (possibly on another disk), using an available name.
        let beside = TrayStore.freeURL(for: name, in: folder)
        guard (try? fm.moveItem(at: converted, to: beside)) != nil else { return nil }
        try? fm.removeItem(at: original)
        let target = folder.appendingPathComponent(name)
        if beside == target || fm.fileExists(atPath: target.path) { return beside }
        return (try? fm.moveItem(at: beside, to: target)) != nil ? target : beside
    }

    /// Conversion does not report progress: replace the ring with text.
    private func converting() {
        guard case .downloading = job?.phase else { return }
        job?.converting = true
        job?.phase = .downloading(nil)
        post(progress: nil, detail: String(localized: "Converting"))
    }

    private func post(progress: Double?, detail: String) {
        LiveActivityService.shared.post(LiveActivity(id: activityID, kind: .videoDownload, symbol: "arrow.down.circle",
                                                     title: String(localized: "Video"), detail: detail, progress: progress, priority: 31))
    }

    private func finish(ok: Bool, file: URL?, title: String?, error: String) {
        process = nil
        guard let job else { return }   // cancelado
        let service = LiveActivityService.shared
        // Without the file, there is nothing to show, copy, or trim.
        if ok, let file {
            VideoHistory.shared.add(VideoRecord(file: file, title: title, site: VideoRecord.site(of: job.url)))
            self.job?.title = title
            self.job?.phase = .done(file)
            let card = UserDefaults.standard.bool(forKey: Pref.downloadCard)
            service.post(LiveActivity(id: activityID, kind: .videoDownload, symbol: "checkmark.circle.fill", tint: .green,
                                      title: title ?? file.lastPathComponent, detail: String(localized: "Completed"), progress: nil, priority: 31,
                                      card: card ? .video(file) : nil), duration: card ? 7 : 4)
            // Do not replace an open editor: the "Video saved" card offers "Trim".
            let editing = AppWindowController.videos.isOpen && VideoWindowModel.shared.trimming != nil
            if UserDefaults.standard.bool(forKey: Pref.videoAutoTrim), !editing { AppWindowController.showVideos(trimming: file) }
        } else {
            self.job?.phase = .failed(ok ? String(localized: "yt-dlp finished without reporting the saved file.") : error)
            service.remove(activityID)
        }
    }

    /// Save a copy of the downloaded video on the Shelf.
    func keepInTray() {
        if case .done(let f) = job?.phase, f.hasDirectoryPath == false { TrayStore.shared.add([f]) }
        dismissDone()
    }

    func dismissDone() { withAnimation { job = nil } }
}

/// Partial yt-dlp result, written by read handlers (on different threads).
private final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _file: URL?
    private var _error = ""
    private var _title: String?
    var title: String? { lock.withLock { _title } }
    var file: URL? { lock.withLock { _file } }
    var error: String { lock.withLock { _error } }
    func set(title: String) { lock.withLock { _title = title } }
    func set(file: URL) { lock.withLock { _file = file } }
    func append(error: String) { lock.withLock { _error += error } }
}
