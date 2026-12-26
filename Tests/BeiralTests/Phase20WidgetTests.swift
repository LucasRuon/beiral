import Foundation
import ServiceManagement
import Testing
@testable import Beiral

@Suite struct Phase20WidgetTests {
    @Test func changingDurationResetsOnlyTheStoppedCurrentPhase() {
        typealias S = PomodoroService
        #expect(S.resets(.focus, current: .focus, isRunning: false))
        #expect(!S.resets(.longBreak, current: .focus, isRunning: false))
        #expect(!S.resets(.focus, current: .focus, isRunning: true))
    }

    @Test func silenceInVoiceModeExpires() {
        let start = Date(timeIntervalSince1970: 1000)
        #expect(!PrompterService.silenceExpired(last: start, now: start + PrompterService.silenceLimit - 1))
        #expect(PrompterService.silenceExpired(last: start, now: start + PrompterService.silenceLimit))
    }

    @Test func loginItemAwaitingApprovalCountsAsEnabled() {
        #expect(LoginItemRows.isOn(.enabled))
        #expect(LoginItemRows.isOn(.requiresApproval))
        #expect(!LoginItemRows.isOn(.notRegistered))
        #expect(!LoginItemRows.isOn(.notFound))
    }
}
