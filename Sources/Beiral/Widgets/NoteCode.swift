import AppKit

/// Note code blocks, enclosed in ``` fences (the language follows the first fence), with dedicated highlighting.
enum NoteCode {
    static let fence = "```"
    static let size: CGFloat = 12

    /// The code font preserves the original style (heading, bold, italic): leaving the block restores it, even when an
    /// unmatched fence briefly swallows the rest of the note.
    static func font(heading: Bool = false, bold: Bool = false, italic: Bool = false) -> NSFont {
        let base = NSFont.monospacedSystemFont(ofSize: heading ? NoteFormatting.headingSize : size, weight: heading || bold ? .bold : .regular)
        guard italic else { return base }
        return NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(.italic)), size: base.pointSize) ?? base
    }

    private static func font(like old: NSFont?, mono: Bool) -> NSFont {
        let heading = NoteFormatting.isHeading(old), bold = !heading && NoteFormatting.isBold(old), italic = NoteFormatting.isItalic(old)
        return mono ? font(heading: heading, bold: bold, italic: italic) : NoteFormatting.font(heading: heading, bold: bold, italic: italic)
    }

    struct Block: Equatable {
        /// The complete block lines, including fences.
        var range: NSRange
        /// Just the code.
        var content: NSRange
        var open: NSRange
        /// Without a closing fence, the block extends to the end of the text.
        var close: NSRange?
        var language: String
    }

    static func isFence(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespaces).hasPrefix(fence) }

    static func blocks(in text: String) -> [Block] {
        let s = text as NSString
        var out: [Block] = []
        var open: (line: NSRange, language: String)?
        var at = 0
        while at < s.length {
            let line = s.paragraphRange(for: NSRange(location: at, length: 0))
            let content = s.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
            if content.hasPrefix(fence) {
                if let o = open {
                    out.append(Block(range: NSUnionRange(o.line, line),
                                     content: NSRange(location: NSMaxRange(o.line), length: line.location - NSMaxRange(o.line)),
                                     open: o.line, close: line, language: o.language))
                    open = nil
                } else {
                    open = (line, content.dropFirst(fence.count).trimmingCharacters(in: .whitespaces).lowercased())
                }
            }
            at = NSMaxRange(line)
        }
        if let o = open {
            out.append(Block(range: NSRange(location: o.line.location, length: s.length - o.line.location),
                             content: NSRange(location: NSMaxRange(o.line), length: s.length - NSMaxRange(o.line)),
                             open: o.line, close: nil, language: o.language))
        }
        return out
    }

    // MARK: Highlighting

    enum Token: Equatable { case comment, string, number, keyword }

    private static let hashLanguages: Set = ["python", "py", "sh", "bash", "zsh", "shell", "ruby", "rb", "yaml", "yml", "toml"]

    private static let keywords: Set<String> = Set("""
    actor and as async await break case catch chan class const continue def default defer del do done elif else enum
    esac except export extends extension false False fi final finally fn for from func function go guard if impl
    implements import in init inout interface is lambda let local match mod mut new nil none None not null or
    package pass private protected protocol pub public raise repeat return self Self static struct super switch then
    this throw throws trait true True try type typeof undefined use var void when where while with yield
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static let sqlKeywords: Set<String> = Set("""
    add all alter and as asc between by create delete desc distinct drop exists from group having in index insert into
    is join key left like limit not null on or order outer primary references right select set table union unique
    update values view where with inner
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static func pattern(_ language: String) -> String {
        var comments = [#"//[^\n]*"#, #"/\*[\s\S]*?(?:\*/|\z)"#]
        if hashLanguages.contains(language) { comments = [#"(?<![^\s])#[^\n]*"#] }
        if language == "sql" { comments = [#"--[^\n]*"#, comments[1]] }
        if language == "json" { comments = [#"(?!)"#] }
        let strings = #""(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\])*`"#
        return "(\(comments.joined(separator: "|")))|(\(strings))|(\\b\\d[\\d_]*(?:\\.\\d+)?\\b|\\b0x[0-9a-fA-F]+\\b)|([A-Za-z_][A-Za-z0-9_]*)"
    }

    static func tokens(_ code: String, language: String) -> [(range: NSRange, token: Token)] {
        guard let regex = try? NSRegularExpression(pattern: pattern(language)) else { return [] }
        let s = code as NSString
        return regex.matches(in: code, range: NSRange(location: 0, length: s.length)).compactMap { m in
            for (group, token) in [(1, Token.comment), (2, .string), (3, .number)] where m.range(at: group).location != NSNotFound {
                return (m.range, token)
            }
            let word = s.substring(with: m.range)
            let known = language == "sql" ? sqlKeywords.contains(word.lowercased()) : keywords.contains(word)
            return known ? (m.range, .keyword) : nil
        }
    }

    // MARK: Style

    /// Text colors for the dark screen or paper.
    struct Theme {
        var text: NSColor, fence: NSColor, comment: NSColor, string: NSColor, number: NSColor, keyword: NSColor
        static var screen: Theme { Theme(text: .white, fence: NSColor(white: 1, alpha: 0.4), comment: NSColor(white: 1, alpha: 0.5),
                                         string: .systemOrange, number: .systemYellow, keyword: .systemPink) }
        static var paper: Theme { Theme(text: .black, fence: .gray, comment: .darkGray,
                                        string: NSColor(srgbRed: 0.72, green: 0.2, blue: 0.1, alpha: 1),
                                        number: NSColor(srgbRed: 0.1, green: 0.3, blue: 0.75, alpha: 1),
                                        keyword: NSColor(srgbRed: 0.6, green: 0.1, blue: 0.5, alpha: 1)) }
        func color(_ t: Token) -> NSColor {
            switch t {
            case .comment: comment
            case .string: string
            case .number: number
            case .keyword: keyword
            }
        }
    }

    private static func isMono(_ value: Any?) -> Bool { (value as? NSFont)?.fontDescriptor.symbolicTraits.contains(.monoSpace) ?? false }

    /// Apply fonts and colors to blocks and restore normal styling to text that is no longer code.
    static func style(_ storage: NSMutableAttributedString, theme: Theme = .screen) {
        let all = NSRange(location: 0, length: storage.length)
        var mono: [(NSRange, NSFont?)] = []
        storage.enumerateAttribute(.font, in: all) { value, range, _ in if isMono(value) { mono.append((range, value as? NSFont)) } }
        let found = storage.string.contains(fence) ? blocks(in: storage.string) : []
        guard theme.text != Theme.screen.text || !found.isEmpty || !mono.isEmpty else { return }
        storage.beginEditing()
        for (r, old) in mono { storage.addAttribute(.font, value: font(like: old, mono: false), range: r) }
        storage.addAttribute(.foregroundColor, value: theme.text, range: all)
        let s = storage.string as NSString
        for block in found {
            var runs: [(NSRange, NSFont?)] = []
            storage.enumerateAttribute(.font, in: block.range) { value, range, _ in runs.append((range, value as? NSFont)) }
            for (r, old) in runs { storage.addAttribute(.font, value: font(like: old, mono: true), range: r) }
            for line in [block.open, block.close].compactMap({ $0 }) { storage.addAttribute(.foregroundColor, value: theme.fence, range: line) }
            for t in tokens(s.substring(with: block.content), language: block.language) {
                storage.addAttribute(.foregroundColor, value: theme.color(t.token),
                                     range: NSRange(location: block.content.location + t.range.location, length: t.range.length))
            }
        }
        storage.endEditing()
    }

    // MARK: "Code" button

    struct Edit: Equatable {
        /// Back to front, so changes do not shift each other's positions.
        var changes: [(range: NSRange, text: String)]
        var cursor: Int
        static func == (a: Edit, b: Edit) -> Bool {
            a.cursor == b.cursor && a.changes.count == b.changes.count && zip(a.changes, b.changes).allSatisfy { $0.range == $1.range && $0.text == $1.text }
        }
    }

    /// Inside a block, remove the fences; outside, fence the selected lines.
    static func toggle(_ text: String, selection: NSRange) -> Edit {
        let s = text as NSString
        // The cursor at the end of the text, right against the closing fence, is still inside the block.
        let atEnd = selection.location == s.length && !text.hasSuffix("\n")
        if let b = blocks(in: text).first(where: { selection.location >= $0.range.location && (selection.location < NSMaxRange($0.range) || $0.close == nil || atEnd && NSMaxRange($0.range) == s.length) }) {
            var changes: [(NSRange, String)] = []
            if let close = b.close { changes.append((close, "")) }
            changes.append((b.open, ""))
            return Edit(changes: changes, cursor: max(selection.location - b.open.length, b.open.location))
        }
        var lines = s.paragraphRange(for: selection)
        let breaks = s.substring(with: lines).hasSuffix("\n")
        if breaks { lines.length -= 1 }
        let open = fence + "\n", close = "\n" + fence
        return Edit(changes: [(NSRange(location: NSMaxRange(lines), length: 0), close), (NSRange(location: lines.location, length: 0), open)],
                    cursor: selection.location + open.utf16.count)
    }
}
