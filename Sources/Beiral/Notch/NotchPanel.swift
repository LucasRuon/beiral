import AppKit
import SwiftUI
import SwiftTerm

/// Painel sem borda, acima da barra de menus, presente em todos os Spaces e sobre apps em tela cheia.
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

    /// Fotos e digitalizações do iPhone ou iPad (Câmera de Continuidade) entram na Bandeja: o item "Importar do
    /// iPhone" procura na janela com o teclado quem receba imagem ou PDF. Portado do Ledge.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        if sendType == nil, let returnType, TrayDrop.isCaptureType(returnType), AppModule.tray.isOn() { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func readSelection(from pasteboard: NSPasteboard) -> Bool {
        MainActor.assumeIsolated { AppModule.tray.isOn() && TrayStore.shared.importCaptured(from: pasteboard) }
    }

    // Permite digitar em campos do Nook (notas, respostas) sem ativar o app.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Chamado antes de a tecla chegar ao campo com o foco; `true` quando a tecla já foi usada.
    var onKeyDown: ((NSEvent) -> Bool)?

    /// Se o notch desta janela está aberto.
    var isNotchOpen: (() -> Bool)?

    /// ⌘L; `true` quando o notch usou.
    var onLockShortcut: (() -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // No Terminal o atalho é do Terminal.
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "l", textFocus != .terminal,
           onLockShortcut?() == true { return true }
        // Fora de um campo, o notch pode ter atalhos próprios (Prompter).
        // O AppKit oferece o atalho também a janelas sem o teclado: só a que o tem responde.
        if isKeyWindow, textFocus == nil, onKeyDown?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown?(event) == true { return }
        super.sendEvent(event)
    }

    enum TextFocus { case field, terminal }

    /// Onde o teclado está escrevendo, se em algum lugar.
    var textFocus: TextFocus? {
        if firstResponder is TerminalView { return .terminal }
        if let t = firstResponder as? NSTextView, t.isEditable { return .field }
        return nil
    }

    /// Há um caractere em composição (acento, japonês…): Esc cancela a composição, não o notch.
    var isComposing: Bool { (firstResponder as? NSTextView)?.hasMarkedText() ?? false }
}

/// O notch quase nunca é a janela com o foco: sem isto o primeiro clique só daria o foco e se perderia.
final class NotchHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
