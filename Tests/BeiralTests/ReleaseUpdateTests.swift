import Foundation
import Testing
@testable import Beiral

@MainActor @Test func updateCheckReadsTheLatestRelease() {
    let newer = Data(#"{"tag_name":"v1.0.1"}"#.utf8)
    let equal = Data(#"{"tag_name":"v1.0.0"}"#.utf8)
    #expect(UpdateChecker.result(remote: UpdateChecker.version(data: newer, status: 200), current: "1.0.0", previous: .idle) == .available("1.0.1"))
    #expect(UpdateChecker.result(remote: UpdateChecker.version(data: equal, status: 200), current: "1.0.0", previous: .idle) == .upToDate)
    for status in [0, 403, 404] {
        let version = UpdateChecker.version(data: newer, status: status)
        #expect(version == nil)
        #expect(UpdateChecker.result(remote: version, current: "1.0.0", previous: .available("1.0.1")) == .available("1.0.1"))
        if case .failed(let message) = UpdateChecker.result(remote: version, current: "1.0.0", previous: .idle) {
            #expect(!message.isEmpty)
        } else { Issue.record("Failed requests must report a failure") }
    }
    for tag in ["1.0.1", "v1", "v1.0.1-beta", "v1.0.1\n"] {
        let data = try! JSONSerialization.data(withJSONObject: ["tag_name": tag])
        #expect(UpdateChecker.version(data: data, status: 200) == nil)
    }
}

@MainActor @Test func updateCopiesTheInstallCommand() {
    var copied = ""
    var opened = false
    UpdateChecker().updateNow(copy: { copied = $0 }, showAbout: { opened = true })
    #expect(copied == "curl -fsSL --retry 3 https://raw.githubusercontent.com/LucasRuon/beiral/main/scripts/install.sh | bash")
    #expect(opened)
}

@Test func updateCheckIsDailyOptionalAndAnonymous() {
    let now = Date()
    #expect(!UpdateChecker.shouldCheck(enabled: false, manual: false, last: nil, now: now))
    #expect(!UpdateChecker.shouldCheck(enabled: false, manual: true, last: nil, now: now))
    #expect(!UpdateChecker.shouldCheck(enabled: true, manual: false, last: now.addingTimeInterval(-86399), now: now))
    #expect(UpdateChecker.shouldCheck(enabled: true, manual: false, last: now.addingTimeInterval(-86400), now: now))
    #expect(UpdateChecker.shouldCheck(enabled: true, manual: true, last: now, now: now))
    let request = UpdateChecker.request()
    #expect(request.url?.absoluteString == "https://api.github.com/repos/LucasRuon/beiral/releases/latest")
    #expect(request.httpMethod == "GET")
    #expect(request.httpBody == nil)
    #expect(request.allHTTPHeaderFields?.count == 2)
    #expect(request.value(forHTTPHeaderField: "User-Agent") == "Beiral")
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
    #expect(request.timeoutInterval <= 15)
    let config = UpdateChecker.configuration()
    #expect(config.httpCookieStorage == nil)
    #expect(config.urlCredentialStorage == nil)
    #expect(config.urlCache == nil)
}
