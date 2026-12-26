import AppKit
import Testing
@testable import Beiral

@Suite struct LockExtrasTests {
    let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)

    @Test func lyricsStayOnTheMacUnlessMusicIsVisible() {
        #expect(LockScreenView.sendsLyricsQuery(music: true, lyrics: true))
        #expect(!LockScreenView.sendsLyricsQuery(music: false, lyrics: true))
        #expect(!LockScreenView.sendsLyricsQuery(music: true, lyrics: false))
    }

    @Test @MainActor func meetingTitleStaysOutOfTheStatusline() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let event = DayEvent(id: 1, title: "Segredo", start: now.addingTimeInterval(600), end: now.addingTimeInterval(900),
                             isAllDay: false, color: nil)
        let items = LockStatusModel.items(on: [.event], now: now, event: event, timers: [], usage: nil, headset: nil,
                                          mac: nil, weather: nil, unit: .celsius)
        #expect(items.map(\.help) == [LockStatus.event.title])
    }

    @Test func positionStaysWithinBounds() {
        let low = LockLayoutMath.cards(in: screen, position: 0, wide: false)
        let high = LockLayoutMath.cards(in: screen, position: 1, wide: false)
        #expect(low.minY == (screen.height * 0.14).rounded())
        #expect(high.minY == (screen.height * 0.40).rounded())
        #expect(abs(low.maxY - high.maxY) <= 1)
        #expect(LockLayoutMath.cards(in: screen, position: 0.2, wide: true).width == LockLayoutMath.wide)
        #expect(LockLayoutMath.cards(in: CGRect(x: 0, y: 0, width: 600, height: 800), position: 0.2, wide: true).width == 600)
    }

    @Test func edgeControlsDoNotIntrudeIntoTheCenter() {
        let left = LockLayoutMath.edge(in: screen, left: true), right = LockLayoutMath.edge(in: screen, left: false)
        let cards = LockLayoutMath.cards(in: screen, position: 0.2, wide: true)
        #expect(left.maxX < cards.minX)
        #expect(right.minX > cards.maxX)
        #expect(left.midY == right.midY)
    }

    @Test func activeScreenRequiresLockEnabledAndScreenAwake() {
        func wants(_ mode: LockAwakeMode, enabled: Bool = true, locked: Bool = true, playing: Bool = false,
                   asleep: Bool = false, inactive: Bool = false) -> Bool {
            mode.wants(enabled: enabled, locked: locked, playing: playing, asleep: asleep, inactive: inactive)
        }
        #expect(!wants(.never, playing: true))
        #expect(wants(.locked))
        #expect(!wants(.playing))
        #expect(wants(.playing, playing: true))
        #expect(!wants(.locked, enabled: false))
        #expect(!wants(.locked, locked: false))
        #expect(!wants(.locked, asleep: true))
        #expect(!wants(.locked, inactive: true))
    }

    @Test @MainActor func powerAssertionIsReleasedWhenDisabled() {
        let awake = LockAwake()
        awake.set(true)
        #expect(awake.isHeld)
        awake.set(true)
        awake.set(false)
        #expect(!awake.isHeld)
    }

    @Test func systemSoundsAreAvailable() {
        let names = SystemSounds.names()
        #expect(names.contains("Blow"))
        #expect(names == names.sorted())
        #expect(SystemSounds.names(in: URL(fileURLWithPath: "/nao/existe")).isEmpty)
        #expect(SystemSounds.wanted("Blow", enabled: true) == "Blow")
        #expect(SystemSounds.wanted("Blow", enabled: false) == nil)
        #expect(SystemSounds.wanted("", enabled: true) == nil)
    }

    @Test func newFeaturesAreDisabledByDefault() {
        let factory = Preferences.factory
        for key in [Pref.lockWidgets, Pref.lockArtwork, Pref.lockLyrics, Pref.lockAgents, Pref.lockStatusRow, Pref.lockVolumeControl,
                    Pref.lockBrightnessControl, Pref.lockVolumeIndicator, Pref.lockBrightnessIndicator, Pref.lockGlass, Pref.lockDarker] {
            #expect(factory[key] as? Bool == false, "\(key)")
        }
        #expect(factory[Pref.lockAwake] as? String == "never")
        #expect(factory[Pref.lockSoundName] as? String == "")
        #expect(factory[Pref.unlockSoundName] as? String == "Blow")
        #expect(factory[LockStatus.weather.key] as? Bool == true)
        #expect(factory[LockStatus.aiUsage.key] as? Bool == false)
    }

    private func snapshot(now: Date, age: TimeInterval) -> WeatherSnapshot {
        WeatherSnapshot(placeKey: "a", fetchedAt: now.addingTimeInterval(-age), utcOffset: 0, temperature: 21.4, feelsLike: 20,
                        code: 0, isDay: true, humidity: nil, wind: nil, hours: [],
                        days: [.init(date: now, code: 0, high: 25, low: 15, sunrise: nil, sunset: now.addingTimeInterval(3600))],
                        air: .init(aqi: 40))
    }

    @Test @MainActor func statuslineShowsOnlyAvailableData() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let timers = [NotchTimer.countdown(600, now: now), NotchTimer.countdown(60, now: now), NotchTimer.stopwatch(now: now)]
        let all = LockStatusModel.items(on: LockStatus.allCases, now: now, event: nil, timers: timers, usage: 42, headset: nil,
                                        mac: (80, false), weather: snapshot(now: now, age: 60), unit: .celsius)
        #expect(all.map(\.id) == [.timer, .aiUsage, .macBattery, .weather, .sun, .air])
        #expect(all.first?.value == "1:00")
        #expect(all.first { $0.id == .weather }?.value == "21°")
        #expect(all.first { $0.id == .air }?.value == "40")
    }

    @Test @MainActor func staleForecastIsHidden() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = LockStatusModel.items(on: [.weather, .sun, .air], now: now, event: nil, timers: [], usage: nil, headset: nil,
                                        mac: nil, weather: snapshot(now: now, age: LockStatus.weatherMaxAge + 1), unit: .celsius)
        #expect(old.isEmpty)
    }

    @Test func pausedTimersRemainListedWithButtons() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var paused = NotchTimer.countdown(600, now: now)
        paused.pause(now: now.addingTimeInterval(60))
        var done = NotchTimer.countdown(10, now: now)
        _ = done.finishIfDue(now: now.addingTimeInterval(11))
        let rows = LockRow.timers([paused, done], now: now.addingTimeInterval(120))
        #expect(rows.count == 1)
        #expect(rows.first?.timer == paused.id)
        #expect(rows.first?.isPaused == true)
    }

    private func session(_ id: String, _ state: AgentState, at: TimeInterval) -> AgentSession {
        var s = AgentSession(kind: .claude, sessionId: id, cwd: "/tmp/projeto")
        s.state = state
        s.lastEvent = Date(timeIntervalSince1970: at)
        s.prompt = "segredo"
        return s
    }

    @Test func agentsAppearOnTheLockScreen() {
        let shown = LockAgents.shown([session("a", .working, at: 1), session("b", .done, at: 9), session("c", .waiting, at: 2),
                                      session("d", .working, at: 5), session("e", .working, at: 4), session("f", .idle, at: 8)])
        #expect(shown.map(\.sessionId) == ["c", "d", "e"])
        #expect(LockAgents.title(shown[0], privacy: false) == "projeto")
        #expect(LockAgents.title(shown[0], privacy: true) == AgentKind.claude.title)
    }

    @Test @MainActor func lyricsShowThePreviousAndNextTwoLines() {
        let lines = [LyricLine(time: 0, text: "a"), LyricLine(time: 1, text: ""), LyricLine(time: 2, text: "c")]
        #expect(LockLyrics.window(lines, current: nil).map(\.text) == [nil, nil, "a", "♪"])
        #expect(LockLyrics.window(lines, current: 2).map(\.text) == ["♪", "c", nil, nil])
        #expect(Set(LockLyrics.window(lines, current: 0).map(\.index)).count == 4)
    }

    @Test @MainActor func indicatorIgnoresTinyChangesAndRespectsEnabledFeatures() {
        #expect(!LockLevels.changed(0.5, 0.51))
        #expect(LockLevels.changed(0.5, 0.5625))
        let l = LockLevels(volumeControl: true, volumeIndicator: false, brightnessControl: false, brightnessIndicator: true)
        #expect(l.isVisible(.volume))
        #expect(!l.isVisible(.brightness))
    }

    @Test @MainActor func clockAndPasswordHaveTransparentBackgrounds() {
        #expect(LockBackdrop.mask.first?.location == 0)
        #expect(LockBackdrop.mask.filter { $0.location <= 0.2 || $0.location >= 0.86 }.allSatisfy { $0.color == .clear })
        let image = NSImage(size: CGSize(width: 100, height: 100), flipped: false) { r in NSColor.red.setFill(); r.fill(); return true }
        #expect(LockBackdrop.shrink(image)?.size.width == 12)
    }
}
