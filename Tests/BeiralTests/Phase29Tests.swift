import AppKit
import Foundation
import Testing
@testable import Beiral

private func tempDir() -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("beiral-f29-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Suite struct DownloadFinishTests {
    private func write(_ url: URL, _ text: String = "abc") throws { try Data(text.utf8).write(to: url) }

    @Test func renamedToAnotherNameIsFoundByInode() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let part = dir.appendingPathComponent("Não confirmado 123.crdownload")
        try write(part)
        let seen = try #require(DownloadsMonitor.partials(dir).first)
        try FileManager.default.moveItem(at: part, to: dir.appendingPathComponent("relatorio.pdf"))
        #expect(DownloadsMonitor.finished(seen, in: dir)?.lastPathComponent == "relatorio.pdf")
    }

    @Test func safariPackageDeliversTheInnerFile() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let package = dir.appendingPathComponent("video.mp4.download")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try write(package.appendingPathComponent("video.mp4"))
        let seen = try #require(DownloadsMonitor.partials(dir).first)
        // Safari chooses another name when an identical filename already exists.
        try FileManager.default.moveItem(at: package.appendingPathComponent("video.mp4"), to: dir.appendingPathComponent("video-2.mp4"))
        try FileManager.default.removeItem(at: package)
        #expect(DownloadsMonitor.finished(seen, in: dir)?.lastPathComponent == "video-2.mp4")
    }

    @Test func cancelledDownloadIsNotFinished() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let part = dir.appendingPathComponent("filme.mkv.part")
        // Firefox reserves the location with an empty file of the same name.
        try write(dir.appendingPathComponent("filme.mkv"), "")
        try write(part)
        let seen = try #require(DownloadsMonitor.partials(dir).first)
        try FileManager.default.removeItem(at: part)
        #expect(DownloadsMonitor.finished(seen, in: dir) == nil)
    }

    @Test func stalledPartialIsNotActive() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        try write(dir.appendingPathComponent("a.zip.crdownload"))
        #expect(DownloadsMonitor.partials(dir, now: Date().addingTimeInterval(60)).isEmpty)
    }
}

@Suite struct DownloadRateTests {
    private let start = Date(timeIntervalSince1970: 1_000)

    @Test func estimatesFromRecentProgress() {
        var rate = DownloadRate()
        #expect(rate.remaining(0.1, at: start) == nil)
        #expect(rate.remaining(0.3, at: start.addingTimeInterval(4)) == 14)
    }

    @Test func stalledOrRestartedHasNoEstimate() {
        var rate = DownloadRate()
        _ = rate.remaining(0.5, at: start)
        #expect(rate.remaining(0.5, at: start.addingTimeInterval(5)) == nil)
        #expect(rate.remaining(0.1, at: start.addingTimeInterval(6)) == nil)
    }

    @Test(arguments: [(0.2, "1 s"), (12.0, "12 s"), (90.0, "2 min"), (3700.0, "1 h 2 min")])
    func formats(_ seconds: Double, _ text: String) {
        #expect(DownloadRate.text(seconds) == text)
    }
}

@Suite struct BatteryEventTests {
    private typealias R = BatteryMonitor.Reading

    @Test func lowWarnsOnceAtTheChosenLevel() {
        var warned = false
        #expect(BatteryMonitor.event(from: R(percent: 31, onAC: false), to: R(percent: 30, onAC: false), low: 30, warned: &warned) == .low)
        #expect(BatteryMonitor.event(from: R(percent: 30, onAC: false), to: R(percent: 29, onAC: false), low: 30, warned: &warned) == nil)
        // Fluctuation near the threshold does not repeat the warning.
        #expect(BatteryMonitor.event(from: R(percent: 33, onAC: false), to: R(percent: 30, onAC: false), low: 30, warned: &warned) == nil)
    }

    @Test func plugging() {
        var warned = true
        #expect(BatteryMonitor.event(from: R(percent: 15, onAC: false), to: R(percent: 15, onAC: true), low: 20, warned: &warned) == .pluggedIn)
        #expect(!warned)
        #expect(BatteryMonitor.event(from: R(percent: 15, onAC: true), to: R(percent: 15, onAC: false), low: 20, warned: &warned) == .low)
        warned = false
        #expect(BatteryMonitor.event(from: R(percent: 80, onAC: true), to: R(percent: 80, onAC: false), low: 20, warned: &warned) == .unplugged)
        #expect(BatteryMonitor.event(from: R(percent: 99, onAC: true), to: R(percent: 100, onAC: true), low: 20, warned: &warned) == .full)
    }

    @Test func eachNoticeHasItsOwnSwitch() {
        let name = testSuiteName()
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        d.set(true, forKey: Pref.batteryPlugged)
        d.set(false, forKey: Pref.batteryUnplugged)
        #expect(BatteryMonitor.isOn(.pluggedIn, d))
        #expect(!BatteryMonitor.isOn(.unplugged, d))
    }
}

@Suite struct ActivityCardTests {
    private func activity(_ card: LiveActivity.Card?, kind: LiveActivity.Kind = .download) -> LiveActivity {
        LiveActivity(id: "x", kind: kind, symbol: "bolt", title: "t", detail: "d", priority: 0, card: card)
    }

    @Test func cardsOpenBelowTheNotchOnlyWhereTheyFit() {
        let done = activity(.download(URL(fileURLWithPath: "/tmp/a"), reveal: true))
        #expect(ActivityLayout.isCard(done, style: .compact))
        #expect(!ActivityLayout.isCard(done, style: .inline))
        #expect(ActivityLayout.isCard(activity(.update("9.9"), kind: .update), style: .inline))
        #expect(!ActivityLayout.isCard(activity(nil), style: .compact))
        let notch = CGSize(width: 200, height: 32)
        #expect(ActivityLayout.size(notch: notch, activity: done).height > notch.height)
        #expect(ActivityLayout.size(notch: notch, activity: done, style: .inline).height == notch.height)
    }

    @Test func headsetLevels() {
        let both = AccessoryBattery.Headset(name: "A", left: 80, right: 70, caseLevel: 50)
        #expect(HeadsetLevel.of(both).map(\.level) == [80, 70, 50])
        #expect(HeadsetLevel.of(.init(name: "B", single: 40)).map(\.name) == ["Charge"])
        #expect(HeadsetLevel.of(nil).isEmpty)
    }
}

@Suite struct UpdateCardTests {
    private let now = Date(timeIntervalSince1970: 10_000)

    @Test func onceUnlessSkippedOrPostponed() {
        func should(notified: String? = nil, skipped: String? = nil, remindAt: Double = 0) -> Bool {
            UpdateChecker.shouldAnnounce("1.0", notified: notified, skipped: skipped, remindAt: remindAt, now: now)
        }
        #expect(should())
        #expect(!should(notified: "1.0"))
        #expect(!should(skipped: "1.0"))
        #expect(should(skipped: "0.9"))
        #expect(!should(remindAt: 10_001))
        #expect(should(remindAt: 9_999))
    }
}

@Suite struct HUDTargetsTests {
    @Test func copiesOnlyWhereThereIsNoNotchAndNothingBlocks() {
        #expect(HUDMirror.targets(all: [1, 2, 3], withNotch: [1], blocked: [3]) == [2])
    }

    @Test func volumeColorFollowsLevel() {
        #expect(HUDColor.volume(0.5) == .green)
        #expect(HUDColor.volume(0.8) == .yellow)
        #expect(HUDColor.volume(1) == .red)
    }
}

@MainActor @Suite struct MusicVisualTests {
    @Test(arguments: [MusicVisual.bars, .waves, .circle])
    func stylesAnimateOnlyWhilePlaying(_ style: MusicVisual) {
        let view = MusicBarsView(frame: NSRect(x: 0, y: 0, width: 22, height: 16))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView?.addSubview(view)
        view.isSample = true
        view.update(isPlaying: true, followsSpectrum: false, style: style)
        #expect(view.isSimulating)
        view.update(isPlaying: false, followsSpectrum: false, style: style)
        #expect(!view.isSimulating)
        view.dismantle()
    }

    /// The wave starts before it has a size, with a scale already set: its size must stay equal to the view's.
    @Test func waveKeepsTheViewSizeAfterLayout() {
        let view = MusicBarsView(frame: .zero)
        view.isSample = true
        view.update(isPlaying: true, followsSpectrum: false, style: .waves)
        for _ in 0..<2 {
            view.frame = NSRect(x: 0, y: 0, width: 22, height: 14)
            view.needsLayout = true
            view.layout()
        }
        #expect(view.layer?.sublayers?.compactMap { $0 as? CAShapeLayer }.map(\.bounds.size) == [CGSize(width: 22, height: 14), CGSize(width: 22, height: 14)])
        view.dismantle()
    }

    @Test func artworkColorIsBrightAndGraysStayWhite() {
        let dark = ArtworkColor.brightened(NSColor(srgbRed: 0.2, green: 0, blue: 0, alpha: 1))
        #expect(dark.redComponent >= 0.89)
        #expect(ArtworkColor.brightened(NSColor(srgbRed: 0.4, green: 0.4, blue: 0.4, alpha: 1)) == .white)
    }

    @Test func installsOnlyRealGIFs() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let destination = dir.appendingPathComponent("dest/visualizacao.gif")
        let fake = dir.appendingPathComponent("fake.gif")
        try Data("não sou gif".utf8).write(to: fake)
        #expect(throws: CustomGIF.Failure.self) { try CustomGIF.install(fake, at: destination) }
        let real = dir.appendingPathComponent("real.gif")
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        try bitmap.representation(using: .gif, properties: [:])!.write(to: real)
        try CustomGIF.install(real, at: destination)
        #expect(FileManager.default.fileExists(atPath: destination.path))
    }
}

@Suite struct CustomGIFPathTests {
    @Test func staysOutOfTheTray() {
        #expect(CustomGIF.url.deletingLastPathComponent() != TrayStore.supportDirectory)
        #expect(!CustomGIF.url.path.hasPrefix(TrayStore.supportDirectory.path + "/"))
    }
}
