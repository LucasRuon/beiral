import Foundation
import Testing
@testable import Beiral

@Suite struct Phase39Tests {
    @Test func videoLinkDroppedOnTheShelfIsRecognized() throws {
        let dir = TempDir()
        let video = try #require(TrayDrop.writeLink(URL(string: "https://youtu.be/abc123")!, title: nil, into: dir.url))
        #expect(VideoDownloader.videoLink(inWebloc: video)?.absoluteString == "https://youtu.be/abc123")
        let page = try #require(TrayDrop.writeLink(URL(string: "https://exemplo.com/artigo")!, title: "Artigo", into: dir.url))
        #expect(VideoDownloader.videoLink(inWebloc: page) == nil)
        #expect(VideoDownloader.videoLink(inWebloc: dir.write("nota.txt", "https://youtu.be/abc123")) == nil)
    }

    @Test func resolutionsAbove1080pRequireConversionAndFFmpeg() {
        let u = URL(string: "https://youtu.be/abc123")!, out = URL(fileURLWithPath: "/tmp")
        let high = VideoDownloader.arguments(url: u, output: out, partials: out, quality: .p2160)
        #expect(high.contains("res:2160") && high.contains("bv*+ba/b"))
        #expect(!high.contains("--postprocessor-args"))
        let normal = VideoDownloader.arguments(url: u, output: out, partials: out, quality: .p1080,
                                               ffmpeg: URL(fileURLWithPath: "/x/ffmpeg"))
        #expect(normal.contains("--ffmpeg-location") && normal.contains("/x/ffmpeg"))
        #expect(VideoDownloader.usable(.p2160, ffmpeg: false) == .p1080)
        #expect(VideoDownloader.usable(.p2160, ffmpeg: true) == .p2160)
        #expect(VideoQuality.available(ffmpeg: false).allSatisfy { !$0.converts })
        #expect(VideoQuality.available(ffmpeg: true) == VideoQuality.allCases)
    }

    @Test func recentlyWrittenSafariPackageKeepsTheWatcher() throws {
        let dir = TempDir()
        let plist = dir.write("filme.download/Info.plist", "x")
        let package = plist.deletingLastPathComponent()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: package.path)
        #expect(DownloadsMonitor.hasPartials(dir.url))
    }

    @Test func onlyFormatsUnsupportedByTheMacAreConverted() {
        #expect(VideoDownloader.playsNatively(0x61766331))   // avc1
        #expect(VideoDownloader.playsNatively(0x68766331))   // hvc1
        #expect(!VideoDownloader.playsNatively(0x61763031))  // av01
        #expect(!VideoDownloader.playsNatively(0x76703039))  // vp09
        #expect(!VideoDownloader.playsNatively(nil))
    }

    @Test func convertedFileReplacesTheDownload() throws {
        let dir = TempDir()
        let original = dir.write("filme 2160p.webm", "velho"), converted = dir.write("tmp/convertido.mp4", "novo")
        let done = try #require(VideoDownloader.replace(original, with: converted))
        #expect(done.lastPathComponent == "filme 2160p.mp4")
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(try String(contentsOf: done, encoding: .utf8) == "novo")
        // Without the converted file, nothing is deleted.
        #expect(VideoDownloader.replace(done, with: converted) == nil)
        #expect(FileManager.default.fileExists(atPath: done.path))
    }

    @Test func partialStalledForHoursKeepsASlowTimer() throws {
        let dir = TempDir()
        #expect(DownloadsMonitor.idleInterval(dir.url) == nil)
        _ = dir.write("video.mp4.crdownload", "x")
        #expect(DownloadsMonitor.idleInterval(dir.url) == 8)
        #expect(DownloadsMonitor.idleInterval(dir.url, now: Date(timeIntervalSinceNow: 7200)) == 60)
    }
}
