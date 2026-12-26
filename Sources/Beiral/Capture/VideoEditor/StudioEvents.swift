import AppKit
import CryptoKit

/// Events recorded for automatic zoom: pointer, clicks, and keystroke timing (never which key). Positions range
/// from 0 to 1 within the area, from the top left; video time is in seconds.
struct StudioEvents: Codable, Equatable {
    struct Sample: Codable, Equatable { var t: Double; var x: Double; var y: Double }
    struct Click: Codable, Equatable { var t: Double; var x: Double; var y: Double; var right = false }
    struct Key: Codable, Equatable { var t: Double }

    var moves: [Sample] = []
    var clicks: [Click] = []
    var keys: [Key] = []

    var isEmpty: Bool { moves.isEmpty && clicks.isEmpty && keys.isEmpty }

    /// Pointer position at `t`, interpolated between samples.
    func position(at t: Double) -> CGPoint? {
        guard let first = moves.first, let last = moves.last else { return nil }
        if t <= first.t { return CGPoint(x: first.x, y: first.y) }
        if t >= last.t { return CGPoint(x: last.x, y: last.y) }
        var lo = 0, hi = moves.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if moves[mid].t <= t { lo = mid } else { hi = mid }
        }
        let a = moves[lo], b = moves[hi]
        let f = (t - a.t) / max(1e-6, b.t - a.t)
        return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
    }

    /// Records the pointer. No samples while stationary; when motion resumes, repeats the old position just beforehand
    /// so interpolation does not move the pointer during the stop.
    mutating func addMove(t: Double, x: Double, y: Double) {
        if let last = moves.last {
            if abs(last.x - x) < 0.0005, abs(last.y - y) < 0.0005 { return }
            if t - last.t > 0.1 { moves.append(Sample(t: t - 1.0 / 60, x: last.x, y: last.y)) }
        }
        moves.append(Sample(t: t, x: x, y: y))
    }

    /// Times remapped to the trimmed video, made of consecutive `ranges`.
    func remapped(keeping ranges: [ClosedRange<Double>]) -> StudioEvents {
        var e = StudioEvents()
        var offset = 0.0
        for r in ranges {
            let shift = r.lowerBound - offset
            // A sample at each end: otherwise, a stationary segment would inherit the previous segment's position.
            func edge(_ t: Double) {
                if let p = position(at: t) { e.moves.append(Sample(t: t - shift, x: p.x, y: p.y)) }
            }
            edge(r.lowerBound)
            e.moves += moves.filter { $0.t > r.lowerBound && $0.t < r.upperBound }.map { Sample(t: $0.t - shift, x: $0.x, y: $0.y) }
            edge(r.upperBound)
            e.clicks += clicks.filter { r.contains($0.t) }.map { Click(t: $0.t - shift, x: $0.x, y: $0.y, right: $0.right) }
            e.keys += keys.filter { r.contains($0.t) }.map { Key(t: $0.t - shift) }
            offset += r.upperBound - r.lowerBound
        }
        return e
    }
}

/// Events are stored outside the video in a file named from its contents. Renaming, moving, or copying the video
/// keeps them linked; nothing accompanies the video when shared.
enum StudioEventStore {
    /// Recordings older than this limit are removed from the folder.
    static let limit = 200

    static var folder: URL {
        RecordingFolder.root.deletingLastPathComponent().appendingPathComponent("Studio", isDirectory: true)
    }

    /// File size, beginning, and end: avoids reading an entire multi-GB video.
    static func key(for video: URL) -> String? {
        guard let file = try? FileHandle(forReadingFrom: video) else { return nil }
        defer { try? file.close() }
        let chunk = 64 * 1024
        guard let size = try? file.seekToEnd() else { return nil }
        var hash = SHA256()
        hash.update(data: Data("\(size)".utf8))
        try? file.seek(toOffset: 0)
        hash.update(data: (try? file.read(upToCount: chunk)) ?? Data())
        try? file.seek(toOffset: size > UInt64(chunk) ? size - UInt64(chunk) : 0)
        hash.update(data: (try? file.read(upToCount: chunk)) ?? Data())
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func save(_ events: StudioEvents, for video: URL, in folder: URL = folder) {
        guard !events.isEmpty, let key = key(for: video), let data = try? JSONEncoder().encode(events) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? data.write(to: folder.appendingPathComponent(key + ".json"), options: .atomic)
        prune(folder)
    }

    static func load(for video: URL, in folder: URL = folder) -> StudioEvents? {
        guard let key = key(for: video),
              let data = try? Data(contentsOf: folder.appendingPathComponent(key + ".json")) else { return nil }
        return try? JSONDecoder().decode(StudioEvents.self, from: data)
    }

    static func prune(_ folder: URL, keeping: Int = limit) {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? [])
            .filter { $0.pathExtension == "json" }
        guard files.count > keeping else { return }
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast }
        files.sorted { date($0) > date($1) }.dropFirst(keeping).forEach { try? FileManager.default.removeItem(at: $0) }
    }
}

/// Records events during recording. Uses the recording's own clock, which excludes pauses.
@MainActor
final class StudioEventRecorder {
    private(set) var events = StudioEvents()
    /// In global Cocoa coordinates (origin at the bottom).
    private let area: CGRect
    /// Video seconds so far; `nil` when not recording.
    private let clock: () -> Double?
    private var timer: Timer?
    private var clickMonitor: Any?
    private let keyTap = KeyTap()

    init(area: CGRect, clock: @escaping () -> Double?) {
        self.area = area
        self.clock = clock
    }

    /// `monitors: false` (fake recorder) reads neither the pointer nor the keyboard.
    func start(monitors: Bool = true) {
        guard monitors else { return synthesize() }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.move(NSEvent.mouseLocation) }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            let right = event.type == .rightMouseDown
            MainActor.assumeIsolated { self?.click(NSEvent.mouseLocation, right: right) }
        }
        keyTap.onKeyDown = { [weak self] _ in self?.key() }
        _ = keyTap.start() // without Input Monitoring, zoom uses clicks only
    }

    /// Fake clicks in two corners for the onscreen test.
    private func synthesize() {
        for (t, x, y) in [(1.0, 0.25, 0.3), (5.0, 0.75, 0.7)] {
            events.addMove(t: t, x: x, y: y)
            events.clicks.append(.init(t: t, x: x, y: y))
        }
    }

    private func normalized(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - area.minX) / max(1, area.width), y: (area.maxY - p.y) / max(1, area.height))
    }

    func move(_ p: CGPoint) {
        guard let t = clock() else { return }
        let n = normalized(p)
        events.addMove(t: t, x: min(1, max(0, n.x)), y: min(1, max(0, n.y)))
    }

    /// A click outside the recorded area does not trigger zoom.
    func click(_ p: CGPoint, right: Bool) {
        guard let t = clock() else { return }
        let n = normalized(p)
        guard (0...1).contains(n.x), (0...1).contains(n.y) else { return }
        events.clicks.append(.init(t: t, x: n.x, y: n.y, right: right))
    }

    func key() {
        guard let t = clock() else { return }
        events.keys.append(.init(t: t))
    }

    /// When restarting the recording.
    func reset() { events = StudioEvents() }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        keyTap.stop()
    }
}
