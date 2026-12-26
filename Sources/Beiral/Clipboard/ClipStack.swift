import AppKit
import Combine
import SwiftUI

/// The Stack queue: items in the order they will be pasted.
struct ClipStackQueue: Equatable {
    private(set) var ids: [UUID] = []
    var head: UUID? { ids.first }

    /// Items already in the queue are not added again.
    mutating func add(_ id: UUID) { if !ids.contains(id) { ids.append(id) } }
    mutating func remove(_ id: UUID) { ids.removeAll { $0 == id } }
    mutating func keep(_ existing: Set<UUID>) { ids.removeAll { !existing.contains($0) } }
    mutating func advance() { if !ids.isEmpty { ids.removeFirst() } }
    mutating func clear() { ids = [] }
}

/// With Stack enabled, each copy joins the end of the queue and the clipboard always holds the first item. Each ⌘V
/// in any app pastes that item and advances to the next. Detecting ⌘V requires Accessibility; without it, the
/// window's "next" button does the same manually.
@MainActor
final class ClipStackController: ObservableObject {
    static let shared = ClipStackController()

    @Published private(set) var queue = ClipStackQueue()
    @Published private(set) var isActive = false
    @Published private(set) var canWatchPaste = false

    let history: ClipboardHistory
    /// The clipboard change count immediately after Stack writes the first item.
    private var written: Int?
    private var advancing = false
    private var monitor: Any?
    private var ownMonitor: Any?
    private var panel: NSPanel?
    private var observers: Set<AnyCancellable> = []
    private let showsPanel: Bool

    init(history: ClipboardHistory? = nil, showsPanel: Bool = true) {
        self.history = history ?? .shared
        self.showsPanel = showsPanel
    }

    var items: [ClipItem] {
        let byID = Dictionary(history.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return queue.ids.compactMap { byID[$0] }
    }

    func toggle() { if isActive { deactivate() } else { activate() } }

    func activate() {
        guard !isActive, history.enabled else { return }
        isActive = true
        history.onCapture = { [weak self] in self?.captured($0) }
        history.held = { [weak self] in Set(self?.queue.ids ?? []) }
        // Deleted or expired items leave the queue; if the first item leaves, the next takes over.
        history.$library.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcile() }
        }.store(in: &observers)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main).sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.history.enabled { self.deactivate() } else { self.layoutPanel() }
            }
        }.store(in: &observers)
        watchPaste()
        showPanel()
    }

    func deactivate() {
        guard isActive else { return }
        isActive = false
        queue.clear()
        written = nil
        history.onCapture = nil
        history.held = { [] }
        observers = []
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let ownMonitor { NSEvent.removeMonitor(ownMonitor) }
        ownMonitor = nil
        panel?.orderOut(nil)
        panel = nil
    }

    /// Append to the queue, enabling Stack if needed.
    func add(_ new: [ClipItem]) {
        activate()
        guard isActive else { return }
        let head = queue.head
        new.forEach { queue.add($0.id) }
        if queue.head != head { loadHead() }
        layoutPanel()
    }

    /// A new copy joins the queue, then the clipboard is restored to the first item.
    private func captured(_ item: ClipItem) {
        queue.add(item.id)
        loadHead()
        layoutPanel()
    }

    func remove(_ id: UUID) {
        let wasHead = queue.head == id
        queue.remove(id)
        if wasHead { loadHead() }
        layoutPanel()
    }

    func clear() {
        queue.clear()
        written = nil
        layoutPanel()
    }

    /// Rewrite the first item (after the Clipboard panel pastes something else).
    func reload() { if isActive { loadHead() } }

    private func reconcile() {
        guard isActive else { return }
        let head = queue.head
        // Rewrite only if the clipboard still holds what Stack left: preserve a password copied afterward.
        let holding = written == history.boardCount
        queue.keep(Set(history.entries.map(\.id)))
        if queue.head != head, holding { loadHead() }
        layoutPanel()
    }

    /// Put the first item on the clipboard; remove items that cannot be copied (deleted files) from the queue.
    private func loadHead() {
        written = nil
        while let head = items.first {
            if history.copy(head, moveToTop: false) {
                written = history.boardCount
                return
            }
            queue.remove(head.id)
        }
    }

    // MARK: - ⌘V in other apps

    /// A ⌘V occurred. Advance only if the clipboard still holds what Stack put there; otherwise, something else was
    /// pasted (a password, a Clipboard panel item). Repeating ⌘V before the switch pastes the same item again without
    /// skipping the next one.
    func sawPaste(delay: TimeInterval = 0.25) {
        guard isActive, !advancing, written == history.boardCount else { return }
        advancing = true
        // Let the target app read the clipboard before switching.
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.advancing = false
            if self.written == self.history.boardCount { self.advance() }
        }
    }

    /// Advance to the next item; close Stack at the end of the queue.
    func advance() {
        guard isActive, queue.head != nil else { return }
        queue.advance()
        if queue.head == nil { return deactivate() }
        loadHead()
        layoutPanel()
    }

    /// Only observe keys, without changing anything.
    private func watchPaste() {
        canWatchPaste = HUDService.hasAccessibility
        guard canWatchPaste, monitor == nil, showsPanel else { return }
        let v = PasteKey.commandV()
        let saw: (NSEvent) -> Void = { [weak self] event in
            guard event.keyCode == v, !event.isARepeat, event.modifierFlags.contains(.command),
                  !event.modifierFlags.contains(.control) else { return }
            MainActor.assumeIsolated { self?.sawPaste() }
        }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: saw)
        // The global monitor misses ⌘V in Beiral's own windows (terminal, notes).
        ownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { saw($0); return $0 }
    }

    func recheckPermission() {
        watchPaste()
        layoutPanel()
    }

    // MARK: - Window

    static let width: CGFloat = 290
    static let rowHeight: CGFloat = 32
    static let maxRows = 7

    private var height: CGFloat {
        let rows = min(items.count, Self.maxRows)
        return 40 + (rows == 0 ? 60 : CGFloat(rows) * Self.rowHeight + 8) + 28 + (canWatchPaste ? 0 : 50)
            + (history.recording ? 0 : 36)
    }

    private func showPanel() {
        guard showsPanel else { return }
        let panel = StackPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 160),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        if !UserDefaults.standard.bool(forKey: Pref.clipboardShowInSharing) { panel.sharingType = .none }
        let host = NotchHostingView(rootView: ClipStackView(stack: self).environment(\.colorScheme, .dark))
        host.sizingOptions = []
        panel.contentView = host
        self.panel = panel
        layoutPanel()
        panel.orderFrontRegardless()
    }

    /// Height follows the item count, anchored at the top right.
    private func layoutPanel() {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        let screen = panel.isVisible ? panel.screen : NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        panel.setFrame(NSRect(x: visible.maxX - Self.width - 16, y: visible.maxY - height - 12,
                              width: Self.width, height: height), display: true)
    }
}

/// Never take keyboard focus: the user keeps typing in their app.
private final class StackPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct ClipStackView: View {
    @ObservedObject var stack: ClipStackController
    @ObservedObject private var history = ClipboardHistory.shared

    var body: some View {
        let items = stack.items
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "square.stack.3d.up.fill").foregroundStyle(Color.accentColor)
                Text("Stack").font(.system(size: 13, weight: .semibold))
                if !items.isEmpty { Text("\(items.count)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary) }
                Spacer()
                if !items.isEmpty {
                    button("forward.end.fill", String(localized: "Skip to the next")) { stack.advance() }
                    button("trash", String(localized: "Empty the Stack")) { stack.clear() }
                }
                button("xmark.circle.fill", String(localized: "Close the Stack")) { stack.deactivate() }
            }
            .padding(.horizontal, 12).frame(height: 39)
            Divider()
            if items.isEmpty {
                Text("Copy items to stack them.\nEach ⌘V pastes the next one.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            row(item, position: index + 1)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            if !stack.history.recording {
                HStack(spacing: 6) {
                    Text("Capture paused: what you copy doesn’t go in.").font(.system(size: 10)).foregroundStyle(.orange)
                    Spacer(minLength: 0)
                    Button("Resume") { stack.history.unpause() }.font(.system(size: 10))
                }
                .padding(.horizontal, 12).frame(height: 36)
            }
            if !stack.canWatchPaste {
                HStack(spacing: 6) {
                    Text("Without Accessibility, the Stack can’t see ⌘V: advance with the ⏭ button.")
                        .font(.system(size: 10)).foregroundStyle(.orange)
                    Spacer(minLength: 0)
                    Button("Grant") { HUDService.requestAccessibility() }.font(.system(size: 10))
                    button("arrow.clockwise", String(localized: "Check again")) { stack.recheckPermission() }
                }
                .padding(.horizontal, 12).frame(height: 50)
            }
            Divider()
            Text(stack.canWatchPaste ? "⌘V pastes the next one" : "⌘V pastes the first one")
                .font(.system(size: 10)).foregroundStyle(.secondary).frame(height: 27)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.92))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .foregroundStyle(.white)
    }

    private func row(_ item: ClipItem, position: Int) -> some View {
        HStack(spacing: 8) {
            Text("\(position)")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .frame(width: 18, height: 18)
                .background(position == 1 ? Color.accentColor : .white.opacity(0.12), in: Circle())
            Text(item.stackTitle).font(.system(size: 12)).lineLimit(1).foregroundStyle(position == 1 ? .white : .secondary)
            Spacer(minLength: 4)
            button("minus.circle", String(localized: "Remove from the Stack")) { stack.remove(item.id) }
        }
        .padding(.horizontal, 12).frame(height: ClipStackController.rowHeight)
    }

    private func button(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 12)).frame(width: 18, height: 18).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.secondary).help(help).accessibilityLabel(help)
    }
}

extension ClipItem {
    /// One line describing the item without revealing hidden content.
    var stackTitle: String {
        switch kind {
        case .image: String(localized: "Image \(String(width))×\(String(height))")
        case .file: fileNames
        case .text, .link, .color:
            String(shownText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)).replacingOccurrences(of: "\n", with: " ⏎ ")
        }
    }
}
