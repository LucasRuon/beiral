import AppKit
import Quartz
import SwiftUI

/// Nunca recebe o teclado: a prateleira continua com o foco e as setas trocam o item da prévia.
private final class PreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class ClipPreviewState: ObservableObject {
    @Published var itemID: UUID?
}

/// A prévia grande (Espaço), acima da prateleira. Portada da Prancheta.
@MainActor
final class ClipPreviewController {
    private var panel: PreviewPanel?
    private let state = ClipPreviewState()
    private let links = InteractiveLinkPreview()

    var isShown: Bool { panel != nil }
    var window: NSWindow? { panel }

    func show(_ item: ClipItem, above shelf: NSRect, on screen: NSScreen, shared: Bool) {
        state.itemID = item.id
        guard panel == nil else { return }
        let available = screen.visibleFrame.maxY - shelf.maxY - 32
        let width = min(760, screen.frame.width - 80)
        let height = max(min(520, available), 220)
        let frame = NSRect(x: screen.frame.midX - width / 2, y: shelf.maxY + 12, width: width, height: height)
        let panel = PreviewPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        if !shared { panel.sharingType = .none }
        let host = NotchHostingView(rootView: ClipPreviewView(state: state, links: links).environment(\.colorScheme, .dark))
        host.sizingOptions = []
        panel.contentView = host
        self.panel = panel
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = reduce ? 1 : 0
        if !reduce { panel.setFrame(frame.offsetBy(dx: 0, dy: -14), display: false) }
        panel.orderFrontRegardless()
        if !reduce {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                panel.animator().alphaValue = 1
                panel.animator().setFrame(frame, display: true)
            }
        }
    }

    func hide() {
        links.stop()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        state.itemID = nil
    }
}

private struct ClipPreviewView: View {
    @ObservedObject var state: ClipPreviewState
    let links: InteractiveLinkPreview
    @ObservedObject private var history = ClipboardHistory.shared

    var body: some View {
        VStack(spacing: 0) {
            if let item = history.entries.first(where: { $0.id == state.itemID }) {
                header(item)
                Divider()
                content(item).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(.white)
        .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func header(_ item: ClipItem) -> some View {
        HStack(spacing: 8) {
            if let app = item.app, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20)
            }
            Text(item.title ?? item.linkTitle ?? item.kind.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            if let name = item.appName { Text(name).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
            Spacer()
            Text(item.date, format: .relative(presentation: .named)).font(.system(size: 11)).foregroundStyle(.secondary)
            Text("Espaço ou Esc fecha").font(.system(size: 10)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    @ViewBuilder private func content(_ item: ClipItem) -> some View {
        if let kind = item.sensitiveKind {
            VStack(spacing: 10) {
                Image(systemName: "eye.slash").font(.system(size: 34)).foregroundStyle(.secondary)
                Text(item.shownText).font(.system(size: 15, design: .monospaced))
                Text("\(kind.label): escondido também aqui.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        } else {
            switch item.kind {
            case .text:
                ScrollView {
                    // O texto inteiro num só `Text` travaria a janela nos muito grandes.
                    Text(String(item.text.prefix(50_000))).font(.system(size: 13)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
            case .color:
                let c = RGBA(item.text.trimmingCharacters(in: .whitespacesAndNewlines))
                ZStack {
                    Color(.sRGB, red: c?.r ?? 0, green: c?.g ?? 0, blue: c?.b ?? 0, opacity: c?.a ?? 1)
                    Text(item.text).font(.system(size: 28, weight: .semibold, design: .monospaced))
                        .foregroundStyle(c?.isDark == false ? .black : .white)
                }
            case .link:
                LinkPreviewBody(item: item, links: links)
            case .image:
                HStack(spacing: 0) {
                    ClipPreviewImage(item: item)
                    if let text = item.ocr {
                        Divider()
                        recognized(text)
                    }
                }
            case .file:
                if let path = item.paths.first, FileManager.default.fileExists(atPath: path) {
                    QuickLookView(url: URL(fileURLWithPath: path))
                } else {
                    Text("O arquivo não existe mais.").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func recognized(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Texto na imagem", systemImage: "text.viewfinder").font(.system(size: 11, weight: .semibold))
                Spacer()
                Button("Copiar") { ClipShelfController.shared.copyText(text) }.controlSize(.small)
            }
            ScrollView {
                Text(text).font(.system(size: 12)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12).frame(width: 240)
    }
}

/// A imagem inteira só é lida uma vez por item.
private struct ClipPreviewImage: View {
    let item: ClipItem
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFit().padding(10) }
            else { Color.clear }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: item.id) { image = ClipboardHistory.shared.imageData(item).flatMap(NSImage.init(data:)) }
    }
}

/// O mesmo visualizador do Espaço no Finder.
private struct QuickLookView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .compact) ?? QLPreviewView()
        view.autostarts = false
        view.previewItem = url as NSURL
        return view
    }
    func updateNSView(_ view: QLPreviewView, context: Context) {
        if view.previewItem as? NSURL != url as NSURL { view.previewItem = url as NSURL }
    }
    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}
