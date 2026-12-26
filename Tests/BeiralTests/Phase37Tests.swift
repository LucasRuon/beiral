import AppKit
import AVFoundation
import Testing
@testable import Beiral

@Suite struct VideoQualityTests {
    private func arguments(_ q: VideoQuality) -> [String] {
        VideoDownloader.arguments(url: URL(string: "https://youtu.be/a")!, output: URL(fileURLWithPath: "/tmp/o"),
                                  partials: URL(fileURLWithPath: "/tmp/p"), quality: q)
    }

    @Test func automaticQualityDoesNotLimitResolution() {
        let a = arguments(.auto)
        #expect(!a.contains("-S"))
        #expect(a.contains { $0.hasSuffix("[%(id).64B].%(ext)s") })
    }

    @Test func chosenQualityOrdersOptionsAndMarksTheName() {
        let a = arguments(.p720)
        #expect(a.firstIndex(of: "-S").map { a[$0 + 1] } == "res:720")
        #expect(a.contains { $0.hasSuffix("[%(id).64B] 720p.%(ext)s") })
    }

    @Test func titleIsRead() {
        #expect(VideoDownloader.parse("TITLE:Um: vídeo") == .title("Um: vídeo"))
    }

    @Test func missingFolderFallsBackToDownloads() {
        let dir = TempDir()
        let d = UserDefaults(suiteName: testSuiteName())!
        #expect(VideoFolder.current(d) == VideoFolder.downloads)
        d.set(dir.url.path, forKey: Pref.videoFolder)
        #expect(VideoFolder.current(d).path == dir.url.path)
        d.set(dir.file("nao-existe").path, forKey: Pref.videoFolder)
        #expect(VideoFolder.current(d) == VideoFolder.downloads)
        d.set(dir.write("arquivo", "x").path, forKey: Pref.videoFolder)
        #expect(VideoFolder.current(d) == VideoFolder.downloads)
    }
}

@MainActor @Suite struct VideoHistoryTests {
    @Test func twentyUniqueItemsPersist() throws {
        let dir = TempDir()
        let store = dir.file("h.json")
        let history = VideoHistory(file: store)
        for i in 0..<22 { history.add(VideoRecord(file: dir.write("\(i).mp4", "v"), site: "youtube.com")) }
        history.add(VideoRecord(file: dir.file("5.mp4"), title: "De novo"))
        #expect(history.records.count == VideoHistory.limit)
        #expect(history.records.first?.title == "De novo")
        #expect(history.records.filter { $0.path == dir.file("5.mp4").path }.count == 1)
        #expect(VideoHistory(file: store).records == history.records)
        let mode = try FileManager.default.attributesOfItem(atPath: store.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func clearingAndRemovingPreserveTheFile() {
        let dir = TempDir()
        let video = dir.write("a.mp4", "v")
        let history = VideoHistory(file: dir.file("h.json"))
        history.add(VideoRecord(file: video))
        history.remove(history.records[0])
        history.add(VideoRecord(file: video))
        history.clear()
        #expect(history.records.isEmpty)
        #expect(FileManager.default.fileExists(atPath: video.path))
    }

    @Test func missingFileIsOnlyHidden() throws {
        let dir = TempDir()
        let video = dir.write("a.mp4", "v")
        let history = VideoHistory(file: dir.file("h.json"))
        history.add(VideoRecord(file: video))
        try FileManager.default.removeItem(at: video)
        #expect(history.available.isEmpty)
        #expect(history.records.count == 1)
    }

    @Test func websiteWithoutPrefixIsRecognized() {
        #expect(VideoRecord.site(of: URL(string: "https://www.youtube.com/watch?v=a")!) == "youtube.com")
        #expect(VideoRecord.site(of: URL(string: "https://m.tiktok.com/x")!) == "tiktok.com")
        #expect(VideoRecord.site(of: URL(string: "https://youtu.be/a")!) == "youtube.com")
    }

    @Test func fileIsCopiedToTheClipboard() {
        let dir = TempDir()
        let video = dir.write("a.mp4", "v")
        let board = NSPasteboard(name: NSPasteboard.Name(testSuiteName()))
        defer { board.releaseGlobally() }
        #expect(VideoClipboard.copy(video, to: board))
        let urls = board.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]
        #expect(urls?.first?.lastPathComponent == "a.mp4")
        #expect(!VideoClipboard.copy(dir.file("nada.mp4"), to: board))
    }
}

@Suite struct VideoTrimTests {
    @Test func trimHandlesDoNotCross() {
        var r = TrimRange(duration: 10)
        #expect(r.isWhole && r.isValid)
        r.setStart(20)
        #expect(r.start == 9)
        r.setEnd(0)
        #expect(r.end == 10)
        r.setStart(2)
        r.setEnd(2.1)
        #expect(r.length == 1)
        r.setStart(-5)
        #expect(r.start == 0 && !r.isWhole)
    }

    @Test func videoShorterThanMinimumRemainsWhole() {
        var r = TrimRange(duration: 0.4)
        r.setStart(0.2)
        r.setEnd(0.1)
        #expect(r.start == 0 && r.end == 0.4 && r.isValid)
        #expect(!TrimRange(duration: 0).isValid)
    }

    @Test func minimumClipLengthHandlesFractionalArithmetic() {
        var r = TrimRange(duration: 10)
        r.setStart(0.4)
        r.setEnd(0)
        #expect(r.isValid)
    }

    @Test(.enabled(if: VideoTrimmer.ffmpeg != nil)) @MainActor
    func trimsRunOneAtATimeAndCancellationLeavesNothing() async throws {
        let dir = TempDir()
        let source = dir.file("v.mp4")
        try await Tools.run(VideoTrimmer.ffmpeg!, ["-v", "error", "-f", "lavfi", "-i", "testsrc=duration=20:size=640x480:rate=30",
                                                   "-c:v", "h264_videotoolbox", source.path], failure: "gerar")
        let history = VideoHistory(file: dir.file("h.json"))
        let board = NSPasteboard(name: NSPasteboard.Name(testSuiteName()))
        defer { board.releaseGlobally() }
        let exporter = VideoExporter(history: history, pasteboard: board)
        var range = TrimRange(duration: 20)
        range.setEnd(15)
        #expect(exporter.export(source, range: range, copy: false))
        #expect(!exporter.export(source, range: range, copy: false))
        exporter.cancel()
        #expect(exporter.state == .idle)
        try await Task.sleep(for: .seconds(1))
        #expect(history.records.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: dir.file("v (corte).mp4").path))

        // After cancellation, another trim runs without overwriting anything copied in between.
        #expect(exporter.export(source, range: range, copy: true))
        board.clearContents()
        board.setString("outra coisa", forType: .string)
        for _ in 0..<200 where exporter.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        #expect(history.records.count == 1)
        #expect(board.string(forType: .string) == "outra coisa")
    }

    @Test func labelsAreProvided() {
        for (seconds, english, portuguese) in [(0, "0:00.0", "0:00,0"), (62.46, "1:02.5", "1:02,5"),
                                               (3661, "1:01:01.0", "1:01:01,0"), (59.96, "1:00.0", "1:00,0")] {
            #expect(TrimRange.label(seconds, language: .english) == english)
            #expect(TrimRange.label(seconds, language: .portuguese) == portuguese)
        }
    }

    @Test func rateUsesSize() {
        #expect(VideoTrimmer.videoBitrate(bytes: 0, duration: 10) == 8_000_000)
        #expect(VideoTrimmer.videoBitrate(bytes: 5_000_000, duration: 10) == 4_800_000)
        #expect(VideoTrimmer.videoBitrate(bytes: 1000, duration: 100) == 1_000_000)
        #expect(VideoTrimmer.videoBitrate(bytes: 10_000_000_000, duration: 10) == 40_000_000)
    }

    @Test(.enabled(if: VideoTrimmer.ffmpeg != nil))
    func trimmingPreservesTheOriginal() async throws {
        let dir = TempDir()
        let source = dir.file("v [a].mp4")
        try await Tools.run(VideoTrimmer.ffmpeg!, ["-v", "error", "-f", "lavfi", "-i", "testsrc=duration=4:size=320x240:rate=30",
                                                   "-f", "lavfi", "-i", "sine=duration=4", "-c:v", "h264_videotoolbox",
                                                   "-c:a", "aac", "-shortest", source.path], failure: "gerar")
        let before = try Data(contentsOf: source)
        var range = TrimRange(duration: 4)
        range.setStart(1)
        range.setEnd(2.5)
        let cut = try await VideoTrimmer.export(source, range: range)
        #expect(cut.lastPathComponent == "v [a] (trimmed).mp4")
        let seconds = try await AVURLAsset(url: cut).load(.duration).seconds
        #expect(abs(seconds - 1.5) < 0.15)
        #expect(try Data(contentsOf: source) == before)
        // A second trim does not overwrite the first.
        let second = try await VideoTrimmer.export(source, range: range)
        #expect(second != cut)
    }

    @Test func invalidFileLeavesNoResidue() async {
        let dir = TempDir()
        let source = dir.write("ruim.mp4", "não é vídeo")
        var range = TrimRange(duration: 4)
        range.setEnd(2)
        await #expect(throws: VideoTrimmer.Failure.self) { try await VideoTrimmer.export(source, range: range) }
        #expect((try? FileManager.default.contentsOfDirectory(atPath: dir.url.path))?.count == 1)
    }
}

private extension TempDir {
    func file(_ name: String) -> URL { url.appendingPathComponent(name) }
}
