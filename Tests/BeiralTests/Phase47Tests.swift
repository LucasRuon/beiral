import Foundation
import Testing
@testable import Beiral

/// Test double for `IOBluetoothDevice`: the selector sends only these three messages.
private final class FakeDevice: NSObject, @unchecked Sendable {
    @objc var deviceClassMajor: UInt32 { 0 }
    @objc var addressString: String? { "fase47-teste" }
    @objc var name: String? { "Fone" }
}

@Suite struct BluetoothArrivalTests {
    /// IOBluetooth calls this selector off the main thread: this used to crash the app when headphones connected.
    @MainActor @Test func notificationFromAnotherQueueDoesNotCrashTheApp() async throws {
        let monitor = BluetoothMonitor()
        let selector = NSSelectorFromString("connected:device:")
        #expect(monitor.responds(to: selector))
        nonisolated(unsafe) let target = monitor
        let device = FakeDevice()
        DispatchQueue.global().async { _ = target.perform(selector, with: device, with: device) }
        for _ in 0..<500 where monitor.announced("fase47-teste") == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(monitor.announced("fase47-teste") != nil)
    }
}

@Suite struct PomodoroStopwatchTests {
    @Test func onlyPomodoroStartedStopwatchIsShown() {
        let now = Date()
        let mine = NotchTimer.stopwatch(name: nil, now: now), other = NotchTimer.stopwatch(name: "Outro", now: now)
        let countdown = NotchTimer.countdown(60, name: nil, now: now)
        let all = [other, countdown, mine]
        #expect(PomodoroWidget.stopwatch(mine.id.uuidString, in: all)?.id == mine.id)
        #expect(PomodoroWidget.stopwatch("", in: all) == nil)
        #expect(PomodoroWidget.stopwatch(countdown.id.uuidString, in: all) == nil)
        #expect(PomodoroWidget.stopwatch(mine.id.uuidString, in: [other]) == nil)
    }
}
