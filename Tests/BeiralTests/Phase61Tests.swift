import AVFoundation
import AppKit
import Testing
@testable import Beiral

/// Video editor and automatic zoom, using videos generated here.
@MainActor
struct Phase61Tests {
    private let dir = TempDir()

    // MARK: Test video

    /// Different-colored quadrants; the top left changes gray level every second (40·s). Includes a 440 Hz tone.
    private func video(_ name: String = "v.mp4", seconds: Int = 4, width: Int = 320, height: Int = 200,
                       audio: Bool = false, rotated: Bool = false, audioSeconds: Int? = nil) async throws -> URL {
        let url = dir.url.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        if rotated { input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0) }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        var sound: AVAssetWriterInput?
        if audio {
            let s = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000,
            ])
            writer.add(s)
            sound = s
        }
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        // Write all audio first: interleaving it with a few frames would make the recorder wait for each stream.
        if let sound { sound.append(try tone(seconds: audioSeconds ?? seconds)); sound.markAsFinished() }
        for i in 0..<seconds * 10 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &buffer)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            let ctx = try #require(CGContext(
                data: CVPixelBufferGetBaseAddress(pixels), width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            let w = width / 2, h = height / 2
            let gray = CGFloat(40 * (i / 10)) / 255
            // In CGContext, y increases upward: y = h is the top half.
            for (rect, color) in [(CGRect(x: 0, y: h, width: w, height: h), [gray, gray, gray]),
                                  (CGRect(x: w, y: h, width: w, height: h), [1, 0, 0]),
                                  (CGRect(x: 0, y: 0, width: w, height: h), [0, 1, 0]),
                                  (CGRect(x: w, y: 0, width: w, height: h), [0, 0, 1])] {
                ctx.setFillColor(CGColor(srgbRed: color[0], green: color[1], blue: color[2], alpha: 1))
                ctx.fill(rect)
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            #expect(adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 10)))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(max(seconds, audioSeconds ?? 0)), timescale: 1))
        await writer.finishWriting()
        #expect(writer.status == .completed)
        return url
    }

    private func tone(seconds: Int) throws -> CMSampleBuffer {
        let rate = 44100, count = seconds * rate
        var format = AudioStreamBasicDescription(
            mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var description: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &format, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &description)
        var samples = (0..<count).map { Int16(8000 * sin(2 * .pi * 440 * Double($0) / Double(rate))) }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count * 2, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: count * 2, flags: 0,
                                           blockBufferOut: &block)
        let data = try #require(block)
        _ = samples.withUnsafeMutableBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: data, offsetIntoDestination: 0, dataLength: $0.count)
        }
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: data, formatDescription: try #require(description), sampleCount: count,
            presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &buffer)
        return try #require(buffer)
    }

    private struct Info { var duration: Double; var size: CGSize; var audio: Int }

    private func info(_ url: URL) async throws -> Info {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
        return Info(duration: try await asset.load(.duration).seconds,
                    size: StudioRender.displaySize(natural: natural, transform: transform),
                    audio: try await asset.loadTracks(withMediaType: .audio).count)
    }

    private func image(_ url: URL, at time: Double) async throws -> CGImage {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        g.appliesPreferredTrackTransform = true
        g.requestedTimeToleranceBefore = .zero
        g.requestedTimeToleranceAfter = .zero
        return try await g.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
    }

    /// The color at (x, y), with coordinates from 0 to 1 measured from the top left.
    private func color(_ image: CGImage, _ x: Double, _ y: Double) throws -> (r: Int, g: Int, b: Int) {
        var pixel = [UInt8](repeating: 0, count: 4)
        let ctx = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let px = CGFloat(Int(x * Double(image.width))), py = CGFloat(Int(y * Double(image.height)))
        ctx.draw(image, in: CGRect(x: -px, y: py - CGFloat(image.height - 1), width: CGFloat(image.width),
                                   height: CGFloat(image.height)))
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    private func isRed(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.r > 180 && c.g < 90 && c.b < 90 }
    private func isBlue(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.b > 180 && c.r < 90 && c.g < 90 }

    // MARK: Timeline

    @Test func clipsCanBeSplitRemovedAndTrimmed() throws {
        var t = EditTimeline(duration: 10)
        #expect(!t.hasEdits && t.keptRanges == [0...10])
        let split = t.split(at: 4)
        let second = try #require(split)
        #expect(t.split(at: 4.05) == nil) // too close to the edge
        t.split(at: 7)
        t.toggleRemoved(id: second)
        #expect(t.keptRanges == [0...4, 7...10] && t.finalDuration == 7)
        t.trim(start: 1)
        t.trim(end: 9)
        #expect(t.keptRanges == [1...4, 7...9])
        #expect(t.skipTarget(from: 0.5) == 1)
        #expect(t.skipTarget(from: 2) == nil)
        #expect(t.skipTarget(from: 6.999) == nil) // rounded to just before the boundary: already in the segment
        #expect(t.skipTarget(from: 5) == 7)
        #expect(t.skipTarget(from: 9.5) == 10)
        t.trim(start: 100) // does not go past the end
        #expect(t.trimStart == 9 - EditTimeline.minimumPiece)
        t.reset()
        #expect(!t.hasEdits)
    }

    @Test func zoomsAndEventsUseTrimmedTime() throws {
        let zoom = [ZoomSegment(start: 1, end: 6), ZoomSegment(start: 8, end: 9)]
        let ranges = [0.0...3, 5.0...10]
        let mapped = zoom.remapped(keeping: ranges)
        #expect(mapped.map(\.start) == [1, 6] && mapped.map(\.end) == [4, 7]) // anything spanning the cut stays in one piece

        var events = StudioEvents()
        events.addMove(t: 0, x: 0.1, y: 0.1)
        events.addMove(t: 4, x: 0.9, y: 0.9)
        events.clicks = [.init(t: 1, x: 0.1, y: 0.1), .init(t: 4, x: 0.5, y: 0.5), .init(t: 6, x: 0.9, y: 0.9)]
        events.keys = [.init(t: 4), .init(t: 7)]
        let cut = events.remapped(keeping: ranges)
        #expect(cut.clicks.map(\.t) == [1, 4] && cut.keys.map(\.t) == [5])
        #expect(cut.position(at: 3.5)?.x == 0.9) // the position after the cut, not before it
    }

    @Test func stationaryPointerDoesNotDrag() {
        var events = StudioEvents()
        events.addMove(t: 0, x: 0.2, y: 0.2)
        events.addMove(t: 1, x: 0.2, y: 0.2)
        events.addMove(t: 10, x: 0.8, y: 0.8)
        #expect(events.position(at: 5)?.x == 0.2)
    }

    // MARK: Automatic zoom

    @Test func zoomFollowsClicksAndTyping() {
        var events = StudioEvents()
        events.clicks = [.init(t: 2, x: 0.2, y: 0.2), .init(t: 2.5, x: 0.4, y: 0.4), .init(t: 20, x: 0.8, y: 0.8),
                         .init(t: 25, x: 0.5, y: 0.5, right: true)]
        events.keys = (0..<10).map { .init(t: 10 + Double($0) * 0.2) }
        let found = SmartZoom.segments(for: events, duration: 30)
        #expect(found.count == 3) // the first two clicks together, typing, and the last click; right-clicks do not count
        #expect(found.first?.start == 1.5 && abs((found.first?.focus.x ?? 0) - 0.3) < 0.001)
        #expect(found[1].scale == StudioTuning.typingZoom)
        #expect(SmartZoom.segments(for: StudioEvents(), duration: 30).isEmpty)
        let edge = SmartZoom.segments(for: StudioEvents(clicks: [.init(t: 0.1, x: 0, y: 0)]), duration: 1)
        #expect(edge.first?.start == 0 && edge.first?.end == 1)
    }

    @Test func repeatedClicksDoNotOverlapBlocks() {
        let events = StudioEvents(clicks: (0..<20).map { .init(t: 0.5 + Double($0), x: 0.5, y: 0.5) })
        let found = SmartZoom.segments(for: events, duration: 30)
        #expect(found.count > 1)
        for (a, b) in zip(found, found.dropFirst()) { #expect(a.end <= b.start, "\(a.end) \(b.start)") }
    }

    @Test func zoomPathStaysInsideTheFrame() {
        let segment = ZoomSegment(start: 2, end: 4, followCursor: false, focus: CGPoint(x: 1, y: 1))
        let path = CameraPath(segments: [segment], events: nil, duration: 8)
        #expect(path.visibleRect(at: 0) == CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(path.visibleRect(at: 3) == CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
        #expect(path.visibleRect(at: 7).width == 1)
        for i in 0..<80 {
            let r = path.visibleRect(at: Double(i) / 10)
            #expect(r.minX >= 0 && r.maxX <= 1.0001 && r.minY >= 0 && r.maxY <= 1.0001)
        }
    }

    @Test func recorderLogsOnlyInsideTheAreaAndOutsidePauses() {
        var time: Double? = 1
        let recorder = StudioEventRecorder(area: CGRect(x: 100, y: 100, width: 200, height: 100)) { time }
        recorder.click(CGPoint(x: 150, y: 175), right: false)
        recorder.click(CGPoint(x: 50, y: 175), right: false) // outside the area
        recorder.move(CGPoint(x: 500, y: 0)) // the pointer is clamped to the edge
        time = nil
        recorder.key()
        recorder.click(CGPoint(x: 150, y: 175), right: false)
        #expect(recorder.events.clicks == [.init(t: 1, x: 0.25, y: 0.25)])
        #expect(recorder.events.moves == [.init(t: 1, x: 1, y: 1)])
        #expect(recorder.events.keys.isEmpty)
    }

    @Test func eventsFollowRenamedAndCopiedVideos() async throws {
        let folder = dir.url.appendingPathComponent("Studio")
        let url = try await video(seconds: 1)
        var events = StudioEvents()
        events.clicks = [.init(t: 0.5, x: 0.5, y: 0.5)]
        StudioEventStore.save(events, for: url, in: folder)
        let other = dir.url.appendingPathComponent("outro nome.mp4")
        try FileManager.default.moveItem(at: url, to: other)
        #expect(StudioEventStore.load(for: other, in: folder) == events)
        #expect(StudioEventStore.load(for: try await video("b.mp4", seconds: 2), in: folder) == nil)
        for i in 0..<5 { try Data().write(to: folder.appendingPathComponent("\(i).json")) }
        StudioEventStore.prune(folder, keeping: 3)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 3)
    }

    // MARK: Export

    @Test func exportWithCutsKeepsTheCorrectSegments() async throws {
        let source = try await video(audio: true)
        let before = try Data(contentsOf: source)
        let out = dir.url.appendingPathComponent("saida/a.mp4")
        try await VideoExport.mp4(VideoRecipe(source: source, ranges: [0...1, 2...3.5]), to: out)
        let result = try await info(out)
        #expect(abs(result.duration - 2.5) < 0.15, "duração \(result.duration)")
        #expect(result.size == CGSize(width: 320, height: 200) && result.audio == 1)
        // The second segment starts at second 2 of the original: gray level 80.
        let first = try color(try await image(out, at: 0.5), 0.25, 0.25).r
        let second = try color(try await image(out, at: 1.5), 0.25, 0.25).r
        #expect(first < 25 && abs(second - 80) < 25, "\(first) \(second)")
        #expect(try Data(contentsOf: source) == before) // the original is unchanged
    }

    @Test func silentExportIsSmaller() async throws {
        let source = try await video(seconds: 1, width: 1600, height: 1000, audio: true)
        let out = dir.url.appendingPathComponent("b.mp4")
        try await VideoExport.mp4(VideoRecipe(source: source, ranges: [0...1], resolution: .p720, muted: true), to: out)
        let result = try await info(out)
        #expect(result.size == CGSize(width: 1152, height: 720) && result.audio == 0)
        #expect(isRed(try color(try await image(out, at: 0.5), 0.75, 0.25)))
        #expect(VideoResolution.p1080.size(CGSize(width: 3456, height: 2234)) == CGSize(width: 1670, height: 1080))
        #expect(VideoResolution.p1080.size(CGSize(width: 640, height: 400)) == CGSize(width: 640, height: 400))
        #expect(VideoResolution.p720.size(CGSize(width: 1080, height: 1920)) == CGSize(width: 720, height: 1280))
    }

    @Test func zoomExportTargetsTheCorrectPoint() async throws {
        let source = try await video()
        let out = dir.url.appendingPathComponent("z.mp4")
        let zoom = ZoomSegment(start: 1, end: 3, scale: 2, followCursor: false, focus: CGPoint(x: 0.75, y: 0.25))
        try await VideoExport.mp4(VideoRecipe(source: source, ranges: [0...4], zoom: [zoom]), to: out)
        // Without zoom, the bottom right is blue; zoomed into the top right quadrant, everything is red.
        #expect(isBlue(try color(try await image(out, at: 0.1), 0.75, 0.75)))
        let zoomed = try await image(out, at: 2.5)
        let corner = try color(zoomed, 0.75, 0.75), other = try color(zoomed, 0.1, 0.1)
        #expect(isRed(corner) && isRed(other), "\(corner) \(other)")
        #expect(try await info(out).size == CGSize(width: 320, height: 200))
        // The exported frame matches the preview at that instant.
        let frame = try await VideoExport.frame(VideoRecipe(source: source, ranges: [0...4], zoom: [zoom]), at: 2.5)
        #expect(isRed(try color(frame, 0.75, 0.75)))
    }

    @Test func phoneVideoExportsUpright() async throws {
        let source = try await video(seconds: 1, rotated: true)
        #expect(try await info(source).size == CGSize(width: 200, height: 320))
        let expected = try await image(source, at: 0.5)
        let zoom = ZoomSegment(start: 0, end: 0.2, scale: 1.2)
        let out = dir.url.appendingPathComponent("r.mp4")
        try await VideoExport.mp4(VideoRecipe(source: source, ranges: [0...1], zoom: [zoom]), to: out)
        #expect(try await info(out).size == CGSize(width: 200, height: 320))
        // After zoom ends, the frame matches the original at the same position.
        let exported = try await VideoExport.frame(VideoRecipe(source: source, ranges: [0...1], zoom: [ZoomSegment(start: 5, end: 6)]), at: 0.9)
        for (x, y) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] {
            let a = try color(expected, x, y), b = try color(exported, x, y)
            #expect(abs(a.r - b.r) < 40 && abs(a.g - b.g) < 40 && abs(a.b - b.b) < 40, "\(x),\(y): \(a) \(b)")
        }
    }

    @Test func gifIncludesCutsAndFrame() async throws {
        let source = try await video(audio: true)
        let out = dir.url.appendingPathComponent("a.gif")
        try await VideoExport.gif(VideoRecipe(source: source, ranges: [0...0.5, 3...4]), fps: 10, to: out)
        let gif = try #require(CGImageSourceCreateWithURL(out as CFURL, nil))
        #expect(CGImageSourceGetCount(gif) == 15)
        let last = try #require(CGImageSourceCreateImageAtIndex(gif, 14, nil))
        let lastGray = try color(last, 0.25, 0.25).r
        #expect(abs(lastGray - 120) < 30, "\(lastGray)")
        let frame = try await VideoExport.frame(VideoRecipe(source: source, ranges: [0...4]), at: 2.5)
        let gray = try color(frame, 0.25, 0.25).r
        #expect(frame.width == 320 && abs(gray - 80) < 25, "\(gray)")
    }

    @Test func gifDurationMatchesVideoDuration() {
        for fps in [10, 15, 20, 30] {
            let total = (0..<fps * 4).reduce(0) { $0 + GIFExporter.delay(frame: $1, fps: fps) }
            #expect(abs(total - 4) < 0.011, "\(fps): \(total)")
        }
    }

    @Test func emptyOrFailedExportLeavesNoFile() async throws {
        let source = try await video(seconds: 1)
        let out = dir.url.appendingPathComponent("nada.mp4")
        await #expect(throws: (any Error).self) {
            try await VideoExport.mp4(VideoRecipe(source: source, ranges: []), to: out)
        }
        #expect(!FileManager.default.fileExists(atPath: out.path))
        let cancelled = Task { try await VideoExport.gif(VideoRecipe(source: source, ranges: [0...1]), fps: 10, to: out) }
        cancelled.cancel()
        _ = await cancelled.result
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    @Test func audioLongerThanTheImageDoesNotCrashPreview() async throws {
        let source = try await video(seconds: 1, audio: true, audioSeconds: 3)
        let asset = AVURLAsset(url: source)
        let composition = try await StudioRender.videoComposition(
            for: asset, size: CGSize(width: 320, height: 200), segments: [ZoomSegment(start: 0, end: 1)], events: nil)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.videoComposition = composition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let last = try await generator.image(at: CMTime(seconds: 2.5, preferredTimescale: 600)).image
        #expect(last.width == 320)
    }

    @Test func nameClaimedDuringExportIsNotOverwritten() async throws {
        let source = try await video(seconds: 1)
        let out = dir.write("a (editado).mp4", "outro")
        let saved = try await VideoExport.mp4(VideoRecipe(source: source, ranges: [0...1]), to: out)
        #expect(saved != out)
        #expect(try String(contentsOf: out, encoding: .utf8) == "outro")
    }

    // MARK: Editor model

    @Test func modelSupportsUndoRedoAndPendingChanges() async throws {
        let source = try await video(audio: true)
        var events = StudioEvents()
        events.clicks = [.init(t: 2, x: 0.5, y: 0.5)]
        let model = VideoEditorModel(url: source, events: events)
        #expect(!model.isDirty) // nothing to lose before loading
        try await model.load()
        #expect(model.hasAudio && abs(model.duration - 4) < 0.05 && !model.isDirty && !model.canUndo)
        model.playhead = 2
        model.split()
        #expect(model.timeline.pieces.count == 2 && model.isDirty)
        model.toggleRemoved() // the newly created segment
        #expect(abs(model.timeline.finalDuration - 2) < 0.05)
        model.selectedPiece = model.timeline.pieces.first?.id
        model.toggleRemoved() // the last remaining segment cannot be removed
        #expect(abs(model.timeline.finalDuration - 2) < 0.05)
        model.undo()
        model.undo()
        #expect(model.timeline.pieces.count == 1 && !model.isDirty)
        model.redo()
        #expect(model.timeline.pieces.count == 2)
        model.resetCuts()
        #expect(!model.isDirty) // returning to the full video leaves no unsaved changes

        model.autoZoom()
        #expect(model.zoom.count == 1)
        model.addZoom()
        #expect(model.zoom.count == 2)
        // An entire drag is a single undo step.
        let segment = try #require(model.zoom.first)
        model.beginGesture()
        for delta in [0.1, 0.2, 0.3] { model.dragZoom(segment, edge: .whole, by: delta) }
        model.endGesture()
        model.undo()
        #expect(model.zoom.first == segment)
        model.dragZoom(segment, edge: .start, by: 100)
        #expect(try #require(model.zoom.first { $0.id == segment.id }).duration >= 0.5)

        model.markExported(model.edit)
        #expect(!model.isDirty)
        #expect(model.recipe.ranges == model.timeline.keptRanges)
    }
}
