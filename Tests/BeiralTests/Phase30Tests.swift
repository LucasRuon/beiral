import Foundation
import Testing
@testable import Beiral

private func tempDir() -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("beiral-f30-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Suite struct TimerTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func countdownPausesAndResumes() {
        var t = NotchTimer.countdown(90, now: now)
        #expect(t.name == "1 min 30 s timer")
        #expect(t.clock(at: now.addingTimeInterval(30.2)) == "1:00")
        t.pause(now: now.addingTimeInterval(30))
        #expect(!t.isRunning)
        #expect(t.value(at: now.addingTimeInterval(500)) == 60)
        t.resume(now: now.addingTimeInterval(500))
        #expect(t.value(at: now.addingTimeInterval(510)) == 50)
        #expect(abs((t.progress(at: now.addingTimeInterval(530))!) - (2.0 / 3)) <= 0.001)
        let done1 = t.finishIfDue(now: now.addingTimeInterval(559))
        #expect(!done1)
        let done2 = t.finishIfDue(now: now.addingTimeInterval(560))
        #expect(done2)
        let done3 = t.finishIfDue(now: now.addingTimeInterval(561))
        #expect(!done3)
        #expect(t.isFinished)
        t.restart(now: now.addingTimeInterval(600))
        #expect(t.value(at: now.addingTimeInterval(600)) == 90)
    }

    @Test func stopwatchTracksTime() {
        var t = NotchTimer.stopwatch(name: "  ", now: now)
        #expect(t.name == "Stopwatch")
        #expect(t.progress(at: now) == nil)
        #expect(t.clock(at: now.addingTimeInterval(61.9)) == "1:01")
        t.pause(now: now.addingTimeInterval(70))
        t.resume(now: now.addingTimeInterval(1000))
        #expect(t.value(at: now.addingTimeInterval(1005)) == 75)
        let done4 = t.finishIfDue(now: now.addingTimeInterval(9999))
        #expect(!done4)
    }

    @Test func timersReopenCorrectly() {
        let running = NotchTimer.countdown(600, name: "Forno", now: now)
        let recent = NotchTimer.countdown(60, name: "Chá", now: now)
        let old = NotchTimer.countdown(1, name: "Ontem", now: now.addingTimeInterval(-7200))
        var seen = NotchTimer.countdown(1, name: "Visto", now: now)
        let done5 = seen.finishIfDue(now: now.addingTimeInterval(2))
        #expect(done5)
        var paused = NotchTimer.countdown(300, name: "Pausado", now: now)
        paused.pause(now: now.addingTimeInterval(10))
        let watch = NotchTimer.stopwatch(now: now)

        let r = NotchTimer.restore([running, recent, old, seen, paused, watch], now: now.addingTimeInterval(120))
        #expect(r.timers.map(\.name) == ["Forno", "Chá", "Pausado", "Stopwatch"])
        #expect(r.late == [recent.id])
        #expect(r.timers[1].isFinished)
        #expect(r.timers[0].value(at: now.addingTimeInterval(120)) == 480)
        #expect(r.timers[2].held == 290)
    }

    @MainActor @Test func twoTimersSurviveAppReopening() throws {
        let dir = try tempDir()
        let first = TimerService(directory: dir)
        let a = try #require(first.start(600, name: "Forno"))
        _ = first.startStopwatch(name: "Reunião")
        first.toggle(a)

        let second = TimerService(directory: dir)
        #expect(second.timers.map(\.name) == ["Forno", "Reunião"])
        #expect(!(second.timers[0].isRunning))
        #expect(second.timers[1].isRunning)
        second.cancelAll()
        #expect(TimerService(directory: dir).timers.isEmpty)
        first.cancelAll()
    }

    @MainActor @Test func timerLimitIsEnforced() throws {
        let service = TimerService(directory: try tempDir())
        for _ in 0..<NotchTimer.limit { let id = service.start(60); #expect(id != nil) }
        #expect(service.isFull)
        let extra = service.startStopwatch()
        #expect(extra == nil)
        service.cancelAll()
    }

    @Test func typedDurationIsParsed() {
        let cases: [String: TimeInterval?] = [
            "25": 1500, "2:30": 150, "1:00:00": 3600, "1h30": 5400, "1h": 3600, "45s": 45, "10 min": 600,
            "1h 2m 3s": 3723, "0": nil, "": nil, "abc": nil, "1:": nil, ":30": nil, "1:2:3:4": nil, "25h": nil,
            "99999999999999999999": nil, "-5": nil,
        ]
        for (text, expected) in cases { #expect(TimerDuration.parse(text) == expected, "\(text)") }
        #expect(TimerDuration.title(3660) == "1 h 1 min")
    }

    @Test func activityIDIsStable() {
        let id = UUID()
        #expect(TimerService.timerID(activity: TimerService.activityID(id)) == id)
        #expect(TimerService.timerID(activity: "pomodoro") == nil)
        #expect(TimerService.timerID(activity: "timer.x") == nil)
    }

    @Test func rulerTracksProgress() {
        var r = RulerMath(range: 1...180, value: 5)
        r.drag(by: -RulerMath.step * 3)
        #expect(r.value == 8)
        r.drag(by: RulerMath.step * 100)
        #expect(r.value == 1)
        r.drag(by: -RulerMath.step * 0.4)
        r.settle()
        #expect(r.position == 1)
        #expect(r.minute(atOffset: RulerMath.step * 4) == 5)
        #expect(RulerMath(range: 1...60, value: 500).value == 60)
    }

    @Test func generatedSoundsAreValid() {
        for sound in [AlarmSound.bell, .marimba, .digital] {
            let s = SoundSynth.chime(sound)
            #expect(!s.isEmpty)
            #expect(abs((s.map(abs).max()!) - (0.7)) <= 0.001)
        }
        #expect(SoundSynth.chime(.bell) != SoundSynth.chime(.bell, rising: false))
        #expect(SoundSynth.chime(.none).isEmpty)

        for loop in [SoundSynth.rain(seconds: 2), SoundSynth.brown(seconds: 2)] {
            #expect(loop.count == 2 * SoundSynth.rate)
            #expect(abs((loop.map(abs).max()!) - (0.5)) <= 0.001)
            // The loop seam jumps no more than the largest step within the segment itself.
            let step = zip(loop, loop.dropFirst()).map { abs($1 - $0) }.max()!
            #expect(abs(loop.first! - loop.last!) <= step)
        }
        let wav = SoundSynth.wav([0, 1, -1])
        #expect(wav.count == 50)
        #expect(String(decoding: wav.prefix(4), as: UTF8.self) == "RIFF")
    }

    @Test func phaseSoundIsPlayed() {
        let d = UserDefaults(suiteName: testSuiteName())!
        #expect(AmbientSound.wanted(running: true, focus: false, d) == .off)
        d.set("rain", forKey: Pref.pomoBreakSound)
        #expect(AmbientSound.wanted(running: true, focus: false, d) == .rain)
        #expect(AmbientSound.wanted(running: true, focus: true, d) == .off)
        #expect(AmbientSound.wanted(running: false, focus: false, d) == .off)
    }

    @Test func lockLimitsTimers() {
        var list = (1...5).map { NotchTimer.countdown(600, name: "T\($0)", now: now) }
        list[0].pause(now: now)
        // The paused timer stays on the card so it can be resumed there.
        let rows = LockRow.timers(list, now: now)
        #expect(rows.map(\.title) == ["T1", "T2", "T3", "More timers"])
        #expect(rows.first?.isPaused == true)
        #expect(rows.last?.value == "+2")
    }
}
