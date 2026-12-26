import AppKit
import SwiftUI

/// How an active download appears beside the notch.
enum DownloadStyle: String, CaseIterable, Identifiable {
    case ring, file, bar
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ring: String(localized: "Ring")
        case .file: String(localized: "File")
        case .bar: String(localized: "Bar")
        }
    }
    var caption: String {
        switch self {
        case .ring: String(localized: "Ring and percentage")
        case .file: String(localized: "File icon and time remaining")
        case .bar: String(localized: "Progress bar")
        }
    }
}

/// Estimated time remaining, based on progress over recent seconds.
struct DownloadRate {
    private var samples: [(date: Date, fraction: Double)] = []
    static let window: TimeInterval = 15

    mutating func remaining(_ fraction: Double, at now: Date) -> TimeInterval? {
        // Restarted (another download with the same name): discard the old history.
        if let last = samples.last, fraction < last.fraction { samples = [] }
        samples.append((now, fraction))
        samples.removeAll { now.timeIntervalSince($0.date) > Self.window }
        guard let first = samples.first else { return nil }
        let time = now.timeIntervalSince(first.date), gained = fraction - first.fraction
        guard time >= 2, gained > 0 else { return nil }
        return (1 - fraction) / (gained / time)
    }

    static func text(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded(.up))
        if s < 60 { return "\(max(s, 1)) s" }
        let m = Int((Double(s) / 60).rounded())
        return m < 60 ? String(localized: "\(m) min") : String(localized: "\(m / 60) h \(m % 60) min")
    }
}

/// Track active downloads in Downloads (Safari, Chrome, Firefox, Arc, Edge…)
/// using the temporary files each browser creates.
@MainActor
final class DownloadsMonitor {
    static let shared = DownloadsMonitor()
    nonisolated private static let exts: Set<String> = ["crdownload", "download", "part", "opdownload", "partial"]

    private var timer: Timer?
    private var watch: DispatchSourceFileSystemObject?
    /// Partials observed progressing: when one disappears, find the completed file. Track every download, including hidden ones.
    private var tracked: [URL: Partial] = [:]
    private var rates: [String: DownloadRate] = [:]
    private var scanning = false

    nonisolated private static var downloadsDir: URL? { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first }

    /// No timer while idle: a Downloads directory event source wakes the scan when a file arrives or leaves.
    /// The 1.5 s loop runs only while a download is active.
    func start() {
        guard watch == nil, !opening, let dir = Self.downloadsDir else { return }
        opening = true
        // open() on ~/Downloads can wait for the macOS permission prompt: never call it on the main thread.
        DispatchQueue.global(qos: .utility).async {
            let fd = open(dir.path, O_EVTONLY)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self.opening = false
                guard fd >= 0 else { return }
                // Disabled while waiting for permission: do not create the source.
                guard Preferences.liveActivitiesEnabled, UserDefaults.standard.bool(forKey: Pref.laDownloads), self.watch == nil else { close(fd); return }
                let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend], queue: .main)
                src.setEventHandler { MainActor.assumeIsolated { DownloadsMonitor.shared.poll() } }
                src.setCancelHandler { close(fd) }
                src.resume()
                self.watch = src
                self.poll()
            } }
        }
    }
    private var opening = false
    private var rescan = false

    func stop() {
        watch?.cancel(); watch = nil
        stopTimer()
        tracked = [:]
        rates = [:]
        LiveActivityService.shared.remove("download")
        LiveActivityService.shared.remove("download-done")
    }

    /// Short `interval` for active downloads; long while only a stalled partial remains (resuming
    /// writes to an existing file and does not trigger a directory event).
    private func startTimer(every interval: TimeInterval = 1.5) {
        if timer?.timeInterval == interval { return }
        stopTimer()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        t.tolerance = interval / 3
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() { timer?.invalidate(); timer = nil }

    struct Found: Equatable { var name: String; var bytes: Int64; var fraction: Double? }

    /// A browser temporary file. Inodes survive renaming to the final name,
    /// even when it changes completely (Chrome’s "Unconfirmed 123.crdownload").
    struct Partial: Equatable { var url: URL; var name: String; var inodes: Set<UInt64> }

    private struct Scan { var found: Found?; var active: [Partial]; var gone: [URL]; var done: [URL]; var idle: TimeInterval? }

    private func poll() {
        guard Preferences.liveActivitiesEnabled, UserDefaults.standard.bool(forKey: Pref.laDownloads) else { return }
        // Event during a scan: scan again afterward so a new .crdownload is not missed.
        if scanning { rescan = true; return }
        scanning = true
        let known = Array(tracked.values)
        DispatchQueue.global(qos: .utility).async {
            guard let dir = Self.downloadsDir else { return }
            let found = Self.scan(dir)
            let gone = known.filter { !FileManager.default.fileExists(atPath: $0.url.path) }
            let result = Scan(found: found, active: Self.partials(dir), gone: gone.map(\.url),
                              done: gone.compactMap { Self.finished($0, in: dir) },
                              idle: found == nil ? Self.idleInterval(dir) : nil)
            DispatchQueue.main.async { MainActor.assumeIsolated { self.apply(result) } }
        }
    }

    private func apply(_ scan: Scan) {
        scanning = false
        guard watch != nil else { return }   // Disabled while the scan was running.
        for url in scan.gone {
            if let name = tracked.removeValue(forKey: url)?.name { rates[name] = nil }
        }
        for p in scan.active { tracked[p.url] = p }
        let service = LiveActivityService.shared
        if let f = scan.found {
            startTimer()
            let detail = f.fraction.map { "\(Int(($0 * 100).rounded()))%" }
                ?? ByteCountFormatter.string(fromByteCount: f.bytes, countStyle: .file)
            var activity = Self.activity(name: f.name, progress: f.fraction, detail: detail)
            if let fraction = f.fraction {
                var rate = rates[f.name] ?? DownloadRate()
                activity.eta = rate.remaining(fraction, at: Date()).map(DownloadRate.text)
                rates[f.name] = rate
            }
            service.post(activity)
        } else {
            service.remove("download")
            // Include partials that were already stalled when the app opened.
            if let interval = scan.idle { startTimer(every: interval) } else { stopTimer() }
        }
        // Show "Completed" only when the final file exists: canceled downloads disappear without a false notice.
        for url in scan.done { announceDone(url) }
        // Update `tracked` first: otherwise, the next scan starts with the old list, losing or duplicating notices.
        // A partial disappearing during this scan also requests another; otherwise its notice waits until the next download.
        if rescan || scan.active.contains(where: { !FileManager.default.fileExists(atPath: $0.url.path) }) {
            rescan = false
            poll()
        }
    }

    /// Card with "Show in Finder", or just "Completed" beside the notch.
    func announceDone(_ url: URL) {
        let d = UserDefaults.standard
        let card = d.bool(forKey: Pref.downloadCard)
        LiveActivityService.shared.post(
            LiveActivity(id: "download-done", kind: .download, symbol: "checkmark.circle.fill", tint: .green,
                         title: url.lastPathComponent, detail: String(localized: "Completed"), progress: nil, priority: 35,
                         card: card ? .download(url, reveal: d.bool(forKey: Pref.downloadReveal)) : nil),
            duration: card ? 7 : 4)
    }

    /// Currently progressing temporary files (modified within 20 s), across all browsers.
    nonisolated static func partials(_ dir: URL, now: Date = Date()) -> [Partial] {
        items(dir).compactMap { url in
            guard now.timeIntervalSince(modified(url)) < 20 else { return nil }
            let name = url.deletingPathExtension().lastPathComponent
            // Safari’s .download package holds the file inside: the inner one is what Safari moves to the folder.
            let inodes = Set([url, url.appendingPathComponent(name)].compactMap(inode))
            return Partial(url: url, name: name, inodes: inodes)
        }
    }

    /// Completed file for a vanished partial: the same inode under another name, or the expected name as a fallback.
    nonisolated static func finished(_ partial: Partial, in dir: URL) -> URL? {
        let all = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])) ?? []
        let ready = all.filter { !exts.contains($0.pathExtension.lowercased()) }
        if let same = ready.first(where: { inode($0).map(partial.inodes.contains) ?? false }) { return same }
        // An empty file with the correct name is Firefox’s placeholder, not the download.
        return ready.first { $0.lastPathComponent == partial.name && ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil) != 0 }
    }

    nonisolated private static func inode(_ url: URL) -> UInt64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? UInt64
    }

    nonisolated private static func items(_ dir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { exts.contains($0.pathExtension.lowercased()) }
    }

    nonisolated private static func modified(_ url: URL) -> Date {
        var date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        // Safari .download package: rewriting Info.plist does not change the directory date.
        if let d = try? url.appendingPathComponent("Info.plist").resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, d > date { date = d }
        return date
    }

    /// A partial was modified within the last hour (the most likely to resume).
    nonisolated static func idleInterval(_ dir: URL, now: Date = Date()) -> TimeInterval? {
        if hasPartials(dir, now: now) { return 8 }
        // Downloads stalled for over an hour can still resume, without triggering a directory event.
        return items(dir).isEmpty ? nil : 60
    }

    nonisolated static func hasPartials(_ dir: URL, now: Date = Date()) -> Bool {
        // Use the `scan` date: an old Safari package may contain recently written data.
        items(dir).contains { now.timeIntervalSince(modified($0)) < 3600 }
    }

    static func activity(name: String, progress: Double?, detail: String) -> LiveActivity {
        LiveActivity(id: "download", kind: .download, symbol: "arrow.down.circle.fill", tint: .cyan,
                     title: name, detail: detail, progress: progress, priority: 20)
    }

    /// Find the most recently modified temporary file (ignore those stalled for over 20 s).
    nonisolated static func scan(_ dir: URL, now: Date = Date()) -> Found? {
        var best: (url: URL, date: Date)?
        for url in items(dir) {
            let date = modified(url)
            guard now.timeIntervalSince(date) < 20 else { continue }
            if best == nil || date > best!.date { best = (url, date) }
        }
        guard let (url, _) = best else { return nil }
        let name = url.deletingPathExtension().lastPathComponent
        // Safari stores totals in the .download package’s Info.plist.
        let plist = url.appendingPathComponent("Info.plist")
        if let data = try? Data(contentsOf: plist),
           let d = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let total = (d["DownloadEntryProgressTotalToLoad"] as? NSNumber)?.doubleValue, total > 0 {
            let got = (d["DownloadEntryProgressBytesSoFar"] as? NSNumber)?.doubleValue ?? 0
            return Found(name: name, bytes: Int64(got), fraction: min(got / total, 1))
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0
        return Found(name: name, bytes: Int64(size), fraction: nil)
    }
}
