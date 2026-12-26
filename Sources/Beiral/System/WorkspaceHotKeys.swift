import AppKit
import Carbon.HIToolbox
import Foundation

/// Global shortcuts (see `ShortcutAction`): notch areas, clipboard, and Basket.
/// Uses Carbon hotkey registration, which neither requests Accessibility nor reads other keys.
@MainActor
final class WorkspaceHotKeys {
    static let shared = WorkspaceHotKeys()

    var onPress: ((Workspace) -> Void)?
    var onClipboard: (() -> Void)?
    var onPocket: (() -> Void)?
    var onStack: (() -> Void)?
    var onCapture: ((CaptureAction) -> Void)?
    /// Double-tap and long press on the Shelf shortcut.
    var onTrayDoubleTap: (() -> Void)?
    var onTrayLongPress: (() -> Void)?
    private let trayGesture = HotkeyGesture()
    private var appWatcher: NSKeyValueObservation?
    private var registered: [ShortcutAction: (ref: EventHotKeyRef, keys: KeyShortcut)] = [:]
    /// Another app already owns the combination.
    private(set) var failed: Set<ShortcutAction> = []
    private var handler: EventHandlerRef?
    private var observer: Any?
    /// No shortcuts fire while the shortcut recorder listens; otherwise it would not receive the key.
    var isSuspended = false { didSet { sync() } }

    private init() {}

    private var escape: (ref: EventHotKeyRef, action: () -> Void)?
    private static let escapeID: UInt32 = 10_000

    /// Global Esc while an operation without keyboard focus runs (scrolling capture). `nil` releases it.
    func captureEscape(_ action: (() -> Void)?) {
        if let escape { UnregisterEventHotKey(escape.ref) }
        escape = nil
        guard let action else { return }
        installHandler()
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: Self.escapeID)
        if RegisterEventHotKey(UInt32(kVK_Escape), 0, id, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
            escape = (ref, action)
        }
    }

    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
        // Opening or closing an older app releases or restores its shortcuts.
        // Launch and quit notifications skip menu bar apps; observing the list catches them.
        appWatcher = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.sync() } }
        }
        sync()
    }

    private func sync() {
        let rivals = Rival.running
        let adopted = SystemShortcuts.adopted()
        func wanted(_ action: ShortcutAction) -> KeyShortcut? {
            guard !isSuspended, action.isEnabled(), let keys = action.current(),
                  !Rival.claims(keys, action: action, running: rivals, adopted: adopted) else { return nil }
            return keys
        }
        // Release all changed shortcuts first: an action may need a combination another action still holds.
        for (action, old) in registered where old.keys != wanted(action) {
            UnregisterEventHotKey(old.ref)
            registered[action] = nil
            if action == .tray { trayGesture.cancel() }
        }
        for (index, action) in ShortcutAction.allCases.enumerated() {
            let want = wanted(action)
            guard let want else { failed.remove(action); continue }
            guard registered[action] == nil else { continue }
            installHandler()
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: UInt32(index))
            // Fails when another app already uses the shortcut: the others remain active.
            if RegisterEventHotKey(UInt32(want.code), UInt32(want.modifiers), id, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
                registered[action] = (ref, want)
                failed.remove(action)
            } else {
                failed.insert(action)
            }
        }
    }

    private static let signature = OSType(0x4D4E_6368)   // "MNch"

    private func installHandler() {
        if handler == nil {
            var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                         EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                let index = Int(id.id)
                let released = GetEventKind(event) == UInt32(kEventHotKeyReleased)
                // The time the key went down or up, even if the queue is delayed.
                let time = GetEventTime(event)
                MainActor.assumeIsolated { WorkspaceHotKeys.shared.handle(index, released: released, at: time) }
                return noErr
            }, 2, &specs, nil, &handler)
        }
    }

    private func handle(_ index: Int, released: Bool, at time: TimeInterval) {
        if ShortcutAction.allCases.indices.contains(index), ShortcutAction.allCases[index] == .tray,
           UserDefaults.standard.bool(forKey: Pref.trayShortcutGestures) {
            trayGesture.onTap = { [weak self] in self?.fire(index) }
            trayGesture.onDoubleTap = onTrayDoubleTap
            trayGesture.onLongPress = onTrayLongPress
            released ? trayGesture.release(at: time) : trayGesture.press(at: time)
        } else if !released {
            fire(index)
        }
    }

    private func fire(_ index: Int) {
        if index == Int(Self.escapeID) {
            escape?.action()
            return
        }
        guard ShortcutAction.allCases.indices.contains(index) else { return }
        switch ShortcutAction.allCases[index] {
        case .clipboard: onClipboard?()
        case .pocket: onPocket?()
        case .stack: onStack?()
        case let action:
            if let shot = action.captureAction { onCapture?(shot) } else { action.workspace.map { onPress?($0) } }
        }
    }
}
