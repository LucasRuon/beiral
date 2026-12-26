import AppKit
import SwiftUI
import SwiftTerm

/// Borderless panel above the menu bar, present in all Spaces and over full-screen apps.
final class NotchPanel: NSPanel, NSServicesMenuRequestor {
    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        level = .mainMenu + 3
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    /// iPhone or iPad photos and scans (Continuity Camera) go to the Shelf: "Import from iPhone" looks for an image or
    /// PDF receiver in the key window.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        if sendType == nil, let returnType, TrayDrop.isCaptureType(returnType), AppModule.tray.isOn() { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func readSelection(from pasteboard: NSPasteboard) -> Bool {
        MainActor.assumeIsolated { AppModule.tray.isOn() && TrayStore.shared.importCaptured(from: pasteboard) }
    }

    // Allow typing in Home fields (notes, replies) without activating the app.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Called before the key reaches the focused field; `true` if the key has already been handled.
    var onKeyDown: ((NSEvent) -> Bool)?

    /// Whether this window's notch is open.
    var isNotchOpen: (() -> Bool)?

    /// ⌘L; `true` if handled by the notch.
    var onLockShortcut: (() -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // In Terminal, the shortcut belongs to Terminal.
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "l", textFocus != .terminal,
           onLockShortcut?() == true { return true }
        // Outside a field, the notch may have its own shortcuts (Prompter). AppKit also offers shortcuts to windows
        // without keyboard focus: only the key window responds.
        if isKeyWindow, textFocus == nil, onKeyDown?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown?(event) == true { return }
        super.sendEvent(event)
    }

    enum TextFocus { case field, terminal }

    /// Where the keyboard is typing, if anywhere.
    var textFocus: TextFocus? {
        if firstResponder is TerminalView { return .terminal }
        if let t = firstResponder as? NSTextView, t.isEditable { return .field }
        return nil
    }

    /// A character is being composed (accent, Japanese...): Esc cancels composition, not the notch.
    var isComposing: Bool { (firstResponder as? NSTextView)?.hasMarkedText() ?? false }
}

/// The notch rarely has focus: without this, the first click would only focus it and be lost.
final class NotchHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
