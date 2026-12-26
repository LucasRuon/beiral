import AppKit
import SwiftTerm
import Testing
@testable import Beiral

@Suite struct PulseTests {
    @Test func rateUsesSuccessiveReadings() {
        let a = ["en0": ByteCounters(down: 1000, up: 500), "en1": ByteCounters(down: 10, up: 10)]
        // en1 disappeared; en5 appeared with its accumulated total: neither is included.
        let b = ["en0": ByteCounters(down: 5000, up: 1500), "en5": ByteCounters(down: 9_000_000, up: 9_000_000)]
        let r = ByteCounters.rate(from: a, to: b, seconds: 2)
        #expect(r.down == 2000 && r.up == 500)
        // A counter going backward does not become a huge number.
        let z = ByteCounters.rate(from: b, to: a, seconds: 1)
        #expect(z.down == 0 && z.up == 0)
        #expect(ByteCounters.rate(from: a, to: b, seconds: 0).down == 0)
    }

    @Test func speedIsReadable() {
        #expect(ByteCounters.speed(0) == "0 KB/s")
        #expect(ByteCounters.speed(340_400) == "340 KB/s")
        #expect(ByteCounters.speed(999_600) == "1.0 MB/s")
        #expect(ByteCounters.speed(12_400_000) == "12.4 MB/s")
        #expect(ByteCounters.speed(850_000_000) == "850 MB/s")
        #expect(ByteCounters.speed(2_300_000_000) == "2.3 GB/s")
    }

    @Test func systemReadingsRespond() {
        #expect(SystemCounters.network().keys.allSatisfy { $0.hasPrefix("en") })
        #expect(SystemCounters.network().values.contains { $0.down > 0 })
        #expect(SystemCounters.disks().values.contains { $0.down > 0 })
        let space = SystemCounters.diskSpace()
        #expect(space.map { $0.free > 0 && $0.free <= $0.total } == true)
    }
}

@Suite struct CalendarCreateTests {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Sao_Paulo")!; return c }
    private func d(_ day: Int, _ h: Int = 0, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }

    @Test func suggestedTimeIsProvided() {
        #expect(CalendarService.defaultStart(day: d(5), now: d(5, 14, 7), cal) == d(5, 14, 30))
        #expect(CalendarService.defaultStart(day: d(5), now: d(5, 14, 30), cal) == d(5, 15, 0))
        #expect(CalendarService.defaultStart(day: d(9), now: d(5, 14, 7), cal) == d(9, 9))
        // Does not jump to the next day at the end of the day.
        #expect(CalendarService.defaultStart(day: d(5), now: d(5, 23, 50), cal) == d(5, 23, 45))
        #expect(CalendarService.time(-15, on: d(5), cal) == d(5, 0))
    }

    @Test func checkedRemindersMoveToTheEnd() {
        func r(_ id: String, _ h: Int, done: Bool = false) -> DayReminder {
            DayReminder(id: id, title: id, due: d(5, h), hasTime: true, done: done, color: nil)
        }
        let list = CalendarService.merge([r("b", 12), r("a", 9), r("c", 8)], done: [r("c", 8, done: true)])
        #expect(list.map(\.id) == ["a", "b", "c"])
        #expect(list.last?.done == true)
    }
}

@Suite struct NoteFormattingTests {
    typealias F = NoteFormatting

    private func styled(_ text: String, heading: Bool = false, bold: Bool = false, italic: Bool = false,
                        extra: [NSAttributedString.Key: Any] = [:]) -> NSAttributedString {
        var a = extra
        a[.font] = F.font(heading: heading, bold: bold, italic: italic)
        return NSAttributedString(string: text, attributes: a)
    }

    @Test func formattingSurvivesFileStorage() throws {
        let s = NSMutableAttributedString()
        s.append(styled("Título\n", heading: true))
        s.append(styled("negrito", bold: true))
        s.append(styled(" itálico", italic: true))
        s.append(styled(" riscado ☐ ação", extra: [.strikethroughStyle: 1, .underlineStyle: 1]))
        let data = try #require(F.rtf(s))
        let back = F.attributed(text: s.string, rtf: data)
        #expect(back.string == s.string)
        func at(_ word: String) -> [NSAttributedString.Key: Any] {
            back.attributes(at: (back.string as NSString).range(of: word).location, effectiveRange: nil)
        }
        #expect(F.isHeading(at("Título")[.font] as? NSFont))
        #expect(F.isBold(at("negrito")[.font] as? NSFont) && !F.isHeading(at("negrito")[.font] as? NSFont))
        #expect(F.isItalic(at("itálico")[.font] as? NSFont) && !F.isBold(at("itálico")[.font] as? NSFont))
        #expect(at("riscado")[.strikethroughStyle] as? Int == 1 && at("riscado")[.underlineStyle] as? Int == 1)
        #expect(at("negrito")[.foregroundColor] as? NSColor == .white)
    }

    @Test func pastedTextDropsExternalFontAndColor() {
        let outside = NSAttributedString(string: "preto\u{FFFC}", attributes: [
            .font: NSFont(name: "Times New Roman", size: 12)!, .foregroundColor: NSColor.black,
            .backgroundColor: NSColor.yellow, .link: URL(string: "https://exemplo.invalid")!])
        let clean = F.normalize(outside)
        #expect(clean.string == "preto")
        let a = clean.attributes(at: 0, effectiveRange: nil)
        #expect(a[.foregroundColor] as? NSColor == .white)
        #expect(a[.backgroundColor] == nil && a[.link] == nil)
        #expect((a[.font] as? NSFont)?.pointSize == F.bodySize)
    }

    @Test func largeExternalTextDoesNotBecomeAHeading() {
        for (size, bold) in [(16.0, false), (24.0, true), (17.0, false)] {
            let font = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
            let clean = F.normalize(NSAttributedString(string: "fora", attributes: [.font: font]))
            let new = clean.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            #expect(new?.pointSize == F.bodySize && F.isBold(new) == bold)
        }
    }

    @Test @MainActor func draggingAndPastingDoNotReadHTML() {
        let tv = NoteTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        tv.isRichText = true
        #expect(tv.readablePasteboardTypes == [.rtf, .string])
        #expect(!tv.acceptableDragTypes.contains(.html))
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let outside = NSAttributedString(string: "de fora", attributes: [.font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black])
        pb.declareTypes([.rtf], owner: nil)
        pb.setData(F.rtf(outside), forType: .rtf)
        #expect(tv.readSelection(from: pb, type: .rtf))
        #expect(tv.string == "de fora")
        #expect(tv.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .white)
        #expect((tv.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == F.bodySize)
    }

    @Test @MainActor func returnBeforeTheMarkerDoesNotDuplicate() {
        let tv = NoteTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        for at in [0, 1] {
            tv.textStorage?.setAttributedString(NSAttributedString(string: "• leite", attributes: F.baseAttributes))
            tv.setSelectedRange(NSRange(location: at, length: 0))
            tv.insertNewline(nil)
            #expect(tv.string == "\n• leite")
        }
    }

    @Test @MainActor func eachEditorHasItsOwnUndoHistory() {
        let a = NoteEditor.Coordinator(id: UUID()), b = NoteEditor.Coordinator(id: UUID())
        let tv = NoteTextView(frame: .zero)
        tv.allowsUndo = true
        tv.delegate = a
        #expect(tv.undoManager === a.undo && a.undo !== b.undo)
    }

    @Test func legacyNoteRemainsPlainText() throws {
        let note = try JSONDecoder().decode(Note.self, from: Data(#"{"id":"00000000-0000-0000-0000-000000000001","text":"antiga","modified":0}"#.utf8))
        #expect(note.rtf == nil)
        #expect(F.attributed(text: note.text, rtf: note.rtf).string == "antiga")
    }

    @Test func listsAreParsed() {
        #expect(F.toggle(.bullet, lines: ["a", "• b"]).map { "\($0.remove):\($0.insert)" } == ["0:• ", "0:"])
        #expect(F.toggle(.bullet, lines: ["• a", "• b"]).map { "\($0.remove):\($0.insert)" } == ["2:", "2:"])
        #expect(F.toggle(.check, lines: ["• a"]).map { "\($0.remove):\($0.insert)" } == ["2:☐ "])
        #expect(F.toggle(.check, lines: ["☑ a", "☐ b"]).allSatisfy { $0.remove == 2 && $0.insert.isEmpty })
    }

    @Test func titleHasNoMarker() {
        #expect(F.title(of: "\n  ☐ \n• Comprar pão\n") == "Comprar pão")
        #expect(F.title(of: "☑ feito") == "feito")
        #expect(F.title(of: "   ") == "New Note")
    }

    @Test @MainActor func editorAppliesStylesAndLists() {
        let tv = NoteTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        tv.isRichText = true
        tv.textStorage?.setAttributedString(NSAttributedString(string: "um\ndois", attributes: F.baseAttributes))
        tv.setSelectedRange(NSRange(location: 0, length: 7))
        tv.toggleList(.check)
        #expect(tv.string == "☐ um\n☐ dois")
        tv.setSelectedRange(NSRange(location: 2, length: 2))
        tv.toggle(.bold)
        #expect(F.isBold(tv.textStorage?.attribute(.font, at: 2, effectiveRange: nil) as? NSFont))
        tv.toggle(.bold)
        #expect(!F.isBold(tv.textStorage?.attribute(.font, at: 2, effectiveRange: nil) as? NSFont))
        // Return continues the list; on an empty item, exits it.
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        tv.insertNewline(nil)
        #expect(tv.string == "☐ um\n☐ dois\n☐ ")
        tv.insertNewline(nil)
        #expect(tv.string == "☐ um\n☐ dois\n")
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.toggle(.heading)
        #expect(F.isHeading(tv.textStorage?.attribute(.font, at: 3, effectiveRange: nil) as? NSFont))
        #expect(!F.isHeading(tv.textStorage?.attribute(.font, at: 7, effectiveRange: nil) as? NSFont))
    }
}

@Suite struct PomodoroRestoreTests {
    typealias S = PomodoroService
    private let now = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
    private func length(_ p: S.Phase) -> TimeInterval { switch p { case .focus: 1500; case .shortBreak: 300; case .longBreak: 900 } }
    private func saved(_ phase: S.Phase = .focus, done: Int = 2, day: Date? = nil, remaining: TimeInterval = 600, end: Date? = nil) -> S.Saved {
        S.Saved(phase: phase, completedFocus: done, countedOn: day ?? now, remaining: remaining, endDate: end)
    }

    @Test func stoppedStateIsRestored() {
        let r = S.restore(saved(), now: now, length: length)
        #expect(r.saved.remaining == 600 && r.saved.completedFocus == 2 && r.saved.phase == .focus && !r.resume)
    }

    @Test func runningTimerContinues() {
        let r = S.restore(saved(end: now.addingTimeInterval(100)), now: now, length: length)
        #expect(r.resume && r.saved.remaining == 100)
    }

    @Test func focusCompletedWhileClosedCounts() {
        let r = S.restore(saved(done: 3, end: now.addingTimeInterval(-60)), now: now, length: length)
        #expect(!r.resume && r.saved.completedFocus == 4 && r.saved.phase == .longBreak && r.saved.remaining == 900)
        #expect(r.saved.endDate == nil)
    }

    @Test func newDayResetsTheCount() {
        let yesterday = now.addingTimeInterval(-86400)
        let r = S.restore(saved(done: 5, day: yesterday, end: yesterday.addingTimeInterval(60)), now: now, length: length)
        #expect(r.saved.completedFocus == 0 && r.saved.phase == .shortBreak)
    }

    @Test func shorterConfiguredDurationIsRespected() {
        #expect(S.restore(saved(remaining: 9999), now: now, length: length).saved.remaining == 1500)
    }
}

@Suite struct TerminalThemeTests {
    @Test func themesAreComplete() {
        #expect(TerminalTheme.all.allSatisfy { $0.ansi.count == 16 })
        #expect(Set(TerminalTheme.all.map(\.id)).count == TerminalTheme.all.count)
        #expect(TerminalTheme.named("nada").id == "dark")
        #expect(TerminalFont.font(family: "Menlo", size: 14).familyName == "Menlo")
        #expect(TerminalFont.font(family: "Não Existe", size: 99).pointSize == 20)
        #expect(TerminalFont.families().contains("Menlo"))
    }
}

@Suite struct PrompterSavedTests {
    @Test func legacyFileStillOpens() throws {
        let s = try JSONDecoder().decode(PrompterService.Saved.self, from: Data(#"{"script":"a","wpm":120,"fontSize":20}"#.utf8))
        #expect(s.mirrored == nil && s.windowFontSize == nil)
    }
}
