import AppKit
import ApplicationServices
import Carbon

/// Key that types "v" with ⌘ in the current layout: in Dvorak, the V key position types K.
enum PasteKey {
    static let vPosition: CGKeyCode = 9

    static func keyCode(typing target: String = "v", translate: (CGKeyCode) -> String?) -> CGKeyCode? {
        if translate(vPosition)?.lowercased() == target { return vPosition }
        return (0..<128).map { CGKeyCode($0) }.first { translate($0)?.lowercased() == target }
    }

    /// Uses the current layout, then the ASCII layout, then the V key position.
    static func commandV() -> CGKeyCode {
        let copies: [() -> Unmanaged<TISInputSource>?] = [
            { TISCopyCurrentKeyboardLayoutInputSource() },
            { TISCopyCurrentASCIICapableKeyboardLayoutInputSource() },
        ]
        for copy in copies {
            guard let layout = copy()?.takeRetainedValue() else { continue }
            if let code = keyCode(translate: { character(for: $0, in: layout) }) { return code }
        }
        return vPosition
    }

    private static func character(for keyCode: CGKeyCode, in source: TISInputSource) -> String? {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { buffer -> String? in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var deadKeys: UInt32 = 0
            var length = 0
            var characters = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8),
                                        UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                        &deadKeys, characters.count, &length, &characters)
            return status == noErr ? String(utf16CodeUnits: characters, count: length) : nil
        }
    }
}

/// When ⌘V can be sent after the Clipboard panel disappears. It does not activate Beiral, so the underlying app
/// stays in front, but keyboard focus is ours while the panel is open.
enum FocusHandoff {
    /// Timeout when Accessibility does not respond.
    static let timeout: Duration = .milliseconds(200)
    static let pollInterval: Duration = .milliseconds(5)

    enum Decision: Equatable { case send, wait, cancel }

    /// `cancel` if the destination is unknown or the destination or clipboard changed while waiting: leaves the item
    /// copied rather than pasting it in the wrong place.
    static func decide(focusedPID: pid_t?, ownPID: pid_t, targetPID: pid_t?, frontmostPID: pid_t?,
                       clipboardUnchanged: Bool, elapsed: Duration) -> Decision {
        guard clipboardUnchanged, let targetPID else { return .cancel }
        if let focusedPID {
            if focusedPID == targetPID { return frontmostPID == nil || frontmostPID == targetPID ? .send : .cancel }
            if focusedPID != ownPID { return .cancel }
        }
        guard elapsed >= timeout else { return .wait }
        // Focus is still ours with another app as the destination (the Clipboard panel reopened): never paste into it.
        if focusedPID != nil { return .cancel }
        return frontmostPID == targetPID ? .send : .cancel
    }

    /// Process with keyboard focus, according to Accessibility.
    static func focusedProcess() -> pid_t? {
        let system = AXUIElementCreateSystemWide()
        // An unresponsive app must not stall the wait. On the system element, the timeout applies to the whole process:
        // restore the default afterward.
        AXUIElementSetMessagingTimeout(system, 0.05)
        defer { AXUIElementSetMessagingTimeout(system, 0) }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(value as! AXUIElement, &pid) == .success else { return nil }
        return pid
    }
}

/// How to handle a paste request. The item is already copied in every case.
enum PastePlan: Equatable {
    case paste(pid_t)
    /// Without Accessibility: just copy and explain.
    case needsPermission
    /// The destination app is unknown.
    case noTarget

    /// `target` is the frontmost app when history opened; `frontmost` is the current one.
    static func make(trusted: Bool, target: pid_t?, frontmost: pid_t?, ownPID: pid_t) -> PastePlan {
        guard let target, target == frontmost, target != ownPID else { return .noTarget }
        return trusted ? .paste(target) : .needsPermission
    }
}

@MainActor
enum ClipPaster {
    /// Waits for focus to return to the target app, then sends ⌘V. `interrupted` cancels (the Clipboard panel
    /// reopened).
    @discardableResult
    static func send(to target: pid_t, history: ClipboardHistory? = nil, interrupted: @escaping () -> Bool = { false },
                     sent: @escaping () -> Void = {}) -> Task<Void, Never> {
        let clock = ContinuousClock()
        let start = clock.now
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let history = history ?? .shared
        let count = history.boardCount
        return Task { @MainActor in
            while true {
                // The query may wait for a slow app: run off the main thread.
                let focused = await Task.detached { FocusHandoff.focusedProcess() }.value
                if interrupted() { return }
                switch FocusHandoff.decide(focusedPID: focused, ownPID: ownPID, targetPID: target,
                                           frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                           clipboardUnchanged: history.boardCount == count, elapsed: clock.now - start) {
                case .send:
                    postCommandV()
                    return sent()
                case .cancel: return
                case .wait: try? await Task.sleep(for: FocusHandoff.pollInterval)
                }
            }
        }
    }

    private static func postCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let key = PasteKey.commandV()
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            event?.flags = .maskCommand
            event?.post(tap: .cgAnnotatedSessionEventTap)
        }
    }
}
