import AppKit
import Combine
import SwiftUI

/// How much mouse shaking is needed to show the Basket.
enum ShakeSensitivity: String, CaseIterable, Identifiable {
    case low, normal, high
    var id: String { rawValue }
    var title: String {
        switch self {
        case .low: String(localized: "Low")
        case .normal: String(localized: "Normal")
        case .high: String(localized: "High")
        }
    }
    /// Direction reversals and the minimum distance of each.
    nonisolated var reversals: Int { self == .low ? 4 : (self == .normal ? 3 : 2) }
    nonisolated var distance: CGFloat { self == .low ? 50 : (self == .normal ? 35 : 25) }

    static var saved: ShakeSensitivity {
        ShakeSensitivity(rawValue: UserDefaults.standard.string(forKey: Pref.pocketSensitivity) ?? "") ?? .normal
    }
}

/// Files awaiting a format in the conversion card.
struct PocketConversion: Equatable {
    var paths: [String]
    var working = false
    var error: String?
}

/// What a Basket window displays.
enum PocketMode: Equatable {
    /// Square: empty, or a thumbnail with a count.
    case compact
    /// Grid or list, with selection.
    case expanded
    case convert(PocketConversion)

    nonisolated var size: CGSize {
        switch self {
        case .compact: PocketController.compactSize
        case .expanded: CGSize(width: 324, height: 216)
        case .convert: CGSize(width: 556, height: 224)
        }
    }
}

/// Opens Baskets (shake, shortcut, menu) and maintains a window for each visible one.
@MainActor
final class PocketController: ObservableObject {
    static let shared = PocketController()

    private let store = PocketStore.shared
    private var panels: [UUID: NSPanel] = [:]
    private var watch: AnyCancellable?
    private var points: [(x: CGFloat, t: TimeInterval)] = []
    /// The drag during which the instant Basket has already appeared.
    private var instantChange = -1
    private var emptyWork: DispatchWorkItem?
    /// Baskets with a dropped file the provider has not yet delivered, and how long to wait for it.
    private var receiving: [UUID: Date] = [:]
    private var moveWatch: [UUID: NSObjectProtocol] = [:]
    private var idleWork: [UUID: DispatchWorkItem] = [:]
    private var hovered: Set<UUID> = []
    @Published private(set) var modes: [UUID: PocketMode] = [:]
    /// Empty Baskets opened during a drag: they show the three targets.
    @Published private(set) var offering: Set<UUID> = []

    nonisolated static let compactSize = CGSize(width: 196, height: 220)

    func mode(of id: UUID) -> PocketMode { modes[id] ?? .compact }

    func start() {
        if !UserDefaults.standard.bool(forKey: Pref.pocketRestore) { store.closeAll() }
        store.sweep()
        store.prune()
        watch = store.$pockets.sink { [weak self] pockets in
            // The new value takes effect only after this cycle.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.sync() } }
        }
    }

    /// A slow provider (Photos, a large browser image) may take longer than the empty Basket timeout.
    func expect(_ id: UUID) { receiving[id] = Date().addingTimeInterval(120) }
    func received(_ id: UUID) { receiving[id] = nil }

    /// The empty Basket waiting for a file.
    private var waiting: UUID? {
        store.pockets.first { $0.paths.isEmpty && panels[$0.id] != nil && !converting($0.id) }?.id
    }
    /// A Basket with only the conversion card open.
    private var converter: UUID? { store.pockets.first { $0.paths.isEmpty && panels[$0.id] != nil && converting($0.id) }?.id }
    private func converting(_ id: UUID) -> Bool { if case .convert = mode(of: id) { true } else { false } }

    // MARK: Dragging

    /// Called for every drag event (global coordinates).
    func track(_ p: NSPoint) {
        follow(p)
        let d = UserDefaults.standard
        guard AppModule.tray.isOn(d), d.bool(forKey: Pref.trayPocket), Self.dragHasFiles, !Self.draggingFromPocket, waiting == nil,
              !DragRules.suppressesDrag(d) else {
            points.removeAll()
            return
        }
        if d.bool(forKey: Pref.pocketInstant) {
            let change = NSPasteboard(name: .drag).changeCount
            guard change != instantChange else { return }
            instantChange = change
            // An already visible Basket does not jump to the cursor on every drag.
            if d.bool(forKey: Pref.pocketMultiple) || (converter == nil && !store.filled.contains(where: { !$0.minimized })) { summon(at: p, dragging: true) }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        points.append((p.x, now))
        points.removeAll { now - $0.t > 0.7 }
        if Self.isShake(points, sensitivity: .saved) {
            points.removeAll()
            summon(at: p, dragging: true)
        }
    }

    /// Shake or shortcut: a new Basket, or the existing one when multiple Baskets are disabled.
    func summon(at p: NSPoint, dragging: Bool = false) {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        let multiple = UserDefaults.standard.bool(forKey: Pref.pocketMultiple)
        let existing = multiple && store.filled.count < PocketStore.limit ? nil : store.filled.last
        if let existing {
            store.move(existing.id, to: Self.corner(near: p))
            store.setMinimized(false, existing.id)
            sync()
            place(existing.id)
            return
        }
        if let id = waiting ?? (multiple ? nil : converter) {
            if !converting(id) { offer(id, dragging) }
            store.move(id, to: Self.corner(near: p))
            place(id)
            expireEmpty(after: 12)
            return
        }
        var corner = Self.corner(near: p)
        // A new Basket appears beside existing ones, without overlapping them.
        let taken = store.filled.filter { !$0.minimized }.map { CGPoint(x: $0.x, y: $0.y) }
        let screen = NSScreen.screens.first { $0.frame.contains(p) }?.visibleFrame
        corner = Self.beside(corner, taken: taken, within: screen.map { $0.minX...$0.maxX })
        offer(store.create(at: corner), dragging)
        sync()
        expireEmpty(after: 12)
    }

    private func offer(_ id: UUID, _ on: Bool) {
        if on { offering.insert(id) } else { offering.remove(id) }
    }

    /// When the file moves to another screen, the empty Basket follows.
    private func follow(_ p: NSPoint) {
        guard let id = waiting, let panel = panels[id], Self.dragHasFiles else { return }
        let frames = NSScreen.screens.map(\.frame)
        let here = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        guard frames.count > 1, ScreenPick.index(of: p, in: frames) != ScreenPick.index(of: here, in: frames) else { return }
        store.move(id, to: Self.corner(near: p))
        place(id)
    }

    /// On button release, an unused Basket closes, and one that lost files refreshes.
    func mouseReleased(afterDrag: Bool) {
        // An ordinary click (focusing Finder, choosing files) does not shorten the empty Basket timeout.
        if afterDrag, waiting != nil { expireEmpty(after: 1.2) }
        guard !store.pockets.isEmpty else { return }
        // The destination may still be moving the file.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated { self?.store.prune() }
        }
    }

    private func expireEmpty(after seconds: TimeInterval) {
        emptyWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let id = self.waiting else { return }
                // With the button still held, the drag continues: do not disappear midway.
                if NSEvent.pressedMouseButtons & 1 != 0 || self.hovered.contains(id) || (self.receiving[id].map { $0 > Date() } ?? false) {
                    self.expireEmpty(after: 2); return
                }
                self.store.close(id)
            }
        }
        emptyWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    // MARK: Shortcut and menu

    /// ⌃⌘8: hides visible Baskets; if none are visible, restores minimized ones or opens a new one.
    func toggle() {
        guard AppModule.tray.isOn() else { return }
        store.prune()
        if let id = waiting { store.close(id); return }
        if let id = converter, case .convert(let c) = mode(of: id) {
            if c.working { store.setMinimized(true, id) } else { store.close(id) }
            return
        }
        let visible = store.filled.filter { !$0.minimized }
        if !visible.isEmpty { visible.forEach { store.setMinimized(true, $0.id) } }
        else if !store.minimized.isEmpty { showAll() }
        else { summon(at: NSEvent.mouseLocation) }
    }

    func show(_ id: UUID) {
        store.prune()
        store.setMinimized(false, id)
        sync()
        place(id)
        panels[id]?.orderFrontRegardless()
    }

    func showAll() { for p in store.filled { show(p.id) } }

    // MARK: Modes and conversion

    func setMode(_ mode: PocketMode, _ id: UUID) {
        guard store[id] != nil else { return }
        modes[id] = mode == .compact ? nil : mode
        sync()
    }

    /// Opens the format card. ZIP is still offered when there is no common format.
    func offerConversion(_ urls: [URL], in id: UUID) {
        guard !urls.isEmpty else { return }
        var paths = urls.map(\.path)
        if case .convert(let c) = mode(of: id) {
            // A late arrival from the same drag does not restart an ongoing conversion: it stays in the Basket.
            guard !c.working else { add(urls, to: id); return }
            paths = c.paths + paths.filter { !c.paths.contains($0) }
        }
        setMode(.convert(PocketConversion(paths: paths)), id)
    }

    /// Leaves the card. `keep` retains files awaiting a format in the Basket; otherwise, a Basket left empty closes.
    func leaveConversion(_ id: UUID, keep: Bool) {
        guard case .convert(let c) = mode(of: id) else { return }
        // Returns to the grid if that is where it came from.
        let cameFromItems = store[id]?.paths.isEmpty == false
        if keep { add(c.paths.map { URL(fileURLWithPath: $0) }, to: id) }
        else { store.discard(c.paths, in: id) }
        setMode(cameFromItems ? .expanded : .compact, id)
        if store[id]?.paths.isEmpty == true { store.close(id) }
    }

    /// Adds to the Basket and, with "Copy to Shelf" enabled, copies only files not already there.
    func add(_ urls: [URL], to id: UUID) {
        let before = Set(store[id]?.paths ?? [])
        // The same file may be stored under another path (/tmp and /private/tmp): do not add it twice.
        let known = Set((store[id]?.urls ?? []).map(\.standardizedFileURL.path))
        store.add(urls.filter { !known.contains($0.standardizedFileURL.path) }, to: id)
        let new = (store[id]?.urls ?? []).filter { !before.contains($0.path) }
        if UserDefaults.standard.bool(forKey: Pref.pocketSync), !new.isEmpty { TrayStore.shared.add(new) }
    }

    func convert(_ id: UUID, _ job: (@escaping ConversionCenter.Finished) -> Void) {
        guard case .convert(var c) = mode(of: id), !c.working else { return }
        c.working = true
        c.error = nil
        setMode(.convert(c), id)
        job { [weak self] made, failures in self?.converted(id, made, failures) }
    }

    /// Results enter the Basket; if it closed during conversion, they go to the Shelf. The temporary folder is deleted
    /// only after all its output has been saved.
    private func converted(_ id: UUID, _ made: [URL], _ failures: [String]) {
        let staging = Set(made.map { $0.deletingLastPathComponent() })
        func clean() { staging.forEach { try? FileManager.default.removeItem(at: $0) } }
        func toTray() {
            guard !made.isEmpty else { return clean() }
            TrayStore.shared.add(made) { if $0 == made.count { clean() } }
        }
        guard store[id] != nil else { return toTray() }
        let before = store[id]?.paths.count ?? 0
        store.add(made, to: id)
        let stored = (store[id]?.paths.count ?? 0) - before == made.count
        if stored { if UserDefaults.standard.bool(forKey: Pref.pocketSync) { toTray() } else { clean() } }
        guard case .convert(var c) = mode(of: id) else { return }
        if failures.isEmpty, !made.isEmpty, stored {
            store.discard(c.paths, in: id)
            setMode(.expanded, id)
        } else {
            c.working = false
            c.error = failures.first ?? String(localized: "Couldn’t save the result")
            setMode(.convert(c), id)
        }
        // If hidden during conversion, reappears with the result or error.
        show(id)
    }

    // MARK: Windows

    func sync() {
        // Disabling the Shelf removes the windows; stored Basket contents remain.
        let visible = AppModule.tray.isOn() ? store.pockets.filter { !$0.minimized } : []
        if visible.isEmpty { emptyWork?.cancel() }
        for id in modes.keys where store[id] == nil { modes[id] = nil }
        for id in offering where store[id] == nil { offering.remove(id) }
        for (id, panel) in panels where !visible.contains(where: { $0.id == id }) {
            panel.orderOut(nil)
            panel.contentView = nil
            panels[id] = nil
            hovered.remove(id)
            receiving[id] = nil
            if let token = moveWatch.removeValue(forKey: id) { NotificationCenter.default.removeObserver(token) }
            idleWork.removeValue(forKey: id)?.cancel()
        }
        for p in visible {
            if !p.paths.isEmpty { offering.remove(p.id) }
            if let panel = panels[p.id] {
                if panel.frame.size != mode(of: p.id).size {
                    place(p.id)
                    idle(p.id)
                }
            } else {
                panels[p.id] = makePanel(p)
                place(p.id)
                panels[p.id]?.orderFrontRegardless()
                idle(p.id)
            }
        }
    }

    private func makePanel(_ p: PocketStore.Pocket) -> NSPanel {
        let size = mode(of: p.id).size
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        let host = NotchHostingView(rootView: PocketView(id: p.id))
        host.sizingOptions = []
        panel.contentView = host
        // Dragged by the header (only with the button held: the app also moves the window itself).
        let id = p.id
        moveWatch[id] = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if NSEvent.pressedMouseButtons & 1 != 0 { self?.moved(id) }
            }
        }
        return panel
    }

    /// Positions the window at its saved location, sized for its mode, always within a screen.
    private func place(_ id: UUID) {
        guard let panel = panels[id], let p = store[id] else { return }
        let size = mode(of: id).size
        let frames = NSScreen.screens.map(\.visibleFrame)
        guard !frames.isEmpty else { return }
        let wanted = Self.frame(anchor: CGPoint(x: p.x, y: p.y), size: size)
        let origin = Self.clamp(wanted.origin, size: size, screens: frames)
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
    }

    private func moved(_ id: UUID) {
        guard let f = panels[id]?.frame else { return }
        store.move(id, to: CGPoint(x: f.midX - Self.compactSize.width / 2, y: f.maxY))
    }

    /// "Automatically hide": minimizes the Basket when idle and the mouse is not over it.
    func hover(_ id: UUID, _ on: Bool) {
        if on { hovered.insert(id) } else { hovered.remove(id) }
        idle(id)
    }

    /// Enabling or disabling in Settings immediately applies to Baskets already on screen.
    func autoHideChanged() { panels.keys.forEach(idle) }

    private func idle(_ id: UUID) {
        idleWork.removeValue(forKey: id)?.cancel()
        guard UserDefaults.standard.bool(forKey: Pref.pocketAutoHide), !hovered.contains(id),
              store[id]?.paths.isEmpty == false else { return }
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if NSEvent.pressedMouseButtons & 1 != 0 { self.idle(id); return }
                self.store.setMinimized(true, id)
            }
        }
        idleWork[id] = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: w)
    }

    // MARK: Geometria

    /// Below the cursor on its screen; if there is no room below, above it to avoid covering the pointer.
    nonisolated static func origin(near p: CGPoint, size: CGSize, screens: [(frame: CGRect, visible: CGRect)]) -> CGPoint {
        var origin = CGPoint(x: p.x - size.width / 2, y: p.y - size.height - 40)
        guard let i = ScreenPick.index(of: p, in: screens.map(\.frame)) else { return origin }
        let f = screens[i].visible
        if origin.y < f.minY + 8 { origin.y = p.y + 40 }
        origin.x = min(max(origin.x, f.minX + 8), f.maxX - size.width - 8)
        origin.y = min(max(origin.y, f.minY + 8), f.maxY - size.height - 8)
        return origin
    }

    /// The saved position is the square's top-left corner; other sizes open centered on it.
    nonisolated static func frame(anchor: CGPoint, size: CGSize) -> CGRect {
        CGRect(x: anchor.x + (compactSize.width - size.width) / 2, y: anchor.y - size.height, width: size.width, height: size.height)
    }

    /// The top-left corner for a window that will appear near `p`.
    private static func corner(near p: CGPoint) -> CGPoint {
        let size = compactSize
        let o = origin(near: p, size: size, screens: NSScreen.screens.map { ($0.frame, $0.visibleFrame) })
        return CGPoint(x: o.x, y: o.y + size.height)
    }

    /// Beside those already visible: to the right, or to the left if there is no room on screen.
    nonisolated static func beside(_ corner: CGPoint, taken: [CGPoint], within: ClosedRange<CGFloat>? = nil) -> CGPoint {
        // Try all available positions on the right before those on the left.
        let steps = (0...taken.count).map { $0 } + (0...taken.count).dropFirst().map { -$0 }
        let width = compactSize.width
        for step in steps {
            let c = CGPoint(x: corner.x + CGFloat(step) * (width + 10), y: corner.y)
            if let within, c.x < within.lowerBound || c.x + width > within.upperBound { continue }
            if !taken.contains(where: { abs($0.x - c.x) < width && abs($0.y - c.y) < compactSize.height }) { return c }
        }
        return corner
    }

    /// A saved corner on a disconnected monitor is moved inside the nearest screen.
    nonisolated static func clamp(_ origin: CGPoint, size: CGSize, screens: [CGRect]) -> CGPoint {
        let rect = CGRect(origin: origin, size: size)
        func overlap(_ s: CGRect) -> CGFloat { let i = s.intersection(rect); return i.isNull ? 0 : i.width * i.height }
        func distance(_ s: CGRect) -> CGFloat { hypot(s.midX - rect.midX, s.midY - rect.midY) }
        guard let f = screens.max(by: { overlap($0) != overlap($1) ? overlap($0) < overlap($1) : distance($0) > distance($1) })
        else { return origin }
        return CGPoint(x: min(max(origin.x, f.minX + 8), f.maxX - size.width - 8),
                       y: min(max(origin.y, f.minY + 8), f.maxY - size.height - 8))
    }

    /// Shake = enough direction reversals, each covering a minimum distance, within 0.7 s.
    nonisolated static func isShake(_ pts: [(x: CGFloat, t: TimeInterval)], sensitivity: ShakeSensitivity = .normal) -> Bool {
        guard pts.count > sensitivity.reversals + 1 else { return false }
        let far = sensitivity.distance
        var reversals = 0
        var dir: CGFloat = 0
        var extreme = pts[0].x
        for q in pts.dropFirst() {
            let d = q.x - extreme
            if dir >= 0, d < -far { if dir != 0 { reversals += 1 }; dir = -1; extreme = q.x }
            else if dir <= 0, d > far { if dir != 0 { reversals += 1 }; dir = 1; extreme = q.x }
            else if (dir > 0 && q.x > extreme) || (dir < 0 && q.x < extreme) { extreme = q.x }
        }
        return reversals >= sensitivity.reversals
    }

    // MARK: Drag pasteboard

    /// Dragging an item from a Basket: shaking does not open another.
    static var draggingFromPocket = false

    /// The drag pasteboard retains the LAST drag's contents even after it ends. It represents an active drag only if it
    /// changed since the last mouse release (otherwise selecting text or moving a window after a file drag would be
    /// mistaken for a file drag).
    private static var settledCount = NSPasteboard(name: .drag).changeCount
    static func dragEnded() {
        settledCount = NSPasteboard(name: .drag).changeCount
        draggingFromPocket = false
    }

    /// Files or links.
    private static var dragHasFiles: Bool {
        let pb = NSPasteboard(name: .drag)
        return pb.changeCount != settledCount && pb.canReadObject(forClasses: [NSURL.self, NSFilePromiseReceiver.self], options: nil)
    }

    /// Something the Shelf can store: a file, link, or text.
    static var dragHasContent: Bool {
        let pb = NSPasteboard(name: .drag)
        return pb.changeCount != settledCount && pb.canReadObject(forClasses: [NSURL.self, NSString.self, NSFilePromiseReceiver.self], options: nil)
    }
}
