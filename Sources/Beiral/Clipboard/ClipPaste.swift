import AppKit
import ApplicationServices
import Carbon

/// A tecla que digita "v" com ⌘ no teclado em uso, portada da Prancheta: em Dvorak a posição do V digita K.
enum PasteKey {
    static let vPosition: CGKeyCode = 9

    static func keyCode(typing target: String = "v", translate: (CGKeyCode) -> String?) -> CGKeyCode? {
        if translate(vPosition)?.lowercased() == target { return vPosition }
        return (0..<128).map { CGKeyCode($0) }.first { translate($0)?.lowercased() == target }
    }

    /// Do layout atual; senão do layout ASCII; senão a posição do V.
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

/// Quando o ⌘V pode ser enviado depois de a prateleira sumir (portado da Prancheta). Ela não ativa o
/// Beiral, então o app de baixo continua na frente, mas o foco do teclado é nosso enquanto ela está aberta.
enum FocusHandoff {
    /// Teto para quando a Acessibilidade não responde.
    static let timeout: Duration = .milliseconds(200)
    static let pollInterval: Duration = .milliseconds(5)

    enum Decision: Equatable { case send, wait, cancel }

    /// `cancel` quando o destino é desconhecido ou o destino ou a área de transferência mudaram na espera:
    /// o item fica copiado, em vez de ser colado no lugar errado.
    static func decide(focusedPID: pid_t?, ownPID: pid_t, targetPID: pid_t?, frontmostPID: pid_t?,
                       clipboardUnchanged: Bool, elapsed: Duration) -> Decision {
        guard clipboardUnchanged, let targetPID else { return .cancel }
        if let focusedPID {
            if focusedPID == targetPID { return frontmostPID == nil || frontmostPID == targetPID ? .send : .cancel }
            if focusedPID != ownPID { return .cancel }
        }
        guard elapsed >= timeout else { return .wait }
        // O foco ainda é nosso com outro app como destino (a prateleira reabriu): nunca colar nela.
        if focusedPID != nil { return .cancel }
        return frontmostPID == targetPID ? .send : .cancel
    }

    /// O processo com o foco do teclado, segundo a Acessibilidade.
    static func focusedProcess() -> pid_t? {
        let system = AXUIElementCreateSystemWide()
        // Um app travado não pode prender a espera. No elemento do sistema o prazo vale para o processo
        // inteiro: volta ao padrão depois.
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

/// O que fazer com um pedido de colar. O item já está copiado em qualquer dos casos.
enum PastePlan: Equatable {
    case paste(pid_t)
    /// Sem Acessibilidade: só copia e explica.
    case needsPermission
    /// Não se sabe em que app colar.
    case noTarget

    /// `target` é o app que estava na frente quando o histórico abriu; `frontmost`, o de agora.
    static func make(trusted: Bool, target: pid_t?, frontmost: pid_t?, ownPID: pid_t) -> PastePlan {
        guard let target, target == frontmost, target != ownPID else { return .noTarget }
        return trusted ? .paste(target) : .needsPermission
    }
}

@MainActor
enum ClipPaster {
    /// Espera o foco voltar ao app de destino e envia ⌘V. `interrupted` desiste (a prateleira reabriu).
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
                // A consulta pode esperar um app lento: fora da thread principal.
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
