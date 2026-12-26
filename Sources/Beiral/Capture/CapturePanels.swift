import AppKit
import SwiftUI

/// Contagem grande no meio da tela. Clicar nela (ou pedir outra captura) cancela. Portado do Printou.
@MainActor
enum CaptureCountdown {
    private static var counting: Task<Void, Error>?

    /// `true` quando havia uma contagem, que foi cancelada.
    @discardableResult
    static func cancel() -> Bool {
        guard let task = counting else { return false }
        counting = nil
        task.cancel()
        return true
    }

    /// `false` quando cancelaram: não é para capturar.
    static func run(seconds: Int) async -> Bool {
        guard seconds > 0, let screen = NSScreen.underMouse() else { return true }
        let model = Model(value: seconds)
        let size = CGSize(width: 160, height: 160)
        let panel = CaptureChromePanel(contentRect: CGRect(x: screen.frame.midX - 80, y: screen.frame.midY - 80,
                                                           width: size.width, height: size.height),
                                       styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = FirstMouseHostingView(rootView: CountdownView(model: model))
        panel.orderFrontRegardless()
        let task = Task {
            for v in stride(from: seconds, to: 0, by: -1) {
                model.value = v
                try await Task.sleep(for: .seconds(1))
            }
        }
        counting = task
        let finished = (try? await task.value) != nil
        counting = nil
        panel.orderOut(nil)
        if finished { try? await Task.sleep(for: .milliseconds(120)) } // o painel sai da tela antes da foto
        return finished
    }

    private final class Model: ObservableObject {
        @Published var value: Int
        init(value: Int) { self.value = value }
    }

    private struct CountdownView: View {
        @ObservedObject var model: Model
        var body: some View {
            Text("\(model.value)")
                .font(.system(size: 84, weight: .bold, design: .rounded))
                .frame(width: 140, height: 140)
                .glassEffect(.regular, in: .circle)
                .frame(width: 160, height: 160)
                .contentTransition(.numericText())
                .animation(.snappy, value: model.value)
                .contentShape(Circle())
                .onTapGesture { CaptureCountdown.cancel() }
                .help("Click to cancel")
                .accessibilityLabel("Countdown: \(model.value). Click to cancel.")
        }
    }
}

/// Depois de escolher a área no "Tudo em um", uma barra com as ações. As fases seguintes acrescentam as delas.
@MainActor
enum AllInOneBar {
    private static var backdrop: Backdrop?
    private static var panel: CaptureChromePanel?
    /// O app que volta para a frente quando a barra fecha.
    private static var previous: NSRunningApplication?

    enum Choice {
        /// `nil`: o que os Ajustes pedem.
        case deliver(AfterCapture?)
        case text, scroll
    }

    static let actions: [(title: String, symbol: String, choice: Choice)] = [
        (String(localized: "capture.verb", defaultValue: "Capture"), "camera", .deliver(nil)),
        (String(localized: "Copy"), "doc.on.doc", .deliver(AfterCapture(copy: true))),
        (String(localized: "Save"), "square.and.arrow.down", .deliver(AfterCapture(save: true))),
        (String(localized: "Shelf"), "tray.and.arrow.down", .deliver(AfterCapture(tray: true))),
        (String(localized: "Pin"), "pin", .deliver(AfterCapture(pin: true))),
        (String(localized: "Text"), "text.viewfinder", .text),
        (String(localized: "Scroll"), "arrow.up.and.down.text.horizontal", .scroll),
    ]

    static func show(screen: NSScreen, rect: CGRect, frozen: CGImage?, returnTo: NSRunningApplication?, choose: @escaping (Choice) -> Void) {
        close()
        previous = returnTo
        confirmAction = { close(); choose(.deliver(nil)) }
        let backdrop = Backdrop(screen: screen, selection: rect, frozen: frozen)
        self.backdrop = backdrop
        NSApp.activate(ignoringOtherApps: true)
        backdrop.makeKeyAndOrderFront(nil)

        let hosting = FirstMouseHostingView(rootView: Bar(run: { choice in close(); choose(choice) }, cancel: { close() }).padding(10))
        let size = hosting.fittingSize
        let area = screen.cocoaRect(fromTopLeft: rect)
        let visible = screen.visibleFrame
        var origin = CGPoint(x: area.midX - size.width / 2, y: area.minY - size.height - 14)
        if origin.y < visible.minY + 8 { origin.y = area.maxY + 14 }
        if origin.y + size.height > visible.maxY - 8 { origin.y = visible.minY + 24 }
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        let panel = CaptureChromePanel(contentRect: CGRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = NSWindow.Level(rawValue: backdrop.level.rawValue + 1)
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = hosting
        panel.orderFrontRegardless()
        self.panel = panel
    }

    static func close() {
        panel?.orderOut(nil)
        backdrop?.orderOut(nil)
        panel = nil
        backdrop = nil
        confirmAction = nil
        previous?.activate()
        previous = nil
    }

    /// A tela congelada escurecida fora da seleção. Esc, botão direito ou clique fora cancelam.
    private final class Backdrop: CaptureChromePanel {
        init(screen: NSScreen, selection: CGRect, frozen: CGImage?) {
            super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            setFrame(screen.frame, display: false)
            level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            isOpaque = frozen != nil
            backgroundColor = frozen != nil ? .black : .clear
            hasShadow = false
            isReleasedWhenClosed = false
            collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let container = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
            container.wantsLayer = true
            if let frozen {
                container.layer?.contents = frozen
                container.layer?.contentsGravity = .resize
            }
            let view = Dim(selection: selection)
            view.frame = container.bounds
            container.addSubview(view)
            contentView = container
            makeFirstResponder(view)
        }

        override func cancelOperation(_ sender: Any?) { AllInOneBar.close() }
    }

    private final class Dim: NSView {
        let selection: CGRect

        init(selection: CGRect) {
            self.selection = selection
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError() }

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(selection)
            ctx.addPath(path)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.42).cgColor)
            ctx.fillPath(using: .evenOdd)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(selection.insetBy(dx: -0.5, dy: -0.5))
        }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { AllInOneBar.close() } else if event.keyCode == 36 || event.keyCode == 76 {
                // ↩ é a ação principal.
                AllInOneBar.confirm()
            } else { super.keyDown(with: event) }
        }

        override func mouseDown(with event: NSEvent) {
            if !selection.contains(convert(event.locationInWindow, from: nil)) { AllInOneBar.close() }
        }

        override func rightMouseDown(with event: NSEvent) { AllInOneBar.close() }
    }

    private static var confirmAction: (() -> Void)?
    static func confirm() { confirmAction?() }

    private struct Bar: View {
        let run: (Choice) -> Void
        let cancel: () -> Void

        var body: some View {
            HStack(spacing: 4) {
                ForEach(AllInOneBar.actions.indices, id: \.self) { i in
                    let a = AllInOneBar.actions[i]
                    Button { run(a.choice) } label: {
                        VStack(spacing: 4) {
                            Image(systemName: a.symbol).font(.system(size: 17))
                            Text(a.title).font(.system(size: 10, weight: .medium))
                        }
                        .frame(width: 58, height: 50)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Divider().frame(height: 34)
                Button(action: cancel) { Image(systemName: "xmark").frame(width: 34, height: 50).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .help("Cancel (Esc)")
                    .accessibilityLabel("Cancel")
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .glassEffect(.regular, in: .rect(cornerRadius: 22))
        }
    }
}
