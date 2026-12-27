import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import Beiral

struct Phase31Tests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        // The machine's time zone, the one `TodoItem.due` is stored and read in.
        c.timeZone = .current
        c.firstWeekday = 1
        return c
    }
    private func day(_ d: Int, _ m: Int = 12) -> Date { calendar.date(from: DateComponents(year: 2026, month: m, day: d))! }

    // MARK: Code

    @Test func codeBlocksAreRecognized() {
        let text = "a\n```Swift\nlet x = 1\n```\nb\n```\nsem fim"
        let blocks = NoteCode.blocks(in: text)
        #expect(blocks.count == 2)
        let s = text as NSString
        #expect(blocks[0].language == "swift")
        #expect(s.substring(with: blocks[0].content) == "let x = 1\n")
        #expect(blocks[0].close != nil)
        #expect(blocks[1].close == nil)
        #expect(s.substring(with: blocks[1].content) == "sem fim")
    }

    @Test func highlightingIsApplied() {
        func words(_ code: String, _ language: String) -> [String] {
            NoteCode.tokens(code, language: language).map { "\($0.token):\((code as NSString).substring(with: $0.range))" }
        }
        #expect(words("let url = \"http://a\" // 1", "swift") == ["keyword:let", "string:\"http://a\"", "comment:// 1"])
        #expect(words("x = 42  # nota", "python") == ["number:42", "comment:# nota"])
        #expect(words("SELECT a -- b", "sql") == ["keyword:SELECT", "comment:-- b"])
        // `#` inside a shell word is not a comment.
        #expect(words("echo a#b", "sh") == [])
        #expect(words("{\"a\": \"//\"}", "json") == ["string:\"a\"", "string:\"//\""])
    }

    @Test func styleEntersAndLeavesTheBlock() {
        let s = NSMutableAttributedString(string: "```\nlet a\n```\nfim", attributes: NoteFormatting.baseAttributes)
        NoteCode.style(s)
        func mono(_ i: Int) -> Bool { (s.attribute(.font, at: i, effectiveRange: nil) as! NSFont).fontDescriptor.symbolicTraits.contains(.monoSpace) }
        #expect(mono(4))
        #expect(!mono(s.length - 1))
        #expect(s.attribute(.foregroundColor, at: 4, effectiveRange: nil) as? NSColor == NoteCode.Theme.screen.keyword)
        s.replaceCharacters(in: NSRange(location: 0, length: 4), with: "")
        s.replaceCharacters(in: NSRange(location: 6, length: 4), with: "")
        NoteCode.style(s)
        #expect(!mono(0))
        #expect(s.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .white)
    }

    /// On the main thread, as in the app: running alongside the rest once caused AppKit to crash this test run.
    @MainActor @Test func unmatchedFencePreservesFormatting() {
        let s = NSMutableAttributedString(string: "antes\nTítulo\nforte\n", attributes: NoteFormatting.baseAttributes)
        let text = s.string as NSString
        s.addAttribute(.font, value: NoteFormatting.font(heading: true, bold: false, italic: false), range: text.range(of: "Título"))
        s.addAttribute(.font, value: NoteFormatting.font(heading: false, bold: true, italic: true), range: text.range(of: "forte"))
        s.insert(NSAttributedString(string: "```\n", attributes: NoteFormatting.baseAttributes), at: 0)
        NoteCode.style(s)
        // RTF round trip, as when saving.
        let saved = NSMutableAttributedString(attributedString: NoteFormatting.attributed(text: s.string, rtf: NoteFormatting.rtf(s)))
        saved.replaceCharacters(in: NSRange(location: 0, length: 4), with: "")
        NoteCode.style(saved)
        func font(_ word: String) -> NSFont { saved.attribute(.font, at: (saved.string as NSString).range(of: word).location, effectiveRange: nil) as! NSFont }
        #expect(NoteFormatting.isHeading(font("Título")))
        #expect(NoteFormatting.isBold(font("forte")) && NoteFormatting.isItalic(font("forte")))
        #expect(!NoteFormatting.isBold(font("antes")))
    }

    @Test func codeButtonWorksAtTheEndOfText() {
        let text = "```\nx\n```"
        let edit = NoteCode.toggle(text, selection: NSRange(location: (text as NSString).length, length: 0))
        #expect(apply(edit, to: text) == "x\n")
    }

    @Test func struckThroughItemRemainsAnItem() {
        let s = NSAttributedString(string: "☑ pago", attributes: [.strikethroughStyle: 1])
        #expect(NoteExport.markdown(s) == "- [x] ~~pago~~\n")
    }

    @Test func dateDoesNotChangeWithTimeZone() throws {
        let item = TodoItem(text: "x", due: Date())
        let back = try JSONDecoder().decode(TodoItem.self, from: JSONEncoder().encode(item))
        #expect(back.day == item.day)
        #expect(back.day?.hour == nil)
    }

    private func apply(_ edit: NoteCode.Edit, to text: String) -> String {
        let s = NSMutableString(string: text)
        for c in edit.changes { s.replaceCharacters(in: c.range, with: c.text) }
        return s as String
    }

    @Test func codeButtonAddsAndRemovesFences() {
        let wrapped = apply(NoteCode.toggle("um\ndois\ntrês", selection: NSRange(location: 4, length: 0)), to: "um\ndois\ntrês")
        #expect(wrapped == "um\n```\ndois\n```\ntrês")
        let edit = NoteCode.toggle(wrapped, selection: NSRange(location: 8, length: 0))
        #expect(apply(edit, to: wrapped) == "um\ndois\ntrês")
        #expect(edit.cursor == 4)
        #expect(apply(NoteCode.toggle("", selection: NSRange(location: 0, length: 0)), to: "") == "```\n\n```")
    }

    @Test func headingSkipsTheFence() {
        #expect(NoteFormatting.title(of: "```swift\nlet a = 1\n```") == "let a = 1")
    }

    // MARK: Search and export

    @Test func searchIgnoresAccents() {
        #expect(TextSearch.matches("Reunião de Sábado", "sabado REUNIAO"))
        #expect(!TextSearch.matches("Reunião", "reuniao sexta"))
        #expect(TextSearch.matches("qualquer", "  "))
    }

    private func sample() -> Note {
        let s = NSMutableAttributedString(string: "Plano\n• um & dois\n☑ feito\nforte aqui\n```sh\necho \"<a>\"\n```", attributes: NoteFormatting.baseAttributes)
        s.addAttribute(.font, value: NoteFormatting.font(heading: true, bold: false, italic: false), range: NSRange(location: 0, length: 5))
        s.addAttribute(.font, value: NoteFormatting.font(heading: false, bold: true, italic: false), range: (s.string as NSString).range(of: "forte "))
        return Note(text: s.string, rtf: NoteFormatting.rtf(s))
    }

    @Test func testMarkdown() {
        let md = String(data: NoteExport.data(sample(), as: .md)!, encoding: .utf8)
        #expect(md == "# Plano\n- um & dois\n- [x] feito\n**forte** aqui\n```sh\necho \"<a>\"\n```\n")
    }

    @Test func notesAppIsSupported() {
        let note = sample()
        let html = NoteExport.html(NoteFormatting.attributed(text: note.text, rtf: note.rtf))
        #expect(html.hasPrefix("<div><h1>Plano</h1></div><div>• um &amp; dois</div>"))
        #expect(html.contains("<b>forte </b>aqui"))
        #expect(html.contains("<div><font face=\"Menlo\">echo \"&lt;a&gt;\"</font></div>"))
        let script = NoteExport.appleNotesScript(note)
        #expect(script.contains("face=\\\"Menlo\\\""))
        #expect(script.hasPrefix("tell application \"Notes\""))
    }

    @Test func textRTFAndPDFAreExported() throws {
        let note = sample()
        #expect(NoteExport.data(note, as: .txt) == Data(note.text.utf8))
        let rtf = try #require(NSAttributedString(rtf: NoteExport.data(note, as: .rtf)!, documentAttributes: nil))
        #expect(rtf.string == note.text)
        let ink = try #require(rtf.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
        #expect(ink.usingColorSpace(.sRGB)!.redComponent < 0.1)

        let long = Note(text: Array(repeating: "linha", count: 200).joined(separator: "\n"))
        let pdf = try #require(NoteExport.data(long, as: .pdf))
        let doc = try #require(CGPDFDocument(CGDataProvider(data: pdf as CFData)!))
        #expect(doc.numberOfPages > 2)
    }

    @Test func filenameIsGenerated() {
        #expect(NoteExport.fileName("a/b: c") == "a-b- c")
        #expect(NoteExport.fileName(" .. ") == "Note")
    }

    @Test func legacyNoteWithoutColorLoads() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","text":"oi","modified":0}"#
        let note = try JSONDecoder().decode(Note.self, from: Data(old.utf8))
        #expect(note.tint == nil)
    }

    // MARK: Tasks

    @Test func noteFiltersWork() {
        let items = [TodoItem(text: "atrasada", due: day(20)), TodoItem(text: "feita ontem", done: true, due: day(22)),
                     TodoItem(text: "hoje", due: day(23)), TodoItem(text: "depois", due: day(28)), TodoItem(text: "solta"),
                     TodoItem(text: "velha", done: true, archived: true)]
        func names(_ f: TodoFilter, _ q: String = "") -> [String] {
            TodoList.filter(items, f, query: q, now: day(23).addingTimeInterval(3600), calendar: calendar).map(\.text)
        }
        #expect(names(.all).count == 5)
        #expect(names(.today) == ["atrasada", "hoje"])
        #expect(names(.upcoming) == ["depois"])
        #expect(names(.noDate) == ["solta"])
        #expect(names(.archived) == ["velha"])
        #expect(names(.day(day(28))) == ["depois"])
        #expect(names(.all, "HOJE") == ["hoje"])
    }

    @Test func draggingIsSupported() {
        let items = ["a", "b", "c"].map { TodoItem(text: $0) }
        func names(_ from: Int, _ to: Int?) -> [String] {
            TodoList.move(items[from].id, onto: to.map { items[$0].id }, in: items).map(\.text)
        }
        #expect(names(0, 1) == ["b", "a", "c"])
        #expect(names(2, 0) == ["c", "a", "b"])
        #expect(names(0, nil) == ["b", "c", "a"])
        #expect(names(1, 1) == ["a", "b", "c"])
    }

    @Test func dateAndMonthAreFormatted() {
        #expect(TodoList.dueLabel(day(23), now: day(23), calendar: calendar) == "Today")
        #expect(TodoList.dueLabel(day(24), now: day(23), calendar: calendar) == "Tomorrow")
        #expect(TodoList.dueLabel(day(22), now: day(23), calendar: calendar) == "Yesterday")
        #expect(TodoList.isLate(TodoItem(text: "x", due: day(20)), now: day(23), calendar: calendar))
        // December 2026 starts on a Tuesday: two empty cells before it, with weeks starting on Sunday.
        let cells = TodoList.monthCells(day(23), calendar: calendar)
        #expect(cells.count == 33)
        #expect(cells.prefix(2).allSatisfy { $0 == nil })
        #expect(cells[2] == day(1))
    }

    @MainActor @Test func dateAndFileAreSaved() throws {
        let dir = TempDir()
        dir.write("todos.json", #"[{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","text":"antiga","done":true}]"#)
        let store = TodoStore(directory: dir.url)
        store.add("nova", due: day(24).addingTimeInterval(5000))
        store.archiveDone()
        DelayedSaver.shared.flush()
        let back = TodoStore(directory: dir.url).items
        #expect(back.map(\.text) == ["nova", "antiga"])
        #expect(back[0].due == Calendar.current.startOfDay(for: day(24).addingTimeInterval(5000)))
        #expect(back[1].isArchived)
    }
}
