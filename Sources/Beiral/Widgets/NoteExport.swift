import AppKit
import UniformTypeIdentifiers

/// Search notes and tasks for all entered words, ignoring case and accents.
enum TextSearch {
    static func matches(_ text: String, _ query: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { text.range(of: $0, options: options) != nil }
    }
}

/// Export notes as Markdown, text, RTF, PDF, or to the Notes app.
enum NoteExport {
    enum Format: String, CaseIterable, Identifiable {
        case md, txt, rtf, pdf
        var id: String { rawValue }
        var title: String {
            switch self {
            case .md: String(localized: "Markdown (.md)")
            case .txt: String(localized: "Text (.txt)")
            case .rtf: String(localized: "Rich text (.rtf)")
            case .pdf: String(localized: "PDF (.pdf)")
            }
        }
        var type: UTType {
            switch self {
            case .md: UTType(filenameExtension: "md") ?? .plainText
            case .txt: .plainText
            case .rtf: .rtf
            case .pdf: .pdf
            }
        }
    }

    static func fileName(_ title: String) -> String {
        let clean = String(title.map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 }.prefix(60))
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        return clean.isEmpty ? String(localized: "Note") : clean
    }

    static func data(_ note: Note, as format: Format) -> Data? {
        switch format {
        case .md: Data(markdown(NoteFormatting.attributed(text: note.text, rtf: note.rtf)).utf8)
        case .txt: Data(note.text.utf8)
        case .rtf: NoteFormatting.rtf(paper(note))
        case .pdf: pdf(paper(note))
        }
    }

    /// The note in black ink, with highlighted code.
    static func paper(_ note: Note) -> NSAttributedString {
        let s = NSMutableAttributedString(attributedString: NoteFormatting.attributed(text: note.text, rtf: note.rtf))
        NoteCode.style(s, theme: .paper)
        return s
    }

    // MARK: Markdown and HTML

    private struct Paragraph {
        var runs: [(text: String, bold: Bool, italic: Bool, underline: Bool, strike: Bool)]
        var heading: Bool
        var code: Bool
        var fence: Bool
        var text: String { runs.map(\.text).joined() }
    }

    private static func paragraphs(_ source: NSAttributedString) -> [Paragraph] {
        let s = source.string as NSString
        let blocks = NoteCode.blocks(in: source.string)
        var out: [Paragraph] = []
        var at = 0
        while at < s.length {
            let line = s.paragraphRange(for: NSRange(location: at, length: 0))
            var body = line
            while body.length > 0, "\n\r".contains(s.substring(with: NSRange(location: NSMaxRange(body) - 1, length: 1))) { body.length -= 1 }
            var p = Paragraph(runs: [], heading: false,
                              code: blocks.contains { NSLocationInRange(line.location, $0.content) },
                              fence: blocks.contains { $0.open.location == line.location || $0.close?.location == line.location })
            source.enumerateAttributes(in: body) { attrs, range, _ in
                let font = attrs[.font] as? NSFont
                let heading = NoteFormatting.isHeading(font)
                p.heading = p.heading || heading
                p.runs.append((s.substring(with: range), !heading && NoteFormatting.isBold(font), NoteFormatting.isItalic(font),
                               (attrs[.underlineStyle] as? Int ?? 0) != 0, (attrs[.strikethroughStyle] as? Int ?? 0) != 0))
            }
            out.append(p)
            at = NSMaxRange(line)
        }
        return out
    }

    /// Wrap the range without including leading or trailing spaces inside the marker (`**word **` is invalid).
    private static func wrap(_ text: String, _ open: String, _ close: String) -> String {
        let core = text.trimmingCharacters(in: .whitespaces)
        guard !core.isEmpty, let r = text.range(of: core) else { return text }
        return text[..<r.lowerBound] + open + core + close + text[r.upperBound...]
    }

    static func markdown(_ source: NSAttributedString) -> String {
        paragraphs(source).map { p in
            if p.code || p.fence { return p.text }
            let markers = [(NoteFormatting.ListKind.bullet.marker, "- "), (NoteFormatting.ListKind.check.marker, "- [ ] "), (NoteFormatting.checked, "- [x] ")]
            let list = markers.first { p.text.hasPrefix($0.0) }
            var skip = list?.0.count ?? 0
            let line = p.runs.map { run in
                var t = String(run.text.dropFirst(skip))
                skip = max(skip - run.text.count, 0)
                if run.italic { t = wrap(t, "*", "*") }
                if run.bold { t = wrap(t, "**", "**") }
                if run.strike { t = wrap(t, "~~", "~~") }
                if run.underline { t = wrap(t, "<u>", "</u>") }
                return t
            }.joined()
            let full = (list?.1 ?? "") + line
            return p.heading && !full.isEmpty ? "# " + full : full
        }.joined(separator: "\n") + "\n"
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// The note body in the Notes app. Checkboxes remain characters: AppleScript cannot create native Notes checkboxes.
    static func html(_ source: NSAttributedString) -> String {
        paragraphs(source).map { p in
            if p.code || p.fence {
                // Consecutive spaces and tabs would collapse in HTML.
                let t = escape(p.text).replacingOccurrences(of: "\t", with: "    ").replacingOccurrences(of: "  ", with: "&nbsp; ")
                return "<div><font face=\"Menlo\">\(t.isEmpty ? "<br>" : t)</font></div>"
            }
            let body = p.runs.map { run in
                var t = escape(run.text)
                if run.italic { t = "<i>\(t)</i>" }
                if run.bold { t = "<b>\(t)</b>" }
                if run.strike { t = "<strike>\(t)</strike>" }
                if run.underline { t = "<u>\(t)</u>" }
                return t
            }.joined()
            if body.isEmpty { return "<div><br></div>" }
            return p.heading ? "<div><h1>\(body)</h1></div>" : "<div>\(body)</div>"
        }.joined()
    }

    static func appleNotesScript(_ note: Note) -> String {
        let body = html(NoteFormatting.attributed(text: note.text, rtf: note.rtf))
            .replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "tell application \"Notes\"\n    make new note with properties {body:\"\(body)\"}\nend tell"
    }

    /// Create the note in the Notes app. `nil` = created. Run only on request, off the main thread, using `osascript`
    /// as in the agents' terminal, with the script on standard input (the note may be large).
    nonisolated static func sendToAppleNotes(_ note: Note) -> String? {
        let process = Process(), input = Pipe(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-"]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        do {
            try process.run()
            try input.fileHandleForWriting.write(contentsOf: Data(appleNotesScript(note).utf8))
            try input.fileHandleForWriting.close()
        } catch {
            return String(localized: "Couldn’t prepare the message.")
        }
        let data = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus != 0 else { return nil }
        let message = String(decoding: data, as: UTF8.self)
        if message.contains("-1743") {
            return String(localized: "Allow Beiral to control the Notes app in System Settings > Privacy & Security > Automation.")
        }
        return String(localized: "Couldn’t create the note. ") + message.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: PDF

    /// A4 with margins, one page at a time. NSLayoutManager draws strikethrough, which CoreText ignores.
    static func pdf(_ text: NSAttributedString) -> Data? {
        let page = CGSize(width: 595, height: 842), margin: CGFloat = 50
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: page)
        guard let consumer = CGDataConsumer(data: data), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        var done = 0
        repeat {
            let container = NSTextContainer(size: CGSize(width: page.width - 2 * margin, height: page.height - 2 * margin))
            layout.addTextContainer(container)
            let glyphs = layout.glyphRange(for: container)
            ctx.beginPDFPage(nil)
            ctx.translateBy(x: 0, y: page.height)
            ctx.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            layout.drawBackground(forGlyphRange: glyphs, at: CGPoint(x: margin, y: margin))
            layout.drawGlyphs(forGlyphRange: glyphs, at: CGPoint(x: margin, y: margin))
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
            done = NSMaxRange(glyphs)
            // A page that receives nothing would make the loop run forever.
            if glyphs.length == 0 { break }
        } while done < layout.numberOfGlyphs
        ctx.closePDF()
        return data as Data
    }
}
