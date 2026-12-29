import AppKit
import Foundation
import Testing
@testable import Beiral

@Test func languageFollowsTheFirstSupportedPreference() {
    #expect(AppLanguage.system.resolve(["de-DE"]) == .english)
    #expect(AppLanguage.system.resolve(["pt-PT", "en"]) == .portuguese)
    #expect(AppLanguage.system.resolve(["fr-FR", "pt-BR"]) == .portuguese)
    #expect(AppLanguage.system.resolve(["en-US", "pt-BR"]) == .english)
}

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
    utc.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
}

private func search(_ query: String, region: String = "pt_BR") -> ClipSearch {
    ClipSearch(query, now: date(2026, 6, 15), calendar: utc, locale: Locale(identifier: region))
}

@Test func searchFiltersAcceptBothLanguages() {
    #expect(search("type:image date:today") == search("tipo:imagem data:hoje"))
    #expect(search("type:sensitive") == search("tipo:sensível"))
    #expect(search("app:safari") == search("APP:Safari"))
    for (english, portuguese) in [("text", "texto"), ("link", "link"), ("color", "cor"), ("image", "imagem"),
                                  ("file", "arquivo"), ("sensitive", "sensível")] {
        for key in ["type", "tipo"] {
            #expect(search("\(key):\(english)") == search("tipo:\(portuguese)"), "\(key):\(english)")
            #expect(search("\(key):\(portuguese)").types.count == 1, "\(key):\(portuguese)")
        }
    }
    for (english, portuguese) in [("today", "hoje"), ("yesterday", "ontem"), ("week", "semana"), ("month", "mês")] {
        for key in ["date", "data", "quando"] {
            #expect(search("\(key):\(english)") == search("data:\(portuguese)"), "\(key):\(english)")
            #expect(search("\(key):\(portuguese)").dates.count == 1, "\(key):\(portuguese)")
        }
    }
    for key in ["pinboard", "category", "categoria"] {
        #expect(search("\(key):work").categories == ["work"], "\(key)")
    }
    let word = search("date:tomorrow")
    #expect(word.dates.isEmpty && word.terms == [Array("date:tomorrow".utf8)])
}

@Test func searchSuggestionsFollowTheInterface() {
    func options(_ query: String, _ language: AppLanguage) -> [String]? {
        ClipSearch.suggestions(for: query, apps: [], language: language)?.options
    }
    #expect(options("ty", .english) == ["type:"])
    #expect(options("da", .english) == ["date:"])
    #expect(options("ti", .portuguese) == ["tipo:"])
    #expect(options("da", .portuguese) == ["data:"])
    #expect(options("type:", .english) == ["type:text ", "type:link ", "type:color ", "type:image ", "type:file "])
    #expect(options("type:sen", .english) == ["type:sensitive "])
    #expect(options("tipo:sen", .portuguese) == ["tipo:sensível "])
    #expect(options("date:", .english) == ["date:today ", "date:yesterday ", "date:week ", "date:month "])
    #expect(options("data:", .portuguese) == ["data:hoje ", "data:ontem ", "data:semana ", "data:mês "])
    // The key typed in the other language is accepted and comes out in the interface's.
    #expect(options("tipo:ima", .english) == ["type:image "])
    #expect(options("date:ho", .portuguese) == ["data:hoje "])
}

@Test func slashDatesFollowTheRegion() {
    let christmas = utc.startOfDay(for: date(2026, 12, 25))
    #expect(search("date:12/25", region: "en_US").dates.map(\.lowerBound) == [christmas])
    #expect(search("data:25/12", region: "pt_BR").dates.map(\.lowerBound) == [christmas])
    for malformed in ["12/x/25", "12//25", "/12/25", "12/25/", "2026--25", "12/25-26"] {
        let word = search("date:\(malformed)", region: "en_US")
        #expect(word.dates.isEmpty && word.terms == [Array("date:\(malformed)".utf8)], "\(malformed)")
    }
    let word = search("data:12/25", region: "pt_BR")
    #expect(word.dates.isEmpty && word.terms == [Array("data:12/25".utf8)])
    for region in ["en_US", "pt_BR"] {
        #expect(search("date:2026-12-25", region: region).dates.map(\.lowerBound) == [christmas], "\(region)")
    }
}

@MainActor @Test func datesListsAndLanguageNamesFollowTheInterface() {
    let apps = ["Prancheta", "Printou", "Ledge"]
    #expect(ModuleService.list(apps, language: .english) == "Prancheta, Printou, and Ledge")
    #expect(ModuleService.list(apps, language: .portuguese) == "Prancheta, Printou e Ledge")

    let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
    #expect(VideoRecord.when(yesterday, language: .english) == "yesterday")
    #expect(VideoRecord.when(yesterday, language: .portuguese) == "ontem")

    let now = date(2026, 6, 15), later = date(2026, 6, 20)
    #expect(TodoList.dueLabel(later, now: now, calendar: utc, language: .english) == "Jun 20")
    #expect(TodoList.dueLabel(later, now: now, calendar: utc, language: .portuguese).contains("jun"))

    #expect(PrompterLanguages.name("de-DE", language: .english) == "German (Germany)")
    #expect(PrompterLanguages.name("de-DE", language: .portuguese) == "alemão (Alemanha)")
}

@Test func defaultFileNamesFollowTheInterface() {
    let when = date(2026, 6, 15)
    #expect(CaptureOutput.defaultPattern(.english) == "Capture {date} at {time}")
    #expect(CaptureOutput.defaultPattern(.portuguese) == "Captura {data} às {hora}")
    #expect(CaptureOutput.recordingPattern(.english) == "Recording {date} at {time}")
    #expect(CaptureOutput.recordingPattern(.portuguese) == "Gravação {data} às {hora}")
    // With nothing saved, the file that comes out uses the factory name of the interface.
    func capture(_ language: AppLanguage) -> String {
        CaptureOutput.baseName(pattern: "", date: when, app: "Safari", language: language)
    }
    func recording(_ language: AppLanguage) -> String {
        RecordingController.baseName(pattern: nil, date: when, app: "Safari", language: language)
    }
    #expect(capture(.english).hasPrefix("Capture 2026-06-15 at "))
    #expect(capture(.portuguese).hasPrefix("Captura 2026-06-15 às "))
    #expect(recording(.english).hasPrefix("Recording 2026-06-15 at "))
    #expect(recording(.portuguese).hasPrefix("Gravação 2026-06-15 às "))
    // A cleared field, spaces or a pattern that leaves nothing still name a recording as a recording.
    for blank in ["", "   ", "..."] {
        #expect(RecordingController.baseName(pattern: blank, date: when, app: "", language: .english).hasPrefix("Recording 2026"))
        #expect(RecordingController.baseName(pattern: blank, date: when, app: "", language: .portuguese).hasPrefix("Gravação 2026"))
    }
}

@Test func fileNamePlaceholdersAcceptBothLanguages() {
    let when = date(2026, 6, 15)
    for language in [AppLanguage.english, .portuguese] {
        let english = CaptureOutput.baseName(pattern: "{app} {date} {time}", date: when, app: "Mail", language: language)
        let portuguese = CaptureOutput.baseName(pattern: "{app} {data} {hora}", date: when, app: "Mail", language: language)
        #expect(english == portuguese)
        #expect(english.hasPrefix("Mail 2026-06-15 ") && !english.contains("{"))
        // A saved pattern is used as written, for captures and recordings alike.
        #expect(RecordingController.baseName(pattern: "Tela {data}", date: when, app: "Mac", language: language)
            == "Tela 2026-06-15")
    }
}

@Test func attachmentOnlySnippetWorksInBothLanguages() throws {
    for placeholder in ["Attachment", "Anexo"] {
        let fake = FakeDB()
        fake.chat(1); fake.chat(2)
        // Chat 1 ends with a photo and no text; chat 2 ends with an attachment the database no longer has.
        fake.message(1, "earlier", ago: 30)
        let photo = fake.message(1, nil, ago: 10)
        fake.attach(photo, "photo.jpg", mime: "image/jpeg")
        fake.message(2, nil, ago: 20, attachment: true)
        let db = try fake.open()
        db.attachmentPlaceholder = placeholder
        let chats = try db.conversations()
        #expect(chats.map(\.id) == [1, 2])
        #expect(chats.map(\.snippet) == [MessageAttachment.Kind.image.label, placeholder])
        #expect(try db.messages(chat: 2, limit: 10).last?.text == placeholder)
        // Someone who wrote that very word along with a photo is quoted as written.
        #expect(MessagesDB.summary(placeholder, try db.messages(chat: 1, limit: 1)[0].attachments, placeholder: placeholder) == placeholder)
    }
}

@Test func finishedAgentStepRestartsInBothLanguages() {
    for done in ["Done", "Concluído"] {
        var session = AgentSession(kind: .claude, sessionId: "s", cwd: "/tmp")
        session.toolStarted("Reading Package.swift")
        session.toolStarted(nil)
        #expect(session.step == "Reading Package.swift")
        session.finishTurn(label: done)
        #expect(session.step == done && session.state == .done)
        session.toolStarted(nil)
        #expect(session.step == "Thinking")
    }
}

@MainActor @Test func copiedNoticeIsSuccessInBothLanguages() {
    let state = ClipShelfState()
    for copied in ["Copied", "Copiado"] {
        state.showCopied(copied)
        #expect(state.notice == copied && state.isCopiedNotice)
        state.notice = "No space left"
        #expect(!state.isCopiedNotice)
    }
}

@Test func savedUsageMetricSurvivesTheLanguageChange() {
    // What earlier versions saved in `agentUsageMetric`, whatever the interface speaks now.
    #expect(UsageMetric(rawValue: "Custo") == .cost)
    #expect(UsageMetric(rawValue: "Tokens") == .tokens)
    #expect(UsageMetric.allCases.map(\.rawValue) == ["Custo", "Tokens"])
    #expect(UsageMetric.cost.title == "Cost" && UsageMetric.tokens.title == "Tokens")
}

/// A defaults domain of its own, removed at the end.
private func withDomain(_ body: (UserDefaults, String) throws -> Void) rethrows {
    let name = "beiral-test-language-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    try body(defaults, name)
}

/// A Mac whose global list is Portuguese: any key missing from the app's domain reads as that list.
private final class PortugueseMac: UserDefaults {
    override func object(forKey key: String) -> Any? { super.object(forKey: key) ?? ["pt-BR"] }
    override func array(forKey key: String) -> [Any]? { object(forKey: key) as? [Any] }
    override func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
}

@Test func prompterLanguageDefaultsToTheInterface() {
    withDomain { defaults, _ in
        #expect(PrompterLanguages.chosen(defaults, interface: .english) == "en-US")
        #expect(PrompterLanguages.chosen(defaults, interface: .portuguese) == "pt-BR")
        defaults.set("es-ES", forKey: Pref.prompterLanguage)
        #expect(PrompterLanguages.chosen(defaults, interface: .english) == "es-ES")
        #expect(PrompterLanguages.chosen(defaults, interface: .portuguese) == "es-ES")
    }
    // Nothing registers a factory value that would win over the interface.
    #expect(Preferences.factory[Pref.prompterLanguage] == nil)
}

@Test func languagePickerReadsOnlyTheAppDomain() {
    let name = "beiral-test-language-\(UUID().uuidString)"
    let defaults = PortugueseMac(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(AppLanguage.saved(defaults, domain: name) == .system)
    defaults.set(["en"], forKey: "AppleLanguages")
    #expect(AppLanguage.saved(defaults, domain: name) == .english)
    defaults.set(["pt-BR"], forKey: "AppleLanguages")
    #expect(AppLanguage.saved(defaults, domain: name) == .portuguese)
}

@Test func languageChoiceWritesAppleLanguages() {
    withDomain { defaults, name in
        func written() -> [String]? { defaults.persistentDomain(forName: name)?["AppleLanguages"] as? [String] }
        AppLanguage.english.save(defaults)
        #expect(written() == ["en"])
        AppLanguage.portuguese.save(defaults)
        #expect(written() == ["pt-BR"])
        AppLanguage.system.save(defaults)
        #expect(written() == nil)
    }
}

@Test func relaunchIsOfferedOnlyWhenTheLanguageChanges() {
    #expect(!AppLanguage.english.requiresRelaunch(current: .english, system: ["pt-BR"]))
    #expect(AppLanguage.portuguese.requiresRelaunch(current: .english, system: ["en-US"]))
    #expect(!AppLanguage.portuguese.requiresRelaunch(current: .portuguese, system: ["en-US"]))
    #expect(AppLanguage.english.requiresRelaunch(current: .portuguese, system: ["pt-BR"]))
    // "System" only asks for a relaunch when the Mac's list leads to another language.
    #expect(!AppLanguage.system.requiresRelaunch(current: .english, system: ["de-DE"]))
    #expect(AppLanguage.system.requiresRelaunch(current: .english, system: ["pt-PT", "en"]))
}

/// One at a time: a relaunch asked for while another waits joins it, and the answer about unsaved edits is the app's.
@Suite(.serialized) @MainActor struct RelaunchTests {
    @Test func relaunchWaitsForTheRecordingToBeSaved() async {
        var events: [String] = []
        func relaunch(confirm: Bool = true, saved: Bool = true, prepared: Bool = true, reopens: Bool = true) async {
            events = []
            await Relaunch.now(confirm: {
                                   AppDelegate.discardedEdits = confirm ? UnsavedWork() : nil
                                   events.append("confirm")
                                   return confirm
                               },
                               saveRecording: {
                                   events.append("saving")
                                   try? await Task.sleep(for: .milliseconds(200))
                                   events.append("saved")
                                   return saved
                               },
                               prepare: { events.append("prepare"); return prepared },
                               reopen: {
                                   guard reopens else { throw CocoaError(.fileNoSuchFile) }
                                   events.append("reopen")
                               },
                               failed: { _ in events.append("failed") },
                               quit: { events.append("quit") })
        }
        defer { AppDelegate.keepEdits() }
        await relaunch()
        // Asked again after saving, for what was edited meanwhile.
        #expect(events == ["confirm", "saving", "saved", "confirm", "prepare", "reopen", "quit"])
        // Keeping unsaved edits cancels the relaunch altogether.
        await relaunch(confirm: false)
        #expect(events == ["confirm"])
        // A recording without a file, or an app that cannot be reopened, keeps the app open, and the next quit asks
        // about unsaved edits again.
        await relaunch(saved: false)
        #expect(events == ["confirm", "saving", "saved"] && AppDelegate.discardedEdits == nil)
        // A reset that could not give the shortcuts back relaunches nothing.
        await relaunch(prepared: false)
        #expect(events == ["confirm", "saving", "saved", "confirm", "prepare"] && AppDelegate.discardedEdits == nil)
        await relaunch(reopens: false)
        #expect(events == ["confirm", "saving", "saved", "confirm", "prepare", "failed"] && AppDelegate.discardedEdits == nil)
    }

    @Test func aResetConfirmedDuringARelaunchIsNotLost() async {
        defer { AppDelegate.keepEdits() }
        var events: [String] = []
        await Relaunch.now(confirm: { true }, saveRecording: {
                               await Relaunch.now(confirm: { events.append("second question"); return true },
                                                  saveRecording: { events.append("second saving"); return true },
                                                  prepare: { events.append("reset"); return true },
                                                  reopen: { events.append("second reopen") }, failed: { _ in }, quit: {})
                               return true
                           },
                           reopen: { events.append("reopen") }, failed: { _ in }, quit: { events.append("quit") })
        #expect(events == ["reset", "reopen", "quit"])
        // The next one starts from scratch.
        await Relaunch.now(confirm: { false }, prepare: { events.append("again"); return true }, quit: {})
        #expect(events.count == 3)
    }

    @Test func editsMadeAfterQuitWithoutSavingAreAskedAboutAgain() async throws {
        defer { AppDelegate.keepEdits() }
        let space = try #require(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let doc = EditorDocument(image: space, pixelScale: 1)
        func work() -> UnsavedWork { UnsavedWork(images: doc.isDirty ? [ObjectIdentifier(doc): doc.contents] : [:]) }
        var asked = 0
        func confirm(_ answer: Bool = true) -> Bool { AppDelegate.confirmDiscardingEdits(work()) { _ in asked += 1; return answer } }
        // Nothing to lose, nothing to ask.
        #expect(confirm() && asked == 0)
        doc.cropRect.size.width = 30
        #expect(confirm() && asked == 1)
        #expect(confirm() && asked == 1)
        // An edit during the saving: "Relaunch Now" asks again, and "Back to Editor" leaves the app open with no watcher.
        var events: [String] = []
        await Relaunch.now(confirm: { confirm(asked == 0) }, saveRecording: { doc.cropRect.size.width = 20; return true },
                           prepare: { events.append("prepare"); return true },
                           reopen: { events.append("reopen") }, failed: { _ in }, quit: { events.append("quit") })
        #expect(asked == 2 && events.isEmpty && AppDelegate.discardedEdits == nil)
        // Saved in the meantime: no longer at risk.
        #expect(confirm() && asked == 3)
        AppDelegate.keepEdits()
        doc.markSaved()
        #expect(work().isEmpty && confirm() && asked == 3)
    }
}

@MainActor @Test func aDrawingUnderThePointerCountsAsAnEdit() throws {
    let base = try #require(CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
    func event(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: x), modifierFlags: [], timestamp: 0,
                                        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    for tool in [AnnotationTool.pen, .crop] {
        let doc = EditorDocument(image: base, pixelScale: 1)
        doc.tool = tool
        let canvas = CanvasView(doc: doc)
        canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 400)
        try canvas.mouseDown(with: event(.leftMouseDown, 180))
        try canvas.mouseDragged(with: event(.leftMouseDragged, 230))
        #expect(!doc.isDirty)
        canvas.commitPending()      // the button is still down
        #expect(doc.isDirty)
        let contents = doc.contents
        try canvas.mouseUp(with: event(.leftMouseUp, 230))
        #expect(doc.contents == contents)
    }
}

@MainActor @Test func anExportThatEndsAfterQuitWithoutSavingIsNotAskedAbout() throws {
    let id = ObjectIdentifier(NSObject.self), edit = VideoEditorModel.Edit(timeline: EditTimeline(duration: 4))
    func work(_ edit: VideoEditorModel.Edit, _ export: UUID?) -> UnsavedWork {
        UnsavedWork(videos: [id: .init(edit: edit, export: export)])
    }
    // Two exports of the same format in a row are different ones.
    let model = VideoEditorModel(url: URL(fileURLWithPath: "/x.mov"), events: nil)
    model.busy = "Exporting the video…"
    let first = try #require(model.pending)
    model.busy = nil
    #expect(model.pending == nil)
    model.busy = "Exporting the video…"
    let second = try #require(model.pending)
    #expect(!UnsavedWork(videos: [id: second]).isCovered(by: UnsavedWork(videos: [id: first])))
    let accepted = work(edit, first.export)
    #expect(accepted.isCovered(by: accepted) && work(edit, nil).isCovered(by: accepted))
    #expect(!work(edit, second.export).isCovered(by: accepted) && !accepted.isCovered(by: work(edit, nil)))
    #expect(!work(.init(timeline: EditTimeline(duration: 3)), nil).isCovered(by: accepted))
    #expect(!accepted.isCovered(by: UnsavedWork()) && UnsavedWork().isCovered(by: accepted))
}

@Test func citySearchAnswersInTheInterfaceLanguage() {
    #expect(OpenMeteo.searchURL("Lisbon", language: .english).absoluteString.contains("language=en"))
    #expect(OpenMeteo.searchURL("Lisboa", language: .portuguese).absoluteString.contains("language=pt"))
}

@Test func resetKeepsTheChosenLanguage() {
    withDomain { defaults, name in
        AppLanguage.portuguese.save(defaults)
        defaults.set(false, forKey: Pref.openOnHover)
        Preferences.resetAll(defaults)
        #expect(defaults.persistentDomain(forName: name)?["AppleLanguages"] as? [String] == ["pt-BR"])
        #expect(defaults.persistentDomain(forName: name)?[Pref.openOnHover] == nil)
    }
}

@Test func pomodoroAnnouncesTheNextPhaseInTheInterfaceLanguage() {
    #expect(PomodoroService.finishedDetail(.focus) == "Break!")
    #expect(PomodoroService.finishedDetail(.shortBreak) == "Focus!")
    #expect(PomodoroService.finishedDetail(.longBreak) == "Focus!")
}

@Test func voiceNotesAreNamedInTheInterfaceLanguageAndBothAreSwept() throws {
    #expect(VoiceRecorder.prefix(.english) == "Voice note ")
    #expect(VoiceRecorder.prefix(.portuguese) == "Nota de voz ")
    let dir = TempDir()
    let english = dir.write("v/Voice note 2026-12-20 10.00.00.m4a", "a"), portuguese = dir.write("v/Nota de voz 2026-12-20 10.00.01.m4a", "b")
    let recent = dir.write("v/Voice note 2026-12-20 10.00.02.m4a", "c"), other = dir.write("v/song.m4a", "d")
    let personal = dir.write("v/Voice note meeting.m4a", "e")
    for file in [english, portuguese, other, personal] {
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 86_400)],
                                              ofItemAtPath: file.path)
    }
    VoiceRecorder.sweep(dir.url.appendingPathComponent("v"))
    #expect(!FileManager.default.fileExists(atPath: english.path))
    #expect(!FileManager.default.fileExists(atPath: portuguese.path))
    #expect(FileManager.default.fileExists(atPath: recent.path))
    #expect(FileManager.default.fileExists(atPath: other.path))
    #expect(FileManager.default.fileExists(atPath: personal.path))
}

@Test func sweepDeletesOnlyRegularFiles() throws {
    let dir = TempDir()
    let fm = FileManager.default
    let old = Date().addingTimeInterval(-2 * 86_400)
    let folder = dir.url.appendingPathComponent("v/Voice note 2026-12-20 10.00.00.m4a")
    let inside = dir.write("v/Voice note 2026-12-20 10.00.00.m4a/keep.txt", "a")
    let target = dir.write("target.txt", "b")
    let link = dir.url.appendingPathComponent("v/Voice note 2026-12-20 10.00.01.m4a")
    try fm.createSymbolicLink(at: link, withDestinationURL: target)
    let file = dir.write("v/Voice note 2026-12-20 10.00.02.m4a", "c")
    for url in [folder, target, file] {
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
    }
    // The link's own date, not its target's.
    var times = [timeval](repeating: timeval(tv_sec: Int(old.timeIntervalSince1970), tv_usec: 0), count: 2)
    #expect(lutimes(link.path, &times) == 0)
    let linkDate = try #require(try fm.attributesOfItem(atPath: link.path)[.modificationDate] as? Date)
    #expect(Date().timeIntervalSince(linkDate) > 86_400)
    VoiceRecorder.sweep(dir.url.appendingPathComponent("v"))
    #expect(fm.fileExists(atPath: inside.path))
    #expect((try? fm.destinationOfSymbolicLink(atPath: link.path)) == target.path)
    #expect(fm.fileExists(atPath: target.path))
    #expect(!fm.fileExists(atPath: file.path))
}

@Test func sweepRemovesTheFolderOnceEmpty() throws {
    let dir = TempDir()
    let fm = FileManager.default
    let file = dir.write("v/Voice note 2026-12-20 10.00.00.m4a", "a")
    try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 86_400)], ofItemAtPath: file.path)
    VoiceRecorder.sweep(dir.url.appendingPathComponent("v"))
    #expect(!fm.fileExists(atPath: dir.path("v")))
}

@Test func sweepKeepsAFolderThatIsALink() throws {
    let dir = TempDir()
    let fm = FileManager.default
    try fm.createDirectory(atPath: dir.path("real"), withIntermediateDirectories: true)
    try fm.createSymbolicLink(atPath: dir.path("v"), withDestinationPath: dir.path("real"))
    VoiceRecorder.sweep(dir.url.appendingPathComponent("v"))
    #expect((try? fm.destinationOfSymbolicLink(atPath: dir.path("v"))) == dir.path("real"))
    #expect(fm.fileExists(atPath: dir.path("real")))
}

@Test func pinboardColorsAreNamedInTheInterfaceLanguage() {
    #expect(ClipPinboard.palette.first { $0.hex == "#64D2FF" }?.name == "Light Blue")
}

@MainActor @Test func clipboardPreviewKeepsEachTitleWithItsDetail() {
    let rows = NookPreviewCard.clipboardRows.map { [$0.0, $0.1, $0.2] }
    #expect(rows == [["link", "example.com/page", "Safari · 2 min"],
                     ["text.alignleft", "Meeting agenda", "Notes · 12 min"]])
}

@Test func exportedBackupIsNamedInTheInterfaceLanguage() {
    let when = date(2026, 6, 15)
    #expect(ClipBackup.fileName(date: when, language: .english) == "Beiral-history-2026-06-15.zip")
    #expect(ClipBackup.fileName(date: when, language: .portuguese) == "Beiral-historico-2026-06-15.zip")
}

@Test func decimalSeparatorFollowsTheInterface() {
    #expect(PrompterWidget.minutes(225, 150, language: .english) == "1.5")
    #expect(PrompterWidget.minutes(225, 150, language: .portuguese) == "1,5")
    #expect(TrimRange.label(62.46, language: .english) == "1:02.5")
    #expect(TrimRange.label(62.46, language: .portuguese) == "1:02,5")
    #expect(UsageFormat.money(0, language: .english) == "$0.00")
    #expect(UsageFormat.money(0, language: .portuguese) == "$0,00")
    #expect(UsageFormat.tokens(1_500_000, language: .portuguese) == "1,5M")
}

@Test func searchHelpNamesTheDateOrderOfTheRegion() {
    #expect(ClipSearch.slashOrder(Locale(identifier: "en_US")) == "mm/dd")
    #expect(ClipSearch.slashOrder(Locale(identifier: "pt_BR")) == "dd/mm")
}

@Test func searchAcceptsTheEnglishPluralsOfTheTypes() {
    for (english, portuguese) in [("texts", "textos"), ("photo", "foto"), ("photos", "imagens"), ("links", "links"),
                                  ("colors", "cores"), ("images", "imagens"), ("files", "arquivos"),
                                  ("passwords", "senhas")] {
        #expect(search("type:\(english)") == search("tipo:\(portuguese)"), "\(english)")
        #expect(search("type:\(english)").types.count == 1, "\(english)")
    }
}

@Test func englishTextsReadNaturally() {
    #expect(UsageFormat.tokens(1_500_000) == "1.5M")
    #expect(AgentState.idle.title == "Idle")
    #expect(SettingsIndex.search("launch at login").map(\.page) == [.general])
}

@Test func universalClipboardSourceIsTranslatedOnScreenOnly() {
    let item = ClipPasteboard.item(.text("x"), app: ClipPasteboard.remoteSource, appName: "iPhone ou iPad")
    #expect(item.appName == "iPhone ou iPad")
    #expect(item.sourceName == "iPhone or iPad")
}

@Test func releaseNotesStartAtOneZero() throws {
    #expect(ReleaseNote.all.map(\.version) == ["1.0.5", "1.0.4", "1.0.3", "1.0.2", "1.0.1", "1.0.0"])
    let dated = ReleaseNote(version: "1.0.0", date: DateComponents(year: 2026, month: 3, day: 9), items: [])
    #expect(dated.dateText(.english) == "March 9, 2026")
    #expect(dated.dateText(.portuguese) == "9 de março de 2026")
    #expect(ReleaseNote.all.allSatisfy { !$0.dateText(.english).isEmpty })
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    func table(_ language: String) throws -> [String: String] {
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/\(language).lproj/Localizable.strings"))
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
    }
    let english = try table("en"), portuguese = try table("pt")
    let news = try #require(ReleaseNote.all.last).items.flatMap { [$0.title, $0.text] }
    // The main features (AC 44), by the words a reader would look for.
    for feature in ["Music", "Shelf", "Basket", "Clipboard", "Capture", "recording", "Messages", "agents", "Widgets",
                    "Portuguese"] {
        #expect(news.contains { $0.contains(feature) }, "\(feature)")
    }
    let about = ["A handy area in the notch for files, notes and the day’s activities.", "License", "Website",
                 "Source Code on GitHub"]
    // Words that are the same in both languages.
    let shared: Set<String> = ["Widgets"]
    for text in news + about {
        #expect(english[text] == text, "\(text)")
        let translated = try #require(portuguese[text], "\(text)")
        #expect(translated != text || shared.contains(text), "\(text)")
        // The first name is assembled: clean-check.sh rejects it written out.
        for other in ["Notch" + "Nook", "Prancheta", "Printou", "Ledge", "Entalhe"] {
            #expect(!text.contains(other) && !translated.contains(other), "\(text)")
        }
    }
    let license = try String(contentsOf: root.appendingPathComponent("LICENSE"), encoding: .utf8)
    #expect(license.hasPrefix("\(AboutInfo.license) License"))
    #expect(AboutInfo.website.absoluteString == "https://lucasruon.github.io/beiral/")
    #expect(AboutInfo.repository.absoluteString == "https://github.com/LucasRuon/beiral")
}

@Test func imageSizesHaveNoThousandsSeparator() {
    #expect(ClipItem(kind: .image, width: 1920, height: 1080, digest: "a").stackTitle == "Image 1920×1080")
}
