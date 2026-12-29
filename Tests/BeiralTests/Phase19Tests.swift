import Foundation
import Testing
@testable import Beiral

@Suite struct VersionTests {
    @Test func versionsCompareEachNumber() {
        #expect(AppVersion.isNewer("0.10.0", than: "0.9.0"))
        #expect(AppVersion.isNewer("1.0", than: "0.19.0"))
        #expect(!AppVersion.isNewer("1.0", than: "1.0.0"))
        #expect(!AppVersion.isNewer("0.18.0", than: "0.19.0"))
    }

    @Test func readsReleaseVersion() {
        #expect(UpdateChecker.version(data: Data(#"{"tag_name":"v0.20.0"}"#.utf8), status: 200) == "0.20.0")
        #expect(UpdateChecker.version(data: Data(#"{"message":"Not Found"}"#.utf8), status: 404) == nil)
    }

    @Test func serviceIsQueriedOnceADay() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(UpdateChecker.isDue(last: nil, now: now))
        #expect(!UpdateChecker.isDue(last: now.addingTimeInterval(-3600), now: now))
        #expect(UpdateChecker.isDue(last: now.addingTimeInterval(-25 * 3600), now: now))
        // Clock moved backward: does not wait for the saved date to arrive.
        #expect(UpdateChecker.isDue(last: now.addingTimeInterval(30 * 24 * 3600), now: now))
    }
}

@Suite struct LaunchScreenTests {
    @Test func firstLaunchShowsTheTour() {
        #expect(LaunchScreen.pick(isFirstRun: true, lastSeen: nil, current: "0.19.0") == .tour)
    }

    @Test func existingUsersSeeNewFeaturesOnce() {
        #expect(LaunchScreen.pick(isFirstRun: false, lastSeen: nil, current: "0.19.0") == .news)
        #expect(LaunchScreen.pick(isFirstRun: false, lastSeen: "0.18.0", current: "0.19.0") == .news)
        #expect(LaunchScreen.pick(isFirstRun: false, lastSeen: "0.19.0", current: "0.19.0") == .nothing)
        // Downgrading does not reopen the window.
        #expect(LaunchScreen.pick(isFirstRun: false, lastSeen: "0.20.0", current: "0.19.0") == .nothing)
    }

    @Test func firstRunRequiresNoPreferencesOrData() {
        let domain = testSuiteName()
        let d = UserDefaults(suiteName: domain)!
        defer { d.removePersistentDomain(forName: domain) }
        #expect(Preferences.isFirstRun(d, domain: domain, hasData: false))
        #expect(!Preferences.isFirstRun(d, domain: domain, hasData: true))
        d.set(true, forKey: "x")
        #expect(!Preferences.isFirstRun(d, domain: domain, hasData: false))
    }

    @Test func releaseNotesMatchTheBundledVersion() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        #expect(ReleaseNote.all.first?.version == plist?["CFBundleShortVersionString"] as? String)
        #expect(ReleaseNote.all.map(\.version) == ["1.0.5", "1.0.4", "1.0.3", "1.0.2", "1.0.1", "1.0.0"])
        for (newer, older) in zip(ReleaseNote.all, ReleaseNote.all.dropFirst()) {
            #expect(AppVersion.isNewer(newer.version, than: older.version))
        }
        #expect(ReleaseNote.unseen(since: nil).count == 1)
        #expect(ReleaseNote.unseen(since: ReleaseNote.all[0].version).isEmpty)
    }
}

@Suite struct PermissionTests {
    @Test func deniedPermissionOnlyOpensSettings() {
        for p in AppPermission.allCases {
            #expect(p.action(for: .denied) == .openSettings)
            #expect(p.action(for: .granted) == .none)
            #expect(p.settingsURL.absoluteString.contains("Privacy_"))
        }
        #expect(AppPermission.calendar.action(for: .notAsked) == .request("Allow"))
        #expect(AppPermission.fullDisk.action(for: .notAsked) == .openSettings)
        #expect(AppPermission.downloads.action(for: .off) == .request("Turn On"))
    }

    @Test func permissionWithoutTheFeatureOffersToEnableIt() {
        #expect(AppPermission.feature(on: false) == .off)
        #expect(AppPermission.accessibility.action(for: AppPermission.feature(on: false)) == .request("Turn On"))
        #expect(AppPermission.screenAudio.action(for: .denied) == .openSettings)
        #expect(AppPermission.screenAudio.title(for: .denied) == "Not granted")
    }

    @Test func messagePreviewUsesNotificationText() {
        #expect(MessagesStore.noticeDetail(text: "oi", count: 1, hidden: false) == "oi")
        #expect(MessagesStore.noticeDetail(text: "oi", count: 1, hidden: true) == "New message")
        #expect(MessagesStore.noticeDetail(text: "oi", count: 3, hidden: true) == "3 messages")
    }

    @Test func missingAndReadableDatabasesAreHandled() throws {
        #expect(AppPermission.diskState(path: "/nao/existe/chat.db") == .unknown)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("beiral-\(UUID().uuidString)")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(AppPermission.diskState(path: file.path) == .granted)
    }

    @Test func versionNoticeRespectsItsOwnSetting() {
        let domain = testSuiteName()
        let d = UserDefaults(suiteName: domain)!
        defer { d.removePersistentDomain(forName: domain) }
        #expect(!LiveActivity.Kind.update.isAllowed(master: true, d))
        d.set(true, forKey: Pref.updateCheck)
        #expect(LiveActivity.Kind.update.isAllowed(master: true, d))
        #expect(!LiveActivity.Kind.update.isAllowed(master: false, d))
    }
}
