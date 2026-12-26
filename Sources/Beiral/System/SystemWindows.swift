import AppKit
import SwiftUI

/// Simple app window (tour, what's new, notes, and to-dos): created on open, released on close.
@MainActor
final class AppWindowController: NSObject, NSWindowDelegate {
    static let tour = AppWindowController(title: String(localized: "Welcome to Beiral"), size: TourView.size, immersive: true)
    static let rename = AppWindowController(title: String(localized: "\(Rename.oldName) Is Now Beiral"), size: NSSize(width: 560, height: 540))
    static let news = AppWindowController(title: String(localized: "What’s New in Beiral"), size: NSSize(width: 480, height: 520))

    static let notes = AppWindowController(title: String(localized: "Notes"), size: NSSize(width: 780, height: 500), minSize: NSSize(width: 660, height: 360), autosave: "notesWindow")
    static let todos = AppWindowController(title: "To-dos", size: NSSize(width: 720, height: 500), minSize: NSSize(width: 560, height: 440), autosave: "todosWindow")

    static let scripts = AppWindowController(title: String(localized: "Scripts"), size: NSSize(width: 720, height: 460), minSize: NSSize(width: 600, height: 320), autosave: "scriptsWindow")
    static let actions = AppWindowController(title: String(localized: "Shortcuts and Scripts"), size: NSSize(width: 720, height: 440), minSize: NSSize(width: 620, height: 340), autosave: "actionsWindow")

    static let captureHistory = AppWindowController(title: String(localized: "Capture History"), size: NSSize(width: 860, height: 580), minSize: NSSize(width: 560, height: 380), autosave: "captureHistoryWindow")

    static let videos = AppWindowController(title: String(localized: "Videos"), size: NSSize(width: 720, height: 520), minSize: NSSize(width: 600, height: 420), autosave: "videosWindow")

    private let title: String
    private let size: NSSize
    private var window: NSWindow?

    /// With `minSize`, the window is resizable, dark like the notch, and remembers its position.
    private let minSize: NSSize?
    private let autosave: String?

    /// No visible title bar: content reaches the edges, and dragging the background moves the window.
    private let immersive: Bool

    private init(title: String, size: NSSize, minSize: NSSize? = nil, autosave: String? = nil, immersive: Bool = false) {
        self.immersive = immersive
        self.title = title
        self.size = size
        self.minSize = minSize
        self.autosave = autosave
    }

    func windowWillClose(_ notification: Notification) {
        // Release the content: the player and window tasks stop on close.
        window?.contentViewController = nil
        window = nil
    }

    var isOpen: Bool { window != nil }

    func show(_ content: some View) {
        if window == nil {
            let host = NSHostingController(rootView: content)
            if minSize != nil || immersive { host.sizingOptions = [] }
            let w = ClosableWindow(contentViewController: host)
            w.title = title
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.setContentSize(size)
            w.isReleasedWhenClosed = false
            w.center()
            if let minSize {
                w.styleMask.insert(.resizable)
                w.contentMinSize = minSize
                w.appearance = NSAppearance(named: .darkAqua)
            }
            if immersive {
                w.styleMask = [.titled, .closable, .fullSizeContentView]
                w.titlebarAppearsTransparent = true
                w.titleVisibility = .hidden
                w.isMovableByWindowBackground = true
                w.appearance = NSAppearance(named: .darkAqua)
                w.setContentSize(size)
                w.center()
            }
            if let autosave {
                w.setFrameUsingName(autosave)
                w.setFrameAutosaveName(autosave)
            }
            window = w
            w.delegate = self
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    static func showTour() { tour.show(TourView()) }
    static func showRenameNotice() { rename.show(RenameNoticeView()) }
    static func showNews() { news.show(NewsView()) }
    static func showCaptureHistory() { captureHistory.show(CaptureHistoryView()) }
    static func showNotes() { notes.show(NotesWindowView()) }
    static func showTodos() { todos.show(TodosWindowView()) }
    static func showScripts() { scripts.show(PrompterScriptsView()) }
    static func showActions() { actions.show(QuickActionsWindowView()) }
    static func showVideos(trimming file: URL? = nil) {
        VideoWindowModel.shared.trimming = file
        videos.show(VideoWindowView())
    }
}

/// Menu bar apps have no "Close Window" menu item: handle ⌘W here.
private final class ClosableWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

struct NewsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ForEach(ReleaseNote.all) { note in
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Version \(note.version)").font(.title2.weight(.semibold))
                            Text(note.dateText()).font(.callout).foregroundStyle(.secondary)
                        }
                        ForEach(note.items) { item in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: item.symbol)
                                    .font(.system(size: 18))
                                    .foregroundStyle(.tint)
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.headline)
                                    Text(item.text).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
