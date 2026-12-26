@preconcurrency import AVFoundation
import CoreGraphics

enum VideoResolution: String, CaseIterable, Identifiable {
    case original, p1080, p720
    var id: String { rawValue }
    var title: String {
        switch self {
        case .original: String(localized: "Original")
        case .p1080: String(localized: "Up to 1080p")
        case .p720: String(localized: "Up to 720p")
        }
    }

    /// GIF width, much smaller than the video.
    var gifWidth: Int {
        switch self {
        case .original: 1280
        case .p1080: 960
        case .p720: 640
        }
    }

    /// Output size: never upscales; the shorter side respects the limit in either orientation. Even dimensions.
    func size(_ source: CGSize) -> CGSize {
        let limit: (short: CGFloat, long: CGFloat)? = switch self {
        case .original: nil
        case .p1080: (1080, 1920)
        case .p720: (720, 1280)
        }
        var k: CGFloat = 1
        if let limit {
            k = min(1, limit.short / max(1, min(source.width, source.height)), limit.long / max(1, max(source.width, source.height)))
        }
        func even(_ v: CGFloat) -> CGFloat { CGFloat(max(2, Int((v * k).rounded()) / 2 * 2)) }
        return CGSize(width: even(source.width), height: even(source.height))
    }
}

/// The output of an edit. Times (cuts, zooms, and events) refer to the original video.
struct VideoRecipe {
    var source: URL
    var ranges: [ClosedRange<Double>]
    var resolution = VideoResolution.original
    var muted = false
    var zoom: [ZoomSegment] = []
    var events: StudioEvents?
}

enum VideoExport {
    enum Failure: LocalizedError {
        case nothing
        var errorDescription: String? { String(localized: "All segments were removed: there is nothing to export.") }
    }

    /// Kept segments in sequence, plus video composition when zooming or resizing is needed.
    static func assemble(_ recipe: VideoRecipe) async throws -> (AVAsset, AVVideoComposition?) {
        let asset = AVURLAsset(url: recipe.source)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw CaptureError.encodingFailed }
        let (whole, natural, transform) = try await video.load(.timeRange, .naturalSize, .preferredTransform)
        let composition = AVMutableComposition()
        guard let outVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CaptureError.encodingFailed
        }
        outVideo.preferredTransform = transform
        var audios: [(AVAssetTrack, CMTimeRange, AVMutableCompositionTrack)] = []
        if !recipe.muted {
            for track in try await asset.loadTracks(withMediaType: .audio) {
                guard let out = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                audios.append((track, try await track.load(.timeRange), out))
            }
        }
        var cursor = CMTime.zero
        for r in recipe.ranges {
            let wanted = CMTimeRange(start: CMTime(seconds: r.lowerBound, preferredTimescale: 60_000),
                                     end: CMTime(seconds: r.upperBound, preferredTimescale: 60_000))
            let range = wanted.intersection(whole)
            guard range.duration > .zero else { continue }
            try outVideo.insertTimeRange(range, of: video, at: cursor)
            // Audio may end before video: inserts the available audio at the correct position.
            for (track, available, out) in audios {
                let part = range.intersection(available)
                if part.duration > .zero { try out.insertTimeRange(part, of: track, at: cursor + (part.start - range.start)) }
            }
            cursor = cursor + range.duration
        }
        guard cursor > .zero else { throw Failure.nothing }

        let display = StudioRender.displaySize(natural: natural, transform: transform)
        let size = recipe.resolution.size(display)
        guard !recipe.zoom.isEmpty || size != display else { return (composition, nil) }
        let videoComposition = try await StudioRender.videoComposition(
            for: composition, size: size, segments: recipe.zoom.remapped(keeping: recipe.ranges),
            events: recipe.events?.remapped(keeping: recipe.ranges))
        return (composition, videoComposition)
    }

    /// Writes to a temporary file before moving to the destination: cancellation or failure leaves no partial file. An
    /// available name is chosen only when moving: another export may have taken the requested name meanwhile.
    @MainActor
    private static func staged(_ dest: URL, _ write: (URL) async throws -> Void) async throws -> URL {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("beiral-exportar-\(UUID().uuidString).\(dest.pathExtension)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try await write(temporary)
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        let free = TrayStore.freeURL(for: dest.lastPathComponent, in: dest.deletingLastPathComponent())
        try ClipBackup.move(temporary, to: free)
        return free
    }

    /// Returns the file's final location.
    @discardableResult @MainActor
    static func mp4(_ recipe: VideoRecipe, to dest: URL) async throws -> URL {
        let (asset, videoComposition) = try await assemble(recipe)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw CaptureError.encodingFailed
        }
        session.videoComposition = videoComposition
        return try await staged(dest) { try await session.export(to: $0, as: .mp4) }
    }

    @discardableResult @MainActor
    static func gif(_ recipe: VideoRecipe, fps: Int, to dest: URL) async throws -> URL {
        var silent = recipe
        silent.muted = true
        let (asset, videoComposition) = try await assemble(silent)
        return try await staged(dest) {
            try await GIFExporter.export(asset: asset, videoComposition: videoComposition, to: $0, fps: fps,
                                         maxWidth: recipe.resolution.gifWidth)
        }
    }

    /// The frame at `time` (in the original), with the zoom at that instant and the chosen size.
    static func frame(_ recipe: VideoRecipe, at time: Double) async throws -> CGImage {
        var whole = recipe
        whole.muted = true
        let duration = try await AVURLAsset(url: recipe.source).load(.duration).seconds
        whole.ranges = [0...duration]
        let (asset, videoComposition) = try await assemble(whole)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.videoComposition = videoComposition
        generator.appliesPreferredTrackTransform = videoComposition == nil
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let t = min(max(0, time), max(0, duration - 0.05))
        return try await generator.image(at: CMTime(seconds: t, preferredTimescale: 60_000)).image
    }
}
