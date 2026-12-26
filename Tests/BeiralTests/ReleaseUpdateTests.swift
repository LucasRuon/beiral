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

@MainActor @Test func updateCheckAsksOnceADayAndKeepsTheNotice() async throws {
    let name = "beiral.test.update.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    var requests: [URLRequest] = []
    var answer: Result<String, URLError> = .success("v999.0.0")
    let checker = UpdateChecker(defaults: defaults) { request in
        requests.append(request)
        let data = Data("{\"tag_name\":\"\(try answer.get())\"}".utf8)
        return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    // Turned off, not even the button asks.
    defaults.set(false, forKey: Pref.updateCheck)
    await checker.check(manual: true)?.value
    #expect(requests.isEmpty && checker.lastCheck == nil)

    defaults.set(true, forKey: Pref.updateCheck)
    await checker.check(manual: false)?.value
    #expect(requests == [UpdateChecker.request()])
    #expect(checker.state == .available("999.0.0") && checker.failureMessage == nil)
    let last = try #require(checker.lastCheck)
    #expect(abs(last.timeIntervalSinceNow) < 60)
    // The same day, only the button asks again. Without network, the notice stays and the failure is said.
    await checker.check(manual: false)?.value
    #expect(requests.count == 1)
    answer = .failure(URLError(.notConnectedToInternet))
    await checker.check(manual: true)?.value
    #expect(requests.count == 2)
    #expect(checker.state == .available("999.0.0") && checker.failureMessage?.isEmpty == false)
    // Turning the notices off and on brings the version back without the old failure.
    for enabled in [false, true] {
        defaults.set(enabled, forKey: Pref.updateCheck)
        checker.preferenceChanged()
    }
    #expect(checker.state == .available("999.0.0") && checker.failureMessage == nil && requests.count == 2)
    // A failed attempt counts as the check of the day.
    defaults.set(Date().addingTimeInterval(-90_000).timeIntervalSince1970, forKey: Pref.updateLastCheck)
    await checker.check(manual: false)?.value
    await checker.check(manual: false)?.value
    #expect(requests.count == 3)
    // On the latest version, the notice leaves.
    answer = .success("v0.0.0")
    await checker.check(manual: true)?.value
    #expect(checker.state == .upToDate && defaults.string(forKey: Pref.updateAvailable) == nil)
}
