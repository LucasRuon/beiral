import AppKit
import SwiftUI

struct EditorActions {
    let copy: () -> Void
    let save: () -> Void
    let saveAs: () -> Void
    let done: () -> Void
    let exportFile: () -> URL?
    let fit: () -> Void
    let addFile: () -> Void
    let addCapture: () -> Void
    let paste: () -> Void
}

/// Barra de vidro alinhada com os botões da janela. Portada do Printou.
struct EditorTopBar: View {
    @ObservedObject var doc: EditorDocument
    let actions: EditorActions
    @State private var showStyle = false
    @State private var showBackground = false
    @State private var showResize = false
    @Namespace private var glass

    static let palette: [NSColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue,
                                     .systemPurple, .systemPink, .black, .white]
    private let mainTools = AnnotationTool.allCases.filter { $0 != .crop && $0 != .image }

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    toolButton(.crop)
                    panelButton("arrow.up.left.and.arrow.down.right", "Redimensionar", on: doc.outputSize != nil) { showResize.toggle() }
                        .popover(isPresented: $showResize, arrowEdge: .bottom) { ResizePopover(doc: doc) }
                    panelButton("square.on.square.dashed", "Fundo (B)", on: doc.background != nil) { showBackground.toggle() }
                        .popover(isPresented: $showBackground, arrowEdge: .bottom) { BackgroundPopover(doc: doc) }
                }
                .padding(3)
                .glassEffect(.regular, in: .capsule)

                Spacer(minLength: 0)

                HStack(spacing: 1) {
                    ForEach(mainTools) { toolButton($0) }
                    Divider().frame(height: 18).padding(.horizontal, 3)
                    Button { showStyle.toggle() } label: {
                        Circle().fill(Color(cgColor: doc.color)).frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(.white.opacity(0.7), lineWidth: 1))
                            .frame(width: 30, height: 30)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Cor e espessura (= e - mudam o tamanho)")
                    .accessibilityLabel("Cor e espessura")
                    .popover(isPresented: $showStyle, arrowEdge: .bottom) { stylePopover }
                    Button(action: doc.undo) { Image(systemName: "arrow.uturn.backward").frame(width: 28, height: 30) }
                        .buttonStyle(.plain).disabled(!doc.canUndo).help("Desfazer (⌘Z)")
                    Button(action: doc.redo) { Image(systemName: "arrow.uturn.forward").frame(width: 28, height: 30) }
                        .buttonStyle(.plain).disabled(!doc.canRedo).help("Refazer (⇧⌘Z)")
                }
                .padding(3)
                .glassEffect(.regular, in: .capsule)

                Spacer(minLength: 0)

                Button("Salvar como…", action: actions.saveAs).buttonStyle(.glass)
                Button("Concluir", action: actions.done).buttonStyle(.glassProminent).help("Salvar, copiar e fechar (⌘↩)")
            }
        }
        .padding(.vertical, 6)
    }

    private func toolButton(_ tool: AnnotationTool) -> some View {
        Button { withAnimation(.snappy(duration: 0.2)) { doc.tool = tool } } label: {
            Image(systemName: tool.symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: 30)
                .foregroundStyle(doc.tool == tool ? Color.white : Color.primary)
                .background {
                    if doc.tool == tool {
                        Circle().fill(Color.accentColor).matchedGeometryEffect(id: "selected", in: glass)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(tool.title)
        .accessibilityLabel(tool.name)
    }

    private func panelButton(_ symbol: String, _ title: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: 30)
                .foregroundStyle(on ? Color.white : Color.primary)
                .background { if on { Circle().fill(Color.accentColor) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }

    private var stylePopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ForEach(Self.palette, id: \.self) { color in
                    let selected = EditorProject.components(color.cgColor).hex == EditorProject.components(doc.color).hex
                    Circle().fill(Color(nsColor: color)).frame(width: 22, height: 22)
                        .overlay(Circle().strokeBorder(selected ? Color.accentColor : .white.opacity(0.3), lineWidth: selected ? 3 : 1))
                        .onTapGesture { doc.color = color.cgColor }
                }
                ColorPicker("Outra cor", selection: $doc.color, supportsOpacity: false).labelsHidden()
            }
            HStack {
                Text("Espessura").font(.system(size: 12))
                Slider(value: $doc.lineWidth, in: 1...16, step: 1)
                Text("\(Int(doc.lineWidth))").font(.system(size: 12).monospacedDigit()).frame(width: 22)
            }
            if doc.tool == .counter {
                Stepper("Começar a contar em \(doc.counterStart)", value: $doc.counterStart, in: 0...999)
                    .font(.system(size: 12))
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}

private struct BackgroundPopover: View {
    @ObservedObject var doc: EditorDocument

    private var enabled: Binding<Bool> {
        Binding(get: { doc.background != nil }, set: { doc.background = $0 ? EditorBackground() : nil })
    }

    private func bind<T>(_ key: WritableKeyPath<EditorBackground, T>) -> Binding<T> {
        Binding(get: { (doc.background ?? EditorBackground())[keyPath: key] },
                set: { var b = doc.background ?? EditorBackground(); b[keyPath: key] = $0; doc.background = b })
    }

    var body: some View {
        Form {
            Toggle("Fundo", isOn: enabled)
            Group {
                Picker("Estilo", selection: bind(\.style)) {
                    ForEach(WindowBackground.allCases.filter { $0 != .transparent }) { Text($0.title).tag($0) }
                }
                Slider(value: bind(\.padding), in: 8...160, step: 4) { Text("Margem") }
                Slider(value: bind(\.cornerRadius), in: 0...40, step: 2) { Text("Cantos") }
                Toggle("Sombra", isOn: bind(\.shadow))
            }
            .disabled(doc.background == nil)
        }
        .formStyle(.grouped)
        .frame(width: 320)
    }
}

/// Tamanho do arquivo em pixels ou em porcentagem.
private struct ResizePopover: View {
    @ObservedObject var doc: EditorDocument
    @State private var percent = false
    @State private var keepRatio = true
    @State private var width: Double = 0
    @State private var height: Double = 0
    @State private var tooLarge = false

    private var natural: CGSize { doc.naturalSize }

    var body: some View {
        Form {
            Picker("Unidade", selection: $percent) {
                Text("Pixels").tag(false)
                Text("Porcentagem").tag(true)
            }
            .pickerStyle(.segmented)
            TextField("Largura", value: $width, format: .number.precision(.fractionLength(0)))
                .onChange(of: width) { _, w in
                    guard keepRatio else { return }
                    let h = percent ? w : (w * natural.height / max(1, natural.width)).rounded()
                    if abs(h - height) > 0.5 { height = h }
                }
            TextField("Altura", value: $height, format: .number.precision(.fractionLength(0)))
                .onChange(of: height) { _, h in
                    guard keepRatio else { return }
                    let w = percent ? h : (h * natural.width / max(1, natural.height)).rounded()
                    if abs(w - width) > 0.5 { width = w }
                }
            Toggle("Manter a proporção", isOn: $keepRatio)
            Text(tooLarge ? "Grande demais." : "Original: \(Int(natural.width)) × \(Int(natural.height)) px")
                .font(.caption).foregroundStyle(tooLarge ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            HStack {
                Button("Tamanho original") { doc.outputSize = nil; load() }
                Spacer()
                Button("Aplicar") {
                    let size = percent
                        ? CGSize(width: natural.width * width / 100, height: natural.height * height / 100)
                        : CGSize(width: width, height: height)
                    tooLarge = !doc.resizeOutput(to: size)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .frame(width: 320)
        .onAppear(perform: load)
        .onChange(of: percent) { _, _ in load() }
    }

    private func load() {
        let current = doc.outputSize ?? natural
        if percent {
            width = (current.width / max(1, natural.width) * 100).rounded()
            height = (current.height / max(1, natural.height) * 100).rounded()
        } else {
            width = current.width
            height = current.height
        }
    }
}

/// Zoom, imagens, alça de arrasto e ações.
struct EditorBottomBar: View {
    @ObservedObject var doc: EditorDocument
    let actions: EditorActions

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    Button("Ajustar à janela", action: actions.fit)
                    Divider()
                    ForEach([0.5, 1, 2, 4], id: \.self) { z in
                        Button("\(Int(z * 100))%") { doc.zoom = z }
                    }
                } label: {
                    Text(doc.zoom.map { "\(Int(($0 * 100).rounded()))%" } ?? "Ajustar")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .frame(width: 64)
                }
                .menuStyle(.button)
                .buttonStyle(.glass)
                .fixedSize()

                Menu {
                    Button("De um arquivo… (⌘I)", action: actions.addFile)
                    Button("Nova captura (⇧⌘I)", action: actions.addCapture)
                    Button("Colar (⌘V)", action: actions.paste)
                } label: {
                    Label("Juntar imagem", systemImage: "photo.badge.plus").font(.system(size: 12, weight: .medium))
                }
                .menuStyle(.button)
                .buttonStyle(.glass)
                .fixedSize()

                if doc.isCropped {
                    Button("Desfazer o corte", systemImage: "crop", action: doc.resetCrop).buttonStyle(.glass)
                }
                if let size = doc.outputSize {
                    Text("Saída: \(Int(size.width)) × \(Int(size.height)) px")
                        .font(.system(size: 11).monospacedDigit())
                        .padding(.horizontal, 10).frame(height: 28)
                        .glassEffect(.regular, in: .capsule)
                }

                Spacer(minLength: 0)

                FileDragHandle(provider: actions.exportFile)
                    .frame(width: 150, height: 32)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .help("Arraste para outro app")

                Spacer(minLength: 0)

                HStack(spacing: 2) {
                    ShareButton(provider: actions.exportFile).frame(width: 32, height: 30).help("Compartilhar")
                    iconButton("doc.on.doc", "Copiar (⌘C)", actions.copy)
                    iconButton("square.and.arrow.down", "Salvar (⌘S)", actions.save)
                }
                .padding(3)
                .glassEffect(.regular, in: .capsule)
            }
        }
        .padding(.vertical, 6)
    }

    private func iconButton(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).frame(width: 32, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// Arrastar a imagem editada como arquivo.
private struct FileDragHandle: NSViewRepresentable {
    let provider: () -> URL?

    func makeNSView(context: Context) -> HandleView { HandleView(provider: provider) }
    func updateNSView(_ view: HandleView, context: Context) { view.provider = provider }

    final class HandleView: NSView, NSDraggingSource, EditorDragSource {
        var provider: () -> URL?
        private let label = NSTextField(labelWithString: "≡  Arraste  ≡")

        init(provider: @escaping () -> URL?) {
            self.provider = provider
            super.init(frame: .zero)
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            label.centerXAnchor.constraint(equalTo: centerXAnchor).isActive = true
            label.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }

        required init?(coder: NSCoder) { fatalError() }
        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        private var pressed: CGPoint?
        override func mouseDown(with event: NSEvent) { pressed = event.locationInWindow }

        override func mouseDragged(with event: NSEvent) {
            // Um arrasto por clique: cada chamada de `provider` monta e grava um PNG.
            guard let start = pressed, start.distance(to: event.locationInWindow) > 3 else { return }
            pressed = nil
            guard let url = provider() else { return }
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.setDraggingFrame(bounds, contents: Thumbnail.image(at: url, maxPixels: 200) ?? NSImage())
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? [.copy] : []
        }
    }
}

private struct ShareButton: NSViewRepresentable {
    let provider: () -> URL?

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Compartilhar")!,
                              target: context.coordinator, action: #selector(Coordinator.share(_:)))
        button.isBordered = false
        return button
    }

    func updateNSView(_ view: NSButton, context: Context) { context.coordinator.provider = provider }
    func makeCoordinator() -> Coordinator { Coordinator(provider: provider) }

    final class Coordinator: NSObject {
        var provider: () -> URL?
        init(provider: @escaping () -> URL?) { self.provider = provider }
        @MainActor @objc func share(_ sender: NSButton) {
            guard let url = provider() else { return }
            NSSharingServicePicker(items: [url]).show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }
}
