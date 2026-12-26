@preconcurrency import AVFoundation
import CoreImage

/// A timeline zoom, in seconds of the original video.
struct ZoomSegment: Identifiable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
    var scale: Double = StudioTuning.normalZoom
    /// Follows the pointer, or stays at `focus`.
    var followCursor = true
    var focus = CGPoint(x: 0.5, y: 0.5) // 0 to 1, from the top left

    var duration: Double { end - start }
}

extension Array where Element == ZoomSegment {
    /// Zooms remapped to the trimmed video's time. A zoom spanning a cut remains a single zoom.
    func remapped(keeping ranges: [ClosedRange<Double>]) -> [ZoomSegment] {
        var result: [ZoomSegment] = []
        var offset = 0.0
        for r in ranges {
            for s in self {
                let lo = Swift.max(s.start, r.lowerBound), hi = Swift.min(s.end, r.upperBound)
                guard hi - lo > 0.05 else { continue }
                var m = s
                m.start = lo - r.lowerBound + offset
                m.end = hi - r.lowerBound + offset
                if let i = result.lastIndex(where: { $0.id == s.id }), abs(result[i].end - m.start) < 0.001 {
                    result[i].end = m.end
                } else {
                    result.append(m)
                }
            }
            offset += r.upperBound - r.lowerBound
        }
        return result.sorted { $0.start < $1.start }
    }
}

enum StudioTuning {
    static let transition = 0.6 // seconds to zoom in or out
    static let minSegment = 1.5
    static let maxSegment = 8.0
    static let mergeGap = 1.2
    static let clickLead = 0.5 // starts before the click
    static let clickTail = 1.8 // and lingers a little afterward
    static let normalZoom = 2.0
    static let typingZoom = 1.6
    /// Critically damped spring following the pointer: higher values follow faster.
    static let followStiffness = 7.0
}

/// Automatic zooms based on clicks and typing.
enum SmartZoom {
    static func segments(for events: StudioEvents, duration: Double) -> [ZoomSegment] {
        struct Window { var start, end, scale: Double; var points: [CGPoint] }
        var windows: [Window] = events.clicks.filter { !$0.right }.map {
            Window(start: $0.t - StudioTuning.clickLead, end: $0.t + StudioTuning.clickTail,
                   scale: StudioTuning.normalZoom, points: [CGPoint(x: $0.x, y: $0.y)])
        }
        // Keystrokes less than a second apart form a single typing burst.
        var burst: [Double] = []
        func flush() {
            defer { burst = [] }
            guard burst.count >= 3, let first = burst.first, let last = burst.last else { return }
            let p = events.position(at: first) ?? CGPoint(x: 0.5, y: 0.5)
            windows.append(Window(start: first - 0.3, end: last + 1.0, scale: StudioTuning.typingZoom, points: [p]))
        }
        for k in events.keys {
            if let last = burst.last, k.t - last > 1 { flush() }
            burst.append(k.t)
        }
        flush()

        var merged: [Window] = []
        for w in windows.sorted(by: { $0.start < $1.start }) {
            if var last = merged.last, w.start - last.end < StudioTuning.mergeGap, w.end - last.start <= StudioTuning.maxSegment {
                last.end = max(last.end, w.end)
                last.scale = max(last.scale, w.scale)
                last.points += w.points
                merged[merged.count - 1] = last
            } else {
                merged.append(w)
            }
        }
        let segments: [ZoomSegment] = merged.compactMap { w in
            var start = max(0, w.start), end = min(duration, w.end)
            if end - start < StudioTuning.minSegment {
                start = max(0, (start + end) / 2 - StudioTuning.minSegment / 2)
                end = min(duration, start + StudioTuning.minSegment)
            }
            guard end - start >= 0.5 else { return nil }
            let n = Double(w.points.count)
            let focus = CGPoint(x: w.points.reduce(0) { $0 + $1.x } / n, y: w.points.reduce(0) { $0 + $1.y } / n)
            return ZoomSegment(start: start, end: end, scale: w.scale, followCursor: true, focus: focus)
        }
        // Where the duration cap splits a sequence (or the minimum extends a block), blocks must not overlap.
        var result: [ZoomSegment] = []
        for var segment in segments {
            if let previous = result.last, segment.start < previous.end {
                segment.start = previous.end
                if segment.duration < 0.5 {
                    result[result.count - 1].end = max(previous.end, segment.end)
                    continue
                }
            }
            result.append(segment)
        }
        return result
    }
}

/// The zoom and center of each frame.
struct CameraPath: Sendable {
    struct Frame: Sendable { var zoom: Double; var center: CGPoint }
    let fps: Double
    let frames: [Frame]

    init(segments: [ZoomSegment], events: StudioEvents?, duration: Double, fps: Double = 60) {
        self.fps = fps
        let count = max(1, Int(duration * fps) + 1)
        var result: [Frame] = []
        result.reserveCapacity(count)
        var center = CGPoint(x: 0.5, y: 0.5)
        var velocity = CGPoint.zero
        var zoomed = false
        let dt = 1 / fps
        let k = StudioTuning.followStiffness
        for i in 0..<count {
            let t = Double(i) * dt
            var zoom = 1.0
            var target = CGPoint(x: 0.5, y: 0.5)
            for s in segments where t >= s.start - StudioTuning.transition && t <= s.end + StudioTuning.transition {
                let rampIn = smoothstep((t - (s.start - StudioTuning.transition)) / StudioTuning.transition)
                let rampOut = 1 - smoothstep((t - s.end) / StudioTuning.transition)
                let z = 1 + (s.scale - 1) * min(rampIn, rampOut)
                if z > zoom {
                    zoom = z
                    target = s.followCursor ? (events?.position(at: t) ?? s.focus) : s.focus
                }
            }
            if zoom <= 1.0001 {
                zoomed = false
                center = CGPoint(x: 0.5, y: 0.5)
                velocity = .zero
            } else {
                // Starts at the target: zoom grows toward that point without drifting there from the center.
                if !zoomed { center = target; zoomed = true }
                velocity.x += (k * k * (target.x - center.x) - 2 * k * velocity.x) * dt
                velocity.y += (k * k * (target.y - center.y) - 2 * k * velocity.y) * dt
                center.x += velocity.x * dt
                center.y += velocity.y * dt
            }
            result.append(Frame(zoom: zoom, center: center))
        }
        frames = result
    }

    func frame(at t: Double) -> Frame { frames[min(frames.count - 1, max(0, Int((t * fps).rounded())))] }

    /// The visible part of the frame at `t`, clamped within it (0 to 1, from the top left).
    func visibleRect(at t: Double) -> CGRect {
        let f = frame(at: t)
        let side = 1 / f.zoom
        return CGRect(x: min(max(f.center.x - side / 2, 0), 1 - side), y: min(max(f.center.y - side / 2, 0), 1 - side),
                      width: side, height: side)
    }
}

private func smoothstep(_ x: Double) -> Double {
    let t = min(1, max(0, x))
    return t * t * (3 - 2 * t)
}

// MARK: - Video composition (preview and export)

private final class StudioInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let path: CameraPath
    let trackID: CMPersistentTrackID
    let orientation: CGImagePropertyOrientation

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, path: CameraPath, orientation: CGImagePropertyOrientation) {
        self.timeRange = timeRange
        self.trackID = trackID
        self.path = path
        self.orientation = orientation
        requiredSourceTrackIDs = [NSNumber(value: trackID)]
    }
}

/// Crops each frame to its zoom region and scales it to the output size.
private final class StudioCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let queue = DispatchQueue(label: "com.lucasruon.Beiral.studio")

    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }
    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}
    func cancelAllPendingVideoCompositionRequests() {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async {
            guard let instruction = request.videoCompositionInstruction as? StudioInstruction,
                  let output = request.renderContext.newPixelBuffer() else {
                request.finish(with: CaptureError.encodingFailed)
                return
            }
            // If audio outlasts video, no frame exists at the end: outputs black without interrupting playback.
            guard let source = request.sourceFrame(byTrackID: instruction.trackID) else {
                let size = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(output), height: CVPixelBufferGetHeight(output))
                self.context.render(CIImage(color: .black).cropped(to: size), to: output)
                request.finish(withComposedVideoFrame: output)
                return
            }
            var image = CIImage(cvPixelBuffer: source).oriented(instruction.orientation)
            image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
            let w = image.extent.width, h = image.extent.height
            let rect = instruction.path.visibleRect(at: request.compositionTime.seconds)
            // In CIImage, Y increases upward.
            let crop = CGRect(x: rect.minX * w, y: (1 - rect.maxY) * h, width: rect.width * w, height: rect.height * h)
            let outW = CGFloat(CVPixelBufferGetWidth(output)), outH = CGFloat(CVPixelBufferGetHeight(output))
            image = image.clampedToExtent()
                .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
                .transformed(by: CGAffineTransform(scaleX: outW / crop.width, y: outH / crop.height), highQualityDownsample: true)
                .cropped(to: CGRect(x: 0, y: 0, width: outW, height: outH))
            self.context.render(image, to: output)
            request.finish(withComposedVideoFrame: output)
        }
    }
}

enum StudioRender {
    /// Rotation stored in phone video (screen recordings are already upright).
    static func orientation(_ t: CGAffineTransform) -> CGImagePropertyOrientation {
        switch (t.a.rounded(), t.b.rounded(), t.c.rounded(), t.d.rounded()) {
        case (0, 1, -1, 0): .right
        case (0, -1, 1, 0): .left
        case (-1, 0, 0, -1): .down
        default: .up
        }
    }

    /// The video's displayed size.
    static func displaySize(natural: CGSize, transform: CGAffineTransform) -> CGSize {
        let turned = [.left, .right].contains(orientation(transform))
        return turned ? CGSize(width: natural.height, height: natural.width) : natural
    }

    /// Zoom and resizing applied to `asset`. `size` is the output size.
    static func videoComposition(for asset: AVAsset, size: CGSize, segments: [ZoomSegment],
                                 events: StudioEvents?) async throws -> AVVideoComposition {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CaptureError.encodingFailed }
        let duration = try await asset.load(.duration)
        let transform = try await track.load(.preferredTransform)
        // A static screen records few frames: zoom needs at least 30 per second.
        let fps = max(30, Double(try await track.load(.nominalFrameRate)).rounded())
        let path = CameraPath(segments: segments, events: events, duration: duration.seconds, fps: fps)
        var config = AVVideoComposition.Configuration()
        config.customVideoCompositorClass = StudioCompositor.self
        config.instructions = [StudioInstruction(timeRange: CMTimeRange(start: .zero, duration: duration),
                                                 trackID: track.trackID, path: path, orientation: orientation(transform))]
        config.renderSize = size
        config.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        return AVVideoComposition(configuration: config)
    }
}
