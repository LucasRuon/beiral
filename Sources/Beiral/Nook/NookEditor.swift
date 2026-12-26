import SwiftUI

/// Os quadros que o arraste da edição precisa conhecer, em coordenadas da janela.
enum NookFrameID: Hashable {
    case notch
    case row(NookItem)
    case gallery(NookItem)
    /// A parte visível da galeria: um cartão que rolou para fora dela continua medido.
    case galleryArea
}

private struct NookFrameKey: PreferenceKey {
    static let defaultValue: [NookFrameID: CGRect] = [:]
    static func reduce(value: inout [NookFrameID: CGRect], nextValue: () -> [NookFrameID: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private let editSpace = "nookEdit"

/// Anota onde a view está.
struct NookFrame: ViewModifier {
    let id: NookFrameID
    func body(content: Content) -> some View {
        content.background(GeometryReader { g in
            Color.clear.preference(key: NookFrameKey.self, value: [id: g.frame(in: .named(editSpace))])
        })
    }
}

/// Um widget da fileira enquanto se edita: não responde a cliques, pode ser arrastado ou tirado.
struct NookEditTile: ViewModifier {
    let item: NookItem
    let index: Int
    let count: Int
    let editing: Bool
    /// É este que está na mão: fica só o lugar onde cairia.
    let dragged: Bool

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(!editing)
            .opacity(dragged ? 0 : 1)
            .overlay { if editing { chrome } }
            .modifier(NookFrame(id: .row(item)))
    }

    private var chrome: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return shape.fill(.white.opacity(dragged ? 0.14 : 0.001))
            .overlay(shape.strokeBorder(.white.opacity(dragged ? 0.5 : 0.18), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
            .overlay(alignment: .topTrailing) {
                if !dragged {
                    Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { NookStore.shared.remove(item) } } label: {
                        Image(systemName: "minus.circle.fill").font(.system(size: 15))
                            .symbolRenderingMode(.palette).foregroundStyle(.white, .red)
                            .frame(width: 26, height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("Tirar do Nook")
                    .accessibilityLabel("Tirar \(item.title) do Nook")
                }
            }
            .contentShape(Rectangle())
            .contextMenu {
                Button("Mover para a esquerda") { NookStore.shared.move(item, to: index - 1) }.disabled(index == 0)
                Button("Mover para a direita") { NookStore.shared.move(item, to: index + 1) }.disabled(index == count - 1)
                Button("Tirar do Nook") { NookStore.shared.remove(item) }
            }
    }
}

/// O arraste da edição (um só, para a fileira e a galeria), o fundo escurecido e o widget que segue o cursor.
/// Fica na raiz do notch: o quadro de onde se arrastou pode sumir no meio do caminho sem cancelar o gesto.
struct NookEditing: ViewModifier {
    @EnvironmentObject var model: NotchModel
    @State private var frames: [NookFrameID: CGRect] = [:]
    @State private var cursor = CGPoint.zero

    func body(content: Content) -> some View {
        content
            .background {
                if model.isEditingNook {
                    Color.black.opacity(0.82)
                        .onTapGesture { model.onExitEditing?() }
                        .transition(.opacity.animation(.easeOut(duration: 0.2)))
                }
            }
            .overlay(alignment: .topTrailing) { if model.isEditingNook { closeButton } }
            .overlay(alignment: .topLeading) { ghost }
            .coordinateSpace(.named(editSpace))
            .onPreferenceChange(NookFrameKey.self) { new in MainActor.assumeIsolated { frames = new } }
            .gesture(drag, including: model.isEditingNook ? .all : .subviews)
    }

    private var closeButton: some View {
        Button { model.onExitEditing?() } label: {
            Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.white.opacity(0.14), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Concluir (Esc)")
        .accessibilityLabel("Concluir a edição")
        .padding(.top, max(model.geometry.notchSize.height, 30) + 14)
        .padding(.trailing, 24)
    }

    @ViewBuilder private var ghost: some View {
        if let d = model.nookDrag {
            let out = d.index == nil
            NookPreviewCard(item: d.item)
                .overlay(alignment: .top) {
                    if out && d.fromRow {
                        Label("Soltar tira do Nook", systemImage: "minus.circle.fill")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 9).frame(height: 22)
                            .background(.red, in: Capsule())
                            .offset(y: -28)
                    }
                }
                .scaleEffect(0.9)
                .opacity(0.95)
                .shadow(color: .black.opacity(0.5), radius: 16, y: 8)
                .position(cursor)
                .allowsHitTesting(false)
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(editSpace))
            .onChanged { v in
                guard model.isEditingNook, var d = model.nookDrag ?? start(at: v.startLocation) else { return }
                cursor = v.location
                d.index = index(of: d.item, at: v.location)
                if d != model.nookDrag {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) { model.nookDrag = d }
                }
            }
            .onEnded { _ in
                guard let d = model.nookDrag else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                    NookStore.shared.drop(d)
                    model.nookDrag = nil
                }
            }
    }

    /// O que está sob o ponto em que o botão desceu.
    private func start(at point: CGPoint) -> NookDrag? {
        let row = NookStore.shared.visible
        // Um quadro que rolou para fora do notch continua medido: só vale o que se vê.
        if frames[.notch]?.contains(point) == true,
           let i = row.firstIndex(where: { frames[.row($0)]?.contains(point) == true }) {
            return NookDrag(item: row[i], fromRow: true, index: i)
        }
        guard frames[.galleryArea]?.contains(point) == true else { return nil }
        let item = NookItem.allCases.first { frames[.gallery($0)]?.contains(point) == true }
        return item.map { NookDrag(item: $0, fromRow: false) }
    }

    private func index(of item: NookItem, at point: CGPoint) -> Int? {
        guard NookLayout.isDropZone(point, notch: frames[.notch] ?? .zero) else { return nil }
        let rest = NookStore.shared.visible.filter { $0 != item }
        return NookLayout.insertIndex(midXs: rest.compactMap { frames[.row($0)]?.midX }, x: point.x)
    }
}

/// Título, opções e a galeria com a prévia de cada widget.
struct NookGallery: View {
    @EnvironmentObject var model: NotchModel
    @ObservedObject private var store = NookStore.shared

    /// Os mais usados primeiro.
    static let order: [NookItem] = [.media, .calendar, .shortcuts, .mirror, .notes, .todos, .pomodoro, .timers,
                                    .usage, .clipboard, .weather, .tray, .pulse, .volume]

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 8) {
                Label("Editar espaço de trabalho", systemImage: "square.and.pencil")
                    .font(.system(size: 34, weight: .thin))
                Text("Arraste widgets para o Nook para adicioná-los ou reordená-los. Arraste-os para fora para removê-los.")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 8) {
                    capsule("Divisórias", symbol: store.dividers ? "checkmark" : nil) { store.dividers.toggle() }
                    capsule("Restaurar padrão", symbol: nil) {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { store.restoreDefaults() }
                    }
                }
                .padding(.top, 2)
            }
            ViewThatFits(in: .vertical) {
                grid
                ScrollView(showsIndicators: false) { grid }
            }
            .modifier(NookFrame(id: .galleryArea))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 40)
        .padding(.top, 34)
        .padding(.bottom, 24)
        .frame(maxWidth: 1400)
        // A janela volta a ser pequena logo depois: sem isto a galeria se espremeria enquanto some.
        .frame(height: max(model.geometry.screen.frame.height / model.geometry.scale - NotchGeometry.openHeight
                           - MenuStyle.floatingHeight - 20, 200),
               alignment: .top)
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: NookPreviewCard.size.width, maximum: 280), spacing: 20)], spacing: 18) {
            ForEach(Self.order) { item in cell(item) }
        }
    }

    private func cell(_ item: NookItem) -> some View {
        let used = store.visible.contains(item)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label(item.title, systemImage: item.symbol)
                    .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 4)
                if used {
                    Label("Em uso", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold)).fixedSize()
                        .padding(.horizontal, 8).frame(height: 20)
                        .background(Color.accentColor.opacity(0.35), in: Capsule())
                }
            }
            .frame(height: 20)
            NookPreviewCard(item: item)
                .modifier(NookFrame(id: .gallery(item)))
        }
        .frame(width: NookPreviewCard.size.width)
        .contentShape(Rectangle())
        // Sem arrastar: um clique põe no fim da fileira.
        .onTapGesture { add(item) }
        .help(used ? "Já está no Nook" : "Arraste para o Nook, ou clique para pôr no fim")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(used ? "\(item.title), em uso" : "Adicionar \(item.title)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { add(item) }
    }

    private func add(_ item: NookItem) {
        guard !store.visible.contains(item) else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { store.add(item) }
    }

    private func capsule(_ text: String, symbol: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol) }
                Text(text)
            }
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 12).frame(height: 26)
            .background(.white.opacity(0.14), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
