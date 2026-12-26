import AppKit
import SwiftUI

/// Bridge between the formatting toolbar and the onscreen editor.
@MainActor
final class NoteEditorController: ObservableObject {
    weak var view: NoteTextView?
}

/// Rich text note editor (NSTextView).
struct NoteEditor: NSViewRepresentable {
    let note: Note
    let controller: NoteEditorController

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        let id: UUID
        /// What this editor displays: reload the text if another editor (window or notch) changes the note.
        var text = ""
        var rtf: Data?
        /// One undo manager per editor: the window's manager is shared by all notes and would retain actions from a
        /// destroyed editor.
        let undo = UndoManager()
        init(id: UUID) { self.id = id }
        func undoManager(for view: NSTextView) -> UndoManager? { undo }
        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView, let storage = tv.textStorage else { return }
            // Formatting must not change while composing an accent with a dead key.
            if !tv.hasMarkedText() { NoteCode.style(storage) }
            text = tv.string
            rtf = NoteFormatting.rtf(storage)
            NotesStore.shared.update(id, text: text, rtf: rtf)
        }

        func load(_ note: Note, into tv: NSTextView) {
            text = note.text
            rtf = note.rtf
            tv.textStorage?.setAttributedString(NoteFormatting.attributed(text: note.text, rtf: note.rtf))
            if let storage = tv.textStorage { NoteCode.style(storage) }
            tv.typingAttributes = NoteFormatting.baseAttributes
            undo.removeAllActions()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(id: note.id) }

    func makeNSView(context: Context) -> NSScrollView {
        let tv = NoteTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 120))
        tv.isRichText = true
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.insertionPointColor = .white
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.isVerticallyResizable = true
        tv.autoresizingMask = .width
        tv.textContainer?.widthTracksTextView = true
        // Smart quotes and dashes would corrupt code.
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        context.coordinator.load(note, into: tv)
        tv.delegate = context.coordinator
        controller.view = tv

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = tv
        return scroll
    }

    /// Switching notes recreates the editor (`.id`); only changes from the other editor for the same note reach here.
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView, !tv.hasMarkedText(),
              note.text != context.coordinator.text || note.rtf != context.coordinator.rtf else { return }
        context.coordinator.load(note, into: tv)
    }
}

final class NoteTextView: NSTextView {
    // MARK: Estilos

    enum Style { case heading, bold, italic, underline, strike }

    func toggle(_ style: Style) {
        switch style {
        case .underline: toggleLine(.underlineStyle)
        case .strike: toggleLine(.strikethroughStyle)
        case .bold, .italic, .heading: toggleFont(style)
        }
        window?.makeFirstResponder(self)
    }

    private func toggleFont(_ style: Style) {
        guard let storage = textStorage else { return }
        var range = selectedRange()
        // Headings apply to the entire line.
        if style == .heading { range = (string as NSString).paragraphRange(for: range) }
        let has: (NSFont?) -> Bool = switch style {
        case .bold: NoteFormatting.isBold
        case .italic: NoteFormatting.isItalic
        default: NoteFormatting.isHeading
        }
        let first = range.length > 0 ? storage.attribute(.font, at: range.location, effectiveRange: nil) : typingAttributes[.font]
        let on = !has(first as? NSFont)
        func changed(_ old: NSFont?) -> NSFont {
            let heading = style == .heading ? on : NoteFormatting.isHeading(old)
            let bold = style == .bold ? on : style == .heading ? false : NoteFormatting.isBold(old)
            return NoteFormatting.font(heading: heading, bold: !heading && bold, italic: style == .italic ? on : NoteFormatting.isItalic(old))
        }
        if range.length > 0, shouldChangeText(in: range, replacementString: nil) {
            storage.beginEditing()
            storage.enumerateAttribute(.font, in: range) { value, r, _ in storage.addAttribute(.font, value: changed(value as? NSFont), range: r) }
            storage.endEditing()
            didChangeText()
        }
        typingAttributes[.font] = changed(typingAttributes[.font] as? NSFont)
    }

    private func toggleLine(_ key: NSAttributedString.Key) {
        guard let storage = textStorage else { return }
        let range = selectedRange()
        let current = range.length > 0 ? storage.attribute(key, at: range.location, effectiveRange: nil) : typingAttributes[key]
        let value = (current as? Int ?? 0) == 0 ? NSUnderlineStyle.single.rawValue : 0
        if range.length > 0, shouldChangeText(in: range, replacementString: nil) {
            storage.addAttribute(key, value: value, range: range)
            didChangeText()
        }
        typingAttributes[key] = value
    }

    // MARK: Code

    func toggleCode() {
        let edit = NoteCode.toggle(string, selection: selectedRange())
        undoManager?.beginUndoGrouping()
        for change in edit.changes { replace(change.range, with: change.text) }
        undoManager?.endUndoGrouping()
        setSelectedRange(NSRange(location: min(edit.cursor, (string as NSString).length), length: 0))
        window?.makeFirstResponder(self)
    }

    // MARK: Listas

    func toggleList(_ kind: NoteFormatting.ListKind) {
        let text = string as NSString
        let block = text.paragraphRange(for: selectedRange())
        var starts: [Int] = [], lines: [String] = []
        var at = block.location
        repeat {
            let line = text.paragraphRange(for: NSRange(location: at, length: 0))
            starts.append(line.location)
            lines.append(text.substring(with: line))
            at = NSMaxRange(line)
        } while at < NSMaxRange(block)
        // Back to front, so the starts of earlier lines stay in place.
        undoManager?.beginUndoGrouping()
        for (start, edit) in zip(starts, NoteFormatting.toggle(kind, lines: lines)).reversed() where edit.remove > 0 || !edit.insert.isEmpty {
            replace(NSRange(location: start, length: edit.remove), with: edit.insert)
        }
        undoManager?.endUndoGrouping()
        window?.makeFirstResponder(self)
    }

    /// Replace a range while preserving undo and saving, without inheriting strikethrough or underline.
    private func replace(_ range: NSRange, with text: String) {
        guard shouldChangeText(in: range, replacementString: text) else { return }
        textStorage?.replaceCharacters(in: range, with: NSAttributedString(string: text, attributes: NoteFormatting.baseAttributes))
        didChangeText()
    }

    /// Return continues the list; on an empty item, it exits the list.
    override func insertNewline(_ sender: Any?) {
        let text = string as NSString
        let line = text.paragraphRange(for: NSRange(location: selectedRange().location, length: 0))
        let content = text.substring(with: line).trimmingCharacters(in: .newlines)
        guard let kind = NoteFormatting.listKind(of: content) else {
            super.insertNewline(sender)
            // The line after a heading returns to normal text.
            if NoteFormatting.isHeading(typingAttributes[.font] as? NSFont) { typingAttributes = NoteFormatting.baseAttributes }
            return
        }
        if content.count <= 2 {
            replace(NSRange(location: line.location, length: min(2, line.length)), with: "")
        } else if selectedRange().location < line.location + 2 {
            // Before the marker: insert a line above without duplicating the marker.
            setSelectedRange(NSRange(location: line.location, length: 0))
            super.insertNewline(sender)
        } else {
            super.insertNewline(sender)
            insertText(kind.marker, replacementRange: selectedRange())
        }
    }

    /// The notch rarely has focus: without this, the first click on text would only focus it.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Clicking the checkbox checks or unchecks the item.
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        let text = string as NSString
        guard index < text.length || index == text.length && index > 0 else { return super.mouseDown(with: event) }
        let line = text.paragraphRange(for: NSRange(location: min(index, max(text.length - 1, 0)), length: 0))
        let box = NSRange(location: line.location, length: 1)
        if line.length > 0, "☐☑".contains(text.substring(with: box)), let window,
           firstRect(forCharacterRange: box, actualRange: nil).insetBy(dx: -4, dy: -2).contains(window.convertPoint(toScreen: event.locationInWindow)) {
            let on = text.substring(with: box) == "☐"
            replace(box, with: on ? "☑" : "☐")
            return
        }
        super.mouseDown(with: event)
    }

    // MARK: Pasting and shortcuts

    /// Pasting, dragging, and Services all go through here: only sanitized RTF and plain text. Exclude HTML because the
    /// system reader would fetch the page's referenced resources over the network.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.rtf, .string] }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .rtf, let data = pboard.data(forType: .rtf), let rich = NSAttributedString(rtf: data, documentAttributes: nil) else {
            return type == .string && super.readSelection(from: pboard, type: type)
        }
        let clean = NoteFormatting.normalize(rich)
        let range = rangeForUserTextChange
        guard range.location != NSNotFound, shouldChangeText(in: range, replacementString: clean.string) else { return false }
        textStorage?.replaceCharacters(in: range, with: clean)
        didChangeText()
        setSelectedRange(NSRange(location: range.location + clean.length, length: 0))
        return true
    }

    override func paste(_ sender: Any?) {
        if !readSelection(from: .general, type: .rtf) { pasteAsPlainText(sender) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "b": toggle(.bold)
        case "i": toggle(.italic)
        case "u": toggle(.underline)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

/// Note formatting toolbar.
struct NoteToolbar: View {
    let controller: NoteEditorController

    var body: some View {
        HStack(spacing: 2) {
            button("textformat.size.larger", String(localized: "Heading")) { $0.toggle(.heading) }
            button("bold", String(localized: "Bold (⌘B)")) { $0.toggle(.bold) }
            button("italic", String(localized: "Italic (⌘I)")) { $0.toggle(.italic) }
            button("underline", String(localized: "Underline (⌘U)")) { $0.toggle(.underline) }
            button("strikethrough", String(localized: "Strikethrough")) { $0.toggle(.strike) }
            Divider().frame(height: 12).padding(.horizontal, 3)
            button("list.bullet", String(localized: "List")) { $0.toggleList(.bullet) }
            button("checklist", String(localized: "Checklist")) { $0.toggleList(.check) }
            button("chevron.left.forwardslash.chevron.right", String(localized: "Code block (the language goes after ```)")) { $0.toggleCode() }
            Spacer(minLength: 0)
        }
    }

    private func button(_ symbol: String, _ help: String, action: @escaping (NoteTextView) -> Void) -> some View {
        Button { if let v = controller.view { action(v) } } label: {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }
}
