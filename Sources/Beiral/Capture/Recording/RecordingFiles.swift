@preconcurrency import AVFoundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Free space on the recording disk.
enum DiskSpace {
    /// Below this threshold, recording does not start.
    static let minimumToStart: Int64 = 300 * 1_048_576
    /// Below this threshold, show a warning.
    static let warning: Int64 = 1_000 * 1_048_576
    /// Below this threshold, stop and save what has been recorded.
    static let critical: Int64 = 150 * 1_048_576

    enum Level: Equatable { case fine, low, critical }

    static func level(_ free: Int64?) -> Level {
        guard let free else { return .fine }
        return free < critical ? .critical : free < warning ? .low : .fine
    }

    static func available(at url: URL) -> Int64? {
        // The folder may not exist yet: walk up to one that does.
        var url = url
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" { url.deleteLastPathComponent() }
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // On a non-system disk, the "important" capacity is zero: use the regular value.
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    static func text(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// One folder per recording, with segments and a `manifest.json`: finalized segments survive an app crash. Kept
/// outside Caches: macOS may clear Caches, and this is the only copy until recording ends.
struct RecordingFolder {
    struct Manifest: Codable, Equatable {
        var asGIF: Bool
        var scale: Double
        var started = Date()
    }

    static var root: URL {
        let env = ProcessInfo.processInfo.environment
        if env["BEIRAL_DEBUG"] != nil, let p = env["BEIRAL_DATA_DIR"] {
            return URL(fileURLWithPath: p, isDirectory: true).appendingPathComponent("Gravacoes", isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Beiral/Gravacoes", isDirectory: true)
    }

    let url: URL
    let manifest: Manifest

    private var manifestURL: URL { url.appendingPathComponent("manifest.json") }

    static func create(_ manifest: Manifest, in root: URL) throws -> RecordingFolder {
        let folder = RecordingFolder(url: root.appendingPathComponent(UUID().uuidString, isDirectory: true), manifest: manifest)
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(manifest).write(to: folder.manifestURL, options: .atomic)
        return folder
    }

    /// Unfinished recordings, oldest first.
    static func pending(in root: URL, excluding active: URL? = nil) -> [RecordingFolder] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { dir -> RecordingFolder? in
            guard dir.lastPathComponent != active?.lastPathComponent,
                  let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else { return nil }
            return RecordingFolder(url: dir, manifest: manifest)
        }
        .sorted { $0.manifest.started < $1.manifest.started }
    }

    func segmentURL(_ index: Int) -> URL { url.appendingPathComponent(String(format: "trecho-%03d.mp4", index)) }

    /// Recorded segments, in order.
    var segments: [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "mp4" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Automatic zoom events are stored alongside the recording so recovery has them too.
    private var eventsURL: URL { url.appendingPathComponent("eventos.json") }

    func save(_ events: StudioEvents) {
        guard !events.isEmpty, let data = try? JSONEncoder().encode(events) else { return }
        try? data.write(to: eventsURL, options: .atomic)
    }

    func removeEvents() { try? FileManager.default.removeItem(at: eventsURL) }

    var events: StudioEvents? {
        (try? Data(contentsOf: eventsURL)).flatMap { try? JSONDecoder().decode(StudioEvents.self, from: $0) }
    }

    /// Deletes the folder only when no segments remain in it.
    func removeIfEmpty() {
        guard segments.isEmpty else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// Joins the segments and moves the result to the captures folder.
enum RecordingAssembly {
    struct Result: Equatable {
        /// The finished video or, if assembly failed, each individual segment.
        var files: [URL]
        /// What went wrong, for the notice; no recorded content is deleted because of it.
        var problem: String?
    }

    /// A segment interrupted midway lacks the MP4 index and cannot be opened.
    static func isPlayable(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let ok = try? await asset.load(.isPlayable), ok, let d = try? await asset.load(.duration).seconds else { return false }
        return d > 0.05
    }

    static func duration(_ url: URL) async -> Double {
        (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
    }

    /// Segments are not recompressed: they are simply combined into one file.
    static func concatenate(_ urls: [URL], to dest: URL) async throws {
        let composition = AVMutableComposition()
        var cursor = CMTime.zero
        var video: AVMutableCompositionTrack?
        var audios: [AVMutableCompositionTrack] = []
        for url in urls {
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration)
            let range = CMTimeRange(start: .zero, duration: duration)
            if let track = try await asset.loadTracks(withMediaType: .video).first {
                if video == nil {
                    video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
                    video?.preferredTransform = try await track.load(.preferredTransform)
                }
                try video?.insertTimeRange(range, of: track, at: cursor)
            }
            for (i, track) in try await asset.loadTracks(withMediaType: .audio).enumerated() {
                if i >= audios.count {
                    guard let new = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { break }
                    audios.append(new)
                }
                // Each audio track stays in its place, even if an earlier segment did not have it.
                try audios[i].insertTimeRange(range, of: track, at: cursor)
            }
            cursor = CMTimeAdd(cursor, duration)
        }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw CaptureError.encodingFailed
        }
        try await session.export(to: dest, as: .mp4)
    }

    /// `name` has no extension. Segments leave the recording folder only after the result exists.
    @MainActor
    static func assemble(_ recording: RecordingFolder, name: String, into folder: URL,
                         concatenate: ([URL], URL) async throws -> Void = concatenate) async -> Result {
        var parts: [URL] = []
        var broken = 0
        for segment in recording.segments {
            if await isPlayable(segment) { parts.append(segment) } else { broken += 1 }
        }
        var problem = broken > 0 ? String(localized: "One segment was left incomplete and wasn’t included.") : nil
        guard !parts.isEmpty else { return Result(files: [], problem: problem) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return Result(files: parts, problem: String(localized: "Couldn’t use the captures folder: \(error.localizedDescription)"))
        }
        if parts.count > 1 {
            let dest = TrayStore.freeURL(for: "\(name).mp4", in: folder)
            do {
                try await concatenate(parts, dest)
                guard await isPlayable(dest) else { throw CaptureError.encodingFailed }
                parts.forEach { try? FileManager.default.removeItem(at: $0) }
                return Result(files: [dest], problem: problem)
            } catch {
                try? FileManager.default.removeItem(at: dest) // the partial file left by the attempt
                problem = String(localized: "Couldn’t join the segments (\(error.localizedDescription)): they were kept separate.")
            }
        }
        var files: [URL] = []
        for (i, part) in parts.enumerated() {
            let title = parts.count > 1 ? String(localized: "\(name) (part \(i + 1))") : name
            let dest = TrayStore.freeURL(for: "\(title).mp4", in: folder)
            do {
                // Moving to another volume copies several GB: run off the main thread.
                try await Task.detached(priority: .userInitiated) { try ClipBackup.move(part, to: dest) }.value
                files.append(dest)
            } catch {
                files.append(part)
                problem = String(localized: "Couldn’t move to the captures folder: \(error.localizedDescription)")
            }
        }
        return Result(files: files, problem: problem)
    }
}

enum GIFExporter {
    /// Frames stay in memory until the end: above this limit, keep the recording as video.
    static let maxFrames = 1800

    /// GIF uses hundredths of a second: at 15 frames per second, using 7 for every frame would play too slowly. Frames
    /// alternate between 6 and 7 to match the total duration.
    static func delay(frame i: Int, fps: Int) -> Double {
        let cs = 100 / Double(fps)
        return ((Double(i + 1) * cs).rounded() - (Double(i) * cs).rounded()) / 100
    }

    static func frameCount(duration: Double, fps: Int) -> Int { max(1, Int(duration * Double(fps))) }

    /// Total size limit for frames held in memory.
    static let maxBytes = 800 * 1_048_576
    /// Below this width, the GIF becomes unreadable: keep the video.
    static let minWidth = 320

    /// The width that fits the limit without exceeding `maxWidth` or the video width. `nil`: does not fit.
    static func fittedWidth(video: CGSize, maxWidth: Int, frames: Int) -> Int? {
        guard video.width > 0, video.height > 0, frames > 0 else { return nil }
        let wanted = min(Double(maxWidth), video.width)
        let fits = (Double(maxBytes) / (4 * Double(frames) * video.height / video.width)).squareRoot()
        if fits >= wanted { return Int(wanted) }
        return fits >= Double(minWidth) ? Int(fits) : nil
    }

    static func export(_ video: URL, to dest: URL, fps: Int, maxWidth: Int) async throws {
        try await export(asset: AVURLAsset(url: video), videoComposition: nil, to: dest, fps: fps, maxWidth: maxWidth)
    }

    /// The same export, with the video editor's cuts and zoom. Task cancellation stops between frames.
    static func export(asset: AVAsset, videoComposition: AVVideoComposition?, to dest: URL, fps: Int,
                       maxWidth: Int) async throws {
        let duration = try await asset.load(.duration).seconds
        let count = frameCount(duration: duration, fps: fps)
        guard count <= maxFrames else { throw Failure.tooLong }
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CaptureError.encodingFailed }
        let natural = try await track.load(.naturalSize)
        let size = videoComposition?.renderSize ?? natural
        guard let width = fittedWidth(video: size, maxWidth: maxWidth, frames: count),
              let out = CGImageDestinationCreateWithURL(dest as CFURL, UTType.gif.identifier as CFString, count, nil) else {
            throw CaptureError.encodingFailed
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.videoComposition = videoComposition
        generator.appliesPreferredTrackTransform = videoComposition == nil
        generator.maximumSize = CGSize(width: width, height: width * 4)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 60)
        CGImageDestinationSetProperties(out, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for i in 0..<count {
            try Task.checkCancellation()
            let image = try await generator.image(at: CMTime(seconds: Double(i) / Double(fps), preferredTimescale: 600)).image
            CGImageDestinationAddImage(out, image, [kCGImagePropertyGIFDictionary:
                [kCGImagePropertyGIFDelayTime: delay(frame: i, fps: fps)]] as CFDictionary)
        }
        guard CGImageDestinationFinalize(out) else { throw CaptureError.encodingFailed }
    }

    enum Failure: LocalizedError {
        case tooLong
        var errorDescription: String? { String(localized: "Too long for GIF: trim the video or export as MP4.") }
    }
}

enum RecordingThumbnail {
    static func make(for url: URL) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        return try? await generator.image(at: CMTime(seconds: 0.2, preferredTimescale: 600)).image
    }
}
