import AVFoundation
import AppKit
import Testing
@testable import Beiral

/// Screen recording with a mock recorder: a real MP4 without capturing anything.
@MainActor
struct Phase60Tests {
    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("beiral-gravacao-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func folder(gif: Bool = false) throws -> RecordingFolder {
        try RecordingFolder.create(.init(asGIF: gif, scale: 2), in: root.appendingPathComponent("Gravacoes"))
    }

    private func session(_ folder: RecordingFolder, trashed: @escaping (URL) -> Void = { _ in },
                         now: @escaping () -> Date = Date.init) -> RecordingSession {
        let bin = root.appendingPathComponent("lixeira")
        return RecordingSession(folder: folder, makeRecorder: { FakeRecorder(url: $0, area: CGSize(width: 320, height: 200)) },
                                trash: { url in
                                    try? FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
                                    try? FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent))
                                    trashed(url)
                                }, now: now)
    }

    private func wait(_ seconds: Double = 0.5) async throws { try await Task.sleep(for: .seconds(seconds)) }

    @Test func recordingPausesResumesAndJoinsSegments() async throws {
        let folder = try folder()
        let session = session(folder)
        let began = Date()
        try await session.start()
        try await wait()
        try await session.pause()
        #expect(session.phase == .paused)
        let paused = session.elapsed
        try await wait(0.4)
        #expect(session.elapsed == paused) // paused time does not count
        try await session.resume()
        try await wait()
        await session.stop()
        let wall = Date().timeIntervalSince(began)
        #expect(folder.segments.count == 2)

        let out = root.appendingPathComponent("saida")
        let result = await RecordingAssembly.assemble(folder, name: "Gravação", into: out)
        #expect(result.problem == nil)
        #expect(result.files.map(\.lastPathComponent) == ["Gravação.mp4"])
        let duration = await RecordingAssembly.duration(try #require(result.files.first))
        // Measured against wall time to work even under load: the 0.4 s pause is excluded.
        #expect(duration > 0.7 && duration < wall - 0.3, "duração \(duration) de \(wall)")
        folder.removeIfEmpty()
        #expect(!FileManager.default.fileExists(atPath: folder.url.path))
    }

    @Test func pausingImmediatelyAfterResumingLeavesNoBrokenSegment() async throws {
        let folder = try folder()
        let session = session(folder)
        try await session.start()
        try await wait(0.3)
        try await session.pause()
        try await session.resume()
        try await session.pause()
        await session.stop()
        #expect(!folder.segments.isEmpty)
        for segment in folder.segments { #expect(await RecordingAssembly.isPlayable(segment)) }
    }

    @Test func consecutiveRequestsDoNotInterfere() async throws {
        let folder = try folder()
        let session = session(folder)
        try await session.start()
        try await wait(0.3)
        async let a: Void = session.pause()
        async let b: Void = session.resume()
        async let c: Void = session.pause()
        _ = try await (a, b, c)
        await session.stop()
        await session.stop()
        #expect(session.phase == .stopped)
        for segment in folder.segments { #expect(await RecordingAssembly.isPlayable(segment)) }
        try await session.resume() // recording cannot resume after stopping
        #expect(session.phase == .stopped)
    }

    @Test func restartingMovesRecordedContentToTrash() async throws {
        let folder = try folder()
        var trashed: [String] = []
        // A clock of its own: on a busy Mac, real time passes before the test reads it.
        var clock = Date()
        let session = session(folder, trashed: { trashed.append($0.lastPathComponent) }, now: { clock })
        try await session.start()
        try await wait()
        clock += 10
        #expect(session.elapsed == 10)
        try await session.restart()
        #expect(trashed == ["trecho-001.mp4"])
        #expect(session.elapsed == 0)
        try await wait(0.3)
        await session.stop()
        #expect(folder.segments.map(\.lastPathComponent) == ["trecho-002.mp4"])
    }

    @Test func insufficientJoiningSpaceLosesNothing() async throws {
        struct Full: Error {}
        let folder = try folder()
        let session = session(folder)
        try await session.start()
        try await wait()
        try await session.pause()
        try await session.resume()
        try await wait()
        await session.stop()

        let out = root.appendingPathComponent("saida")
        let result = await RecordingAssembly.assemble(folder, name: "Gravação", into: out) { _, dest in
            try Data("meio arquivo".utf8).write(to: dest)
            throw Full()
        }
        #expect(result.problem != nil)
        #expect(result.files.map(\.lastPathComponent) == ["Gravação (part 1).mp4", "Gravação (part 2).mp4"])
        for file in result.files { #expect(await RecordingAssembly.isPlayable(file)) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).count == 2) // the partial file was removed
    }

    @Test func segmentsRemainWithoutADestinationFolder() async throws {
        let folder = try folder()
        let session = session(folder)
        try await session.start()
        try await wait()
        await session.stop()
        let notAFolder = root.appendingPathComponent("arquivo")
        try Data().write(to: notAFolder)
        let result = await RecordingAssembly.assemble(folder, name: "Gravação", into: notAFolder.appendingPathComponent("x"))
        #expect(result.problem != nil)
        #expect(result.files == folder.segments)
        folder.removeIfEmpty()
        #expect(FileManager.default.fileExists(atPath: folder.url.path))
    }

    @Test func interruptedRecordingAppearsInRecovery() async throws {
        let recordings = root.appendingPathComponent("Gravacoes")
        let folder = try folder(gif: true)
        let first = FakeRecorder(url: folder.segmentURL(1), area: CGSize(width: 320, height: 200))
        try await first.start()
        try await wait()
        try await first.stop()
        // The segment open when the app crashed has no index.
        try Data(repeating: 7, count: 4096).write(to: folder.segmentURL(2))

        let pending = RecordingFolder.pending(in: recordings)
        #expect(pending.map(\.url.lastPathComponent) == [folder.url.lastPathComponent])
        #expect(pending.first?.manifest.asGIF == true)
        #expect(RecordingFolder.pending(in: recordings, excluding: folder.url).isEmpty)
        #expect(await RecordingAssembly.isPlayable(folder.segmentURL(1)))
        #expect(!(await RecordingAssembly.isPlayable(folder.segmentURL(2))))

        let result = await RecordingAssembly.assemble(folder, name: "Gravação", into: root.appendingPathComponent("saida"))
        #expect(result.files.count == 1)
        #expect(result.problem != nil)
        #expect(folder.segments.map(\.lastPathComponent) == ["trecho-002.mp4"]) // the incomplete segment is not deleted
    }

    @Test func videoProducesAGIF() async throws {
        let folder = try folder(gif: true)
        let session = session(folder)
        try await session.start()
        try await wait(0.8)
        await session.stop()
        let gif = root.appendingPathComponent("a.gif")
        try await GIFExporter.export(try #require(folder.segments.first), to: gif, fps: 10, maxWidth: 200)
        let source = try #require(CGImageSourceCreateWithURL(gif as CFURL, nil))
        #expect(CGImageSourceGetCount(source) >= 6)
        #expect(CaptureItem.Kind(gif) == .gif)
        #expect(CaptureItem.Kind(folder.segmentURL(1)) == .video)
        #expect(CaptureItem.Kind(root.appendingPathComponent("a.png")) == .image)
        #expect(GIFExporter.frameCount(duration: 121, fps: 15) > GIFExporter.maxFrames)
    }

    @Test func factoryOptionsExcludeSoundFromGIFs() throws {
        let name = "beiral-teste-\(UUID().uuidString)"
        let d = try #require(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        // Avoid `register(defaults:)`, which applies process-wide: write defaults only to this suite.
        for (key, value) in Preferences.factory where key.hasPrefix("record") { d.set(value, forKey: key) }
        let factory = RecordingOptions.current(gif: false, d)
        #expect(!factory.microphone && !factory.systemAudio && factory.fps == 30)
        #expect(!d.bool(forKey: Pref.recordCamera))
        #expect(d.string(forKey: Pref.recordKeys) == KeystrokeMode.off.rawValue)
        d.set(true, forKey: Pref.recordMicrophone)
        d.set(true, forKey: Pref.recordSystemAudio)
        #expect(RecordingOptions.current(gif: false, d).microphone)
        let gif = RecordingOptions.current(gif: true, d)
        #expect(!gif.microphone && !gif.systemAudio)
    }

    @Test func largeGIFShrinksToFitMemory() throws {
        #expect(GIFExporter.fittedWidth(video: CGSize(width: 1600, height: 1000), maxWidth: 800, frames: 100) == 800)
        #expect(GIFExporter.fittedWidth(video: CGSize(width: 600, height: 400), maxWidth: 800, frames: 100) == 600)
        let width = try #require(GIFExporter.fittedWidth(video: CGSize(width: 1600, height: 1000), maxWidth: 1280, frames: 1800))
        #expect(width < 600 && 1800 * width * (width * 1000 / 1600) * 4 <= GIFExporter.maxBytes)
        #expect(GIFExporter.fittedWidth(video: CGSize(width: 400, height: 1600), maxWidth: 800, frames: 1800) == nil)
    }

    @Test func videoDimensionsAreEven() {
        var o = RecordingOptions()
        #expect(o.pixelSize(area: CGSize(width: 301, height: 201), pointScale: 2) == (602, 402))
        o.resolution = .oneX
        #expect(o.pixelSize(area: CGSize(width: 301, height: 201), pointScale: 2) == (300, 200))
        o.resolution = .p720
        #expect(o.pixelSize(area: CGSize(width: 1280, height: 720), pointScale: 2) == (1280, 720))
        #expect(o.pixelSize(area: CGSize(width: 320, height: 200), pointScale: 2) == (640, 400)) // already smaller
    }

    @Test func diskSpaceIsMeasured() {
        #expect(DiskSpace.level(nil) == .fine)
        #expect(DiskSpace.level(DiskSpace.critical - 1) == .critical)
        #expect(DiskSpace.level(DiskSpace.warning - 1) == .low)
        #expect(DiskSpace.level(DiskSpace.warning) == .fine)
        #expect(DiskSpace.available(at: root.appendingPathComponent("que/nao/existe")) != nil)
    }

    @Test func notchShowsTimeAndState() {
        let a = RecordingController.activity(phase: .recording, elapsed: 75, gif: false)
        #expect(a.detail == "01:15" && a.title == "Recording" && !a.isDismissible)
        #expect(a.kind.isAllowed(master: false)) // appears even with activities disabled
        #expect(RecordingController.activity(phase: .paused, elapsed: 3700, gif: true).detail == "1:01:40")
        #expect(RecordingController.activity(phase: .saving, elapsed: 0, gif: true).title == "Creating the GIF")
        #expect(FullscreenItem.recording.defaultValue)
    }

    @Test func keysAreDisplayed() {
        let k: (Int, CGEventFlags, String, String) -> KeystrokeFormatter.Stroke? = KeystrokeFormatter.format(code:flags:name:typed:)
        #expect(k(8, .maskCommand, "C", "c") == .init(text: "⌘C", isShortcut: true))
        #expect(k(36, [], "", "\r") == .init(text: "↩", isShortcut: false))
        #expect(k(0, [], "A", "a") == .init(text: "a", isShortcut: false))
        #expect(k(0, .maskAlternate, "A", "å")?.isShortcut == false) // ⌥ types

        let model = InputOverlayModel()
        model.add(.init(text: "a", isShortcut: false), mode: .shortcuts)
        #expect(!model.keysVisible) // in shortcuts mode, typed text is hidden
        model.add(.init(text: "o", isShortcut: false), mode: .all)
        model.add(.init(text: "i", isShortcut: false), mode: .all)
        #expect(model.keys == "oi")
        model.add(.init(text: "⌘S", isShortcut: true), mode: .all)
        #expect(model.keys == "⌘S")
    }

    @Test func nameAndShortcutAreProvided() {
        let date = Date(timeIntervalSince1970: 0)
        #expect(RecordingController.baseName(pattern: nil, date: date, app: "Mac").hasPrefix("Recording "))
        #expect(RecordingController.baseName(pattern: "x {app}", date: date, app: "Mac") == "x Mac")
        #expect(ShortcutAction.shotRecord.captureAction == .record)
        #expect(ShortcutAction.shotRecord.standard.label == "⌃⇧9")
    }
}
