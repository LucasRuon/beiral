import AppKit
import Testing
@testable import Beiral

@Suite @MainActor struct MusicBarsTests {
    private func barsInWindow() -> (MusicBarsView, NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let bars = MusicBarsView(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
        window.contentView?.addSubview(bars)
        return (bars, window)
    }

    @Test func playbackAnimatesWithoutTimerOrSpectrum() {
        let (bars, window) = barsInWindow()
        bars.update(isPlaying: true, followsSpectrum: false)
        #expect(bars.isSimulating)
        #expect(!bars.hasTimer)
        bars.update(isPlaying: false, followsSpectrum: false)
        #expect(!bars.isSimulating)
        #expect(bars.barHeights.allSatisfy { abs($0 - 16 * 0.2) < 0.01 })
        window.close()
    }

    @Test func noTimerRunsOutsideTheWindow() {
        let (bars, window) = barsInWindow()
        bars.update(isPlaying: true, followsSpectrum: true)
        #expect(bars.hasTimer)
        bars.removeFromSuperview()
        #expect(!bars.hasTimer)
        #expect(!bars.isSimulating)
        window.close()
    }
}

@Suite struct ClosingPhaseTests {
    @Test @MainActor func shortcutsFollowMenuOrder() {
        #expect(Set(ShortcutAction.allCases.compactMap(\.workspace)) == Set(Workspace.allCases))
    }

    @Test func requestedVideoAppearsWithDownloadsDisabled() {
        let d = UserDefaults(suiteName: testSuiteName())!
        #expect(LiveActivity.Kind.videoDownload.isAllowed(master: false, d))
        #expect(!LiveActivity.Kind.download.isAllowed(master: true, d))
        #expect(LiveActivity.Kind.videoDownload.fullscreenItem == .downloads)
    }

    @Test func stalledPartialRemainsWatched() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(!DownloadsMonitor.hasPartials(dir))
        let part = dir.appendingPathComponent("video.mp4.part")
        try Data("x".utf8).write(to: part)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: part.path)
        #expect(DownloadsMonitor.scan(dir) == nil)
        #expect(DownloadsMonitor.hasPartials(dir))
        #expect(!DownloadsMonitor.hasPartials(dir, now: Date(timeIntervalSinceNow: 7200)))
    }
}
