@preconcurrency import AVFoundation
import AppKit
import ScreenCaptureKit

/// One recording segment: starts, stops, and writes an MP4. Each pause closes a segment.
@MainActor
protocol SegmentRecorder: AnyObject {
    /// Called if recording stops unexpectedly (screen disconnected, disk full, or macOS stopped it).
    var onFailure: ((Error) -> Void)? { get set }
    func start() async throws
    /// Closes the file. Throws if it may be incomplete.
    func stop() async throws
    /// Beiral windows to include in the video (clicks, keys, camera).
    func include(_ windows: Set<CGWindowID>) async
}

/// Where and how to record. `rect` is in points from the screen top; `nil` means the entire screen.
struct RecordingTarget {
    var screen: NSScreen
    var rect: CGRect?
}

/// Records with ScreenCaptureKit (`SCRecordingOutput`).
@MainActor
final class ScreenRecorder: NSObject, SegmentRecorder {
    var onFailure: ((Error) -> Void)?
    private let url: URL
    private let target: RecordingTarget
    private let options: RecordingOptions
    private var included: Set<CGWindowID>
    private var stream: SCStream?
    private var events: StreamEvents?

    init(url: URL, target: RecordingTarget, options: RecordingOptions, include: Set<CGWindowID>) {
        self.url = url
        self.target = target
        self.options = options
        included = include
    }

    /// Excludes all Beiral UI (notch, bars, border) except what was requested for inclusion.
    private func filter(_ content: SCShareableContent) throws -> SCContentFilter {
        guard let display = content.displays.first(where: { $0.displayID == target.screen.displayID }) else {
            throw CaptureError.displayNotFound
        }
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        return SCContentFilter(display: display, excludingApplications: own,
                               exceptingWindows: content.windows.filter { included.contains($0.windowID) })
    }

    func start() async throws {
        try await Task.sleep(for: .milliseconds(150)) // allow newly opened windows to enter the system list
        let filter = try filter(try await ScreenCapture.content())
        let area = target.rect ?? CGRect(origin: .zero, size: filter.contentRect.size)
        let size = options.pixelSize(area: area.size, pointScale: CGFloat(filter.pointPixelScale))

        let config = SCStreamConfiguration()
        if let rect = target.rect { config.sourceRect = rect }
        config.width = size.width
        config.height = size.height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.fps))
        config.showsCursor = options.showsCursor
        config.queueDepth = 6
        config.capturesAudio = options.systemAudio
        config.excludesCurrentProcessAudio = true
        config.captureMicrophone = options.microphone
        if options.microphone, !options.microphoneID.isEmpty { config.microphoneCaptureDeviceID = options.microphoneID }

        let output = SCRecordingOutputConfiguration()
        output.outputURL = url
        output.outputFileType = .mp4
        output.videoCodecType = .h264

        let events = StreamEvents()
        events.onFailure = { [weak self] error in self?.onFailure?(error) }
        let stream = SCStream(filter: filter, configuration: config, delegate: events)
        // Empty outputs prevent ScreenCaptureKit dropped-frame warnings.
        try stream.addStreamOutput(events, type: .screen, sampleHandlerQueue: events.queue)
        if options.systemAudio { try stream.addStreamOutput(events, type: .audio, sampleHandlerQueue: events.queue) }
        if options.microphone { try stream.addStreamOutput(events, type: .microphone, sampleHandlerQueue: events.queue) }
        try stream.addRecordingOutput(SCRecordingOutput(configuration: output, delegate: events))
        self.events = events
        self.stream = stream
        try await stream.startCapture()
    }

    func include(_ windows: Set<CGWindowID>) async {
        guard windows != included else { return }
        included = windows
        guard let stream, let content = try? await ScreenCapture.content(), let filter = try? filter(content) else { return }
        try? await stream.updateContentFilter(filter)
    }

    func stop() async throws {
        guard let stream, let events else { return }
        self.stream = nil
        try await events.finish(stream)
    }
}

/// ScreenCaptureKit notifications arrive off the main thread; they become a single response here.
private final class StreamEvents: NSObject, SCStreamDelegate, SCRecordingOutputDelegate, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.lucasruon.Beiral.gravacao")
    /// Read and written only on the main thread.
    var onFailure: (@MainActor (Error) -> Void)?
    private var waiting: CheckedContinuation<Void, Error>?
    private var failure: Error?
    private var finished = false

    @MainActor func finish(_ stream: SCStream) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            if finished {
                // The file failed, but the stream may still be capturing the screen and microphone.
                Task { @MainActor in
                    try? await stream.stopCapture()
                    self.complete(c)
                }
                return
            }
            waiting = c
            Task { @MainActor in
                do { try await stream.stopCapture() } catch { self.done(error) }
            }
            // Avoids waiting forever if macOS never reports that the file closed.
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { MainActor.assumeIsolated { self.done(nil) } }
        }
    }

    private func complete(_ c: CheckedContinuation<Void, Error>) {
        if let failure { c.resume(throwing: failure) } else { c.resume() }
    }

    @MainActor private func done(_ error: Error?) {
        if let error, failure == nil { failure = error }
        finished = true
        guard let c = waiting else { return }
        waiting = nil
        complete(c)
    }

    private func report(_ error: Error?) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                // If nobody is waiting for completion, this is an unrequested stop.
                let unexpected = self.waiting == nil && !self.finished
                self.done(error)
                if unexpected, let error { self.onFailure?(error) }
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {}
    func stream(_ stream: SCStream, didStopWithError error: Error) { report(error) }
    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) { report(nil) }
    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) { report(error) }
}

/// Only with `BEIRAL_DEBUG` and `BEIRAL_FAKE_SCREEN` (and in tests): records a real MP4 with fake drawings, without
/// capturing anything or requiring Screen Recording permission.
@MainActor
final class FakeRecorder: SegmentRecorder {
    var onFailure: ((Error) -> Void)?
    private let url: URL
    private let size: (width: Int, height: Int)
    private let fps: Int
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var loop: Task<Void, Never>?
    private var started = Date()
    private var frames = 0

    init(url: URL, area: CGSize, fps: Int = 30) {
        self.url = url
        // Small by design: the test checks the workflow, not image quality.
        let k = min(1, 640 / max(area.width, area.height, 1))
        size = (max(2, Int(area.width * k) / 2 * 2), max(2, Int(area.height * k) / 2 * 2))
        self.fps = min(fps, 15)
    }

    func start() async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
        ])
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CaptureError.encodingFailed }
        writer.startSession(atSourceTime: .zero)
        self.writer = writer
        self.input = input
        self.adaptor = adaptor
        started = Date()
        append()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1000 / (self?.fps ?? 15)))
                if Task.isCancelled { return }
                self?.append()
            }
        }
    }

    private func append() {
        guard let writer, let input, let adaptor, writer.status == .writing else {
            if let error = writer?.error { fail(error) }
            return
        }
        guard input.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool else { return }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: size.width, height: size.height,
                               bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            frames += 1
            ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.3, blue: 0.55, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
            ctx.setFillColor(CGColor(srgbRed: 0.95, green: 0.7, blue: 0.2, alpha: 1))
            let side = size.height / 4
            ctx.fill(CGRect(x: (frames * 7) % max(1, size.width - side), y: size.height / 3, width: side, height: side))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let time = CMTime(seconds: Date().timeIntervalSince(started), preferredTimescale: 600)
        if !adaptor.append(buffer, withPresentationTime: time), let error = writer.error { fail(error) }
    }

    private func fail(_ error: Error) {
        guard loop != nil else { return }
        loop?.cancel()
        loop = nil
        onFailure?(error)
    }

    func include(_ windows: Set<CGWindowID>) async {}

    func stop() async throws {
        loop?.cancel()
        loop = nil
        guard let writer, let input else { return }
        self.writer = nil
        guard writer.status == .writing else { throw writer.error ?? CaptureError.encodingFailed }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: Date().timeIntervalSince(started), preferredTimescale: 600))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CaptureError.encodingFailed }
    }
}
