import AppKit
import SwiftUI

/// Prompter floating window: can move to another display and stay near the camera, above other apps.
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
            // Remember its last position; on first use, place it at the top of the display near the camera.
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

/// Space plays and pauses; arrows move back and forward 10 words. Prompter shortcuts also apply.
private final class PrompterPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    private func handle(_ event: NSEvent) -> Bool {
        guard let key = PrompterKey.from(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                                         flags: event.modifierFlags) else { return false }
        PrompterService.shared.perform(key, inWindow: true)
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // AppKit also offers shortcuts to windows without keyboard focus (Scripts uses ⇧arrows to select).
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
