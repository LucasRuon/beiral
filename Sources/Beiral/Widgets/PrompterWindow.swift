import AppKit
import SwiftUI

/// Janela flutuante do Prompter: pode ir para outra tela e ficar perto da câmera, por cima dos outros apps.
@MainActor
final class PrompterWindowController: NSObject, NSWindowDelegate {
    static let shared = PrompterWindowController()
    private var panel: PrompterPanel?

    var isOpen: Bool { panel != nil }

    func toggle() { isOpen ? close() : show() }

    func show() {
        if panel == nil {
            let w = PrompterPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 380),
                                  styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            w.title = String(localized: "Prompter")
            w.titlebarAppearsTransparent = true
            w.appearance = NSAppearance(named: .darkAqua)
            w.backgroundColor = .black
            w.isFloatingPanel = true
            w.level = .floating
            w.hidesOnDeactivate = false
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.contentMinSize = NSSize(width: 560, height: 220)
            let host = NotchHostingView(rootView: PrompterReader(inWindow: true).padding(10).foregroundStyle(.white))
            host.sizingOptions = []
            w.contentView = host
            w.delegate = self
            // Lembra onde você deixou; na primeira vez, no alto da tela, junto da câmera.
            if !w.setFrameUsingName("prompterWindow"), let screen = NSScreen.main {
                let v = screen.visibleFrame
                w.setFrameOrigin(NSPoint(x: v.midX - w.frame.width / 2, y: v.maxY - w.frame.height))
            }
            w.setFrameAutosaveName("prompterWindow")
            panel = w
        }
        PrompterService.shared.windowOpen = true
        panel?.orderFrontRegardless()
    }

    func close() { panel?.close() }

    func windowWillClose(_ notification: Notification) {
        PrompterService.shared.windowOpen = false
        PrompterService.shared.pause()
        panel?.delegate = nil
        panel?.contentView = nil
        panel = nil
    }
}

/// Espaço dá play e pausa; setas voltam e avançam 10 palavras. Os atalhos do Prompter também valem.
private final class PrompterPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    private func handle(_ event: NSEvent) -> Bool {
        guard let key = PrompterKey.from(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                                         flags: event.modifierFlags) else { return false }
        PrompterService.shared.perform(key, inWindow: true)
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // O AppKit oferece o atalho também a janelas sem o teclado (a de Roteiros usa ⇧setas para selecionar).
        (isKeyWindow && handle(event)) || super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if handle(event) { return }
        let p = PrompterService.shared
        switch event.keyCode {
        case 49: p.toggle()
        case 123: p.jump(by: -10)
        case 124: p.jump(by: 10)
        default: super.keyDown(with: event)
        }
    }
}
