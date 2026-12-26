import SwiftUI

/// Um controle deslizante com o valor, que aplica na hora e volta ao padrão.
struct TunableSlider: View {
    let title: String
    let tunable: Tunable
    let step: Double
    /// O que o notch de verdade mostra enquanto o valor muda.
    let preview: NotchPreview?
    var text: (Double) -> String = { "\(Int($0.rounded()))" }
    @AppStorage private var value: Double
    @State private var dragging = false

    init(_ title: String, _ tunable: Tunable, step: Double = 1, preview: NotchPreview? = nil, text: ((Double) -> String)? = nil) {
        self.title = title
        self.tunable = tunable
        self.step = step
        self.preview = preview
        if let text { self.text = text }
        _value = AppStorage(wrappedValue: tunable.standard, tunable.key)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(text(value)).monospacedDigit().foregroundStyle(.secondary)
                Button("Padrão") { value = tunable.standard }
                    .controlSize(.small)
                    .disabled(abs(value - tunable.standard) < step / 2)
                    .accessibilityLabel("\(title): padrão")
            }
            // Sem `step` no controle: as marcas cobririam a barra.
            Slider(value: Binding(get: { value }, set: { value = ($0 / step).rounded() * step }), in: tunable.range) { EmptyView() } onEditingChanged: { on in
                dragging = on
                show()
            }
                .labelsHidden()
                .accessibilityLabel(title)
        }
        .onChange(of: value) { _, _ in show() }
        .onDisappear { if dragging { dragging = false; show() } }
    }

    private func show() {
        if let preview { NotchManager.current?.preview(preview, held: dragging) }
    }
}

/// A largura do Nook: acompanha os widgets até você mexer no controle.
private struct NookWidthSlider: View {
    @AppStorage(Pref.nookWidth) private var chosen: Double?
    @ObservedObject private var nook = NookStore.shared
    @State private var dragging = false
    private static let step = 10.0

    /// Do menor em que os widgets cabem até o que cabe na tela: fora disso o controle andaria sem efeito.
    private var range: ClosedRange<Double> {
        let r = Tunable.nookWidth.range
        let limit = Double(NotchManager.current?.maxOpenWidth ?? r.upperBound)
        let low = min(Double(NookLayout.minWidth(for: nook.visible)), r.upperBound - Self.step)
        return low...min(max(limit, low + Self.step), r.upperBound)
    }
    private var value: Double {
        let v = chosen ?? Double(NotchManager.current?.nookWidth ?? NookLayout.notchWidth(for: nook.visible, limit: range.upperBound))
        return min(max(v, range.lowerBound), range.upperBound)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Largura do Nook")
                Spacer()
                Text(chosen == nil ? "Automática (\(Int(value.rounded())))" : "\(Int(value.rounded()))")
                    .monospacedDigit().foregroundStyle(.secondary)
                Button("Automática") { chosen = nil }
                    .controlSize(.small)
                    .disabled(chosen == nil)
                    .accessibilityLabel("Largura do Nook: automática")
            }
            Slider(value: Binding(get: { value }, set: { chosen = min(max(($0 / Self.step).rounded() * Self.step, range.lowerBound), range.upperBound) }),
                   in: range) { EmptyView() } onEditingChanged: { on in
                dragging = on
                show()
            }
                .labelsHidden()
                .accessibilityLabel("Largura do Nook")
        }
        .onChange(of: chosen) { _, _ in show() }
        .onDisappear { if dragging { dragging = false; show() } }
    }

    private func show() { NotchManager.current?.preview(.area(.nook), held: dragging) }
}

private func signed(_ v: Double) -> String { v == 0 ? "0" : String(format: "%+.0f", v) }

struct AppearanceSettings: View {
    @AppStorage(Pref.style) private var style = NotchStyle.classic.rawValue
    @AppStorage(Pref.closedStyle) private var closedStyle = ClosedStyle.compact.rawValue
    @AppStorage(Tunable.glassLevel.key) private var glass = Tunable.glassLevel.standard
    @AppStorage(Pref.animationSpeed) private var speed = AnimationSpeed.normal.rawValue
    @AppStorage(Pref.showWorkspaceMenu) private var showMenu = true
    @AppStorage(Pref.menuStyle) private var menuStyle = MenuStyle.compact.rawValue
    @AppStorage(Pref.showWorkspaceNames) private var names = false
    @AppStorage(Pref.roundButtons) private var round = true

    @AppStorage(Pref.matchResolution) private var matchResolution = true

    static let keys = [Pref.matchResolution, Pref.style, Pref.closedStyle, Pref.animationSpeed, Pref.showWorkspaceMenu, Pref.menuStyle,
                       Pref.showWorkspaceNames, Pref.roundButtons, Tunable.glassLevel.key, Pref.nookWidth, Tunable.openWidth.key,
                       Tunable.openHeight.key, Tunable.closedInlineSide.key, Tunable.closedCompactExtra.key, Tunable.notchWidth.key, Tunable.notchHeight.key, Tunable.contentMargin.key]

    /// O fator da tela interna, se for diferente de 100%.
    private static func scaledPercent(_ on: Bool) -> Int? {
        guard on, let k = NSScreen.screens.map(NotchGeometry.scale(of:)).first(where: { $0 != 1 }) else { return nil }
        return Int((k * 100).rounded())
    }

    var body: some View {
        Section("Estilo do notch") {
            OpenStylePreview(style: NotchStyle(rawValue: style) ?? .classic, glass: glass)
            Picker("Notch aberto", selection: $style) {
                ForEach(NotchStyle.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .onChange(of: style) { _, _ in NotchManager.current?.preview(.open) }
            TunableSlider("Nível do vidro", .glassLevel, step: 0.05, preview: .open) { "\(Int(($0 * 100).rounded()))%" }
                .disabled(style != NotchStyle.glass.rawValue)
            ClosedStylePreview(style: ClosedStyle(rawValue: closedStyle) ?? .compact)
            Picker("Notch fechado", selection: $closedStyle) {
                ForEach(ClosedStyle.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Text("Compacto mostra ícone e texto curto. Inline escreve o nome à esquerda da câmera e o valor à direita (música com título e artista), numa faixa mais larga que cobre parte da barra de menus.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Animação") {
            Picker("Velocidade de abrir e fechar", selection: $speed) {
                ForEach(AnimationSpeed.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .onChange(of: speed) { _, _ in NotchManager.current?.demo() }
        }
        Section("Menu de áreas") {
            Toggle("Mostrar o menu de áreas", isOn: $showMenu)
            Picker("Estilo do menu", selection: $menuStyle) {
                ForEach(MenuStyle.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .disabled(!showMenu)
            .onChange(of: menuStyle) { _, _ in NotchManager.current?.demo() }
            Toggle("Mostrar os nomes no menu", isOn: $names)
                .disabled(!showMenu || menuStyle == MenuStyle.icons.rawValue || menuStyle == MenuStyle.dots.rawValue)
            Text("\"No notch\" fica no cabeçalho; os outros flutuam abaixo do notch aberto. Sem o menu, troque de área pelos atalhos do teclado.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Tamanho do notch aberto") {
            NookWidthSlider()
            TunableSlider("Largura das outras áreas", .openWidth, step: 10, preview: .generalWidth)
            TunableSlider("Altura", .openHeight, step: 4, preview: .open)
            SettingsText("O notch abre para mostrar o tamanho enquanto você ajusta. Automática, a largura do Nook acompanha os widgets; menor do que eles pedem, eles encolhem juntos para caber. Música tem largura fixa, e a do Tray fica em Ajustes > Tray.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Tamanho do notch fechado") {
            if closedStyle == ClosedStyle.inline.rawValue {
                TunableSlider("Largura de cada lado", .closedInlineSide, step: 5, preview: .closedSides)
            } else {
                TunableSlider("Largura de cada lado", .closedCompactExtra, step: 2, preview: .closedSides, text: signed)
            }
            TunableSlider("Largura do centro", .notchWidth, preview: .closed, text: signed)
            TunableSlider("Altura do notch fechado", .notchHeight, preview: .closed, text: signed)
            Text("Os lados aparecem com música ou atividades; avisos com botões não ficam mais estreitos que o padrão. O centro e a altura partem do recorte da câmera, medido pelo sistema (0): menor que ele não se vê diferença.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Resolução") {
            Toggle("Ajustar à resolução da tela", isOn: $matchResolution)
            Text("Na tela do Mac em resoluções como \"Mais espaço\", o notch mantém o tamanho físico e fica proporcional ao recorte.")
                .font(.callout).foregroundStyle(.secondary)
            if let percent = Self.scaledPercent(matchResolution) {
                Text("Sua tela usa uma resolução ajustada, então o notch é desenhado em \(percent)%.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        Section("Interface") {
            Toggle("Botões redondos no cabeçalho", isOn: $round)
            TunableSlider("Margem do conteúdo", .contentMargin, preview: .open)
            LabeledContent("Estilo, animação, menu, tamanhos e interface") {
                Button("Restaurar padrões") { Self.keys.forEach { UserDefaults.standard.removeObject(forKey: $0) } }
            }
        }
    }
}

/// Telas sem recorte de câmera: o que fica no lugar do notch vazio.
struct NotchlessSettings: View {
    @AppStorage(Pref.emptyNotch) private var empty = EmptyNotch.handle.rawValue
    @AppStorage(Pref.handleTransparent) private var transparent = false
    @AppStorage(Pref.handleOnHover) private var onHover = false

    var body: some View {
        let mode = EmptyNotch(rawValue: empty) ?? .full
        Section("Telas sem notch") {
            Picker("Com o notch vazio, mostrar", selection: $empty) {
                ForEach(EmptyNotch.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            TunableSlider("Largura da alça", .handleWidth, step: 2).disabled(mode == .full)
            TunableSlider("Altura da alça", .handleHeight).disabled(mode == .full)
            Toggle("Alça transparente", isOn: $transparent).disabled(mode != .handle)
            Toggle("Mostrar a alça só com o mouse em cima", isOn: $onHover).disabled(mode != .handle)
            Text("Com música, atividade ou HUD o notch aparece inteiro. Com \"Nada\", a área da alça continua abrindo o notch. A alça vale onde há o Beiral (escolha as telas acima).")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct ShortcutSettings: View {
    @AppStorage(Pref.workspaceShortcuts) private var areas = true
    @AppStorage(Pref.clipboardShortcut) private var clipboard = true
    @AppStorage(Pref.pocketShortcut) private var pocket = true
    @AppStorage(Pref.clipboardStackShortcut) private var stack = true
    @AppStorage(Pref.musicArea) private var musicArea = true
    @AppStorage(Pref.calendarArea) private var calendarArea = true
    @AppStorage(Pref.captureArea) private var captureArea = true
    @AppStorage(Pref.captureShortcuts) private var shots = true
    @AppStorage(Pref.urlAPI) private var urlAPI = false
    @State private var adopted = SystemShortcuts.isAdopted()

    var body: some View {
        let _ = (musicArea, calendarArea, captureArea)
        Section("Áreas do notch") {
            Toggle("Atalhos das áreas", isOn: $areas)
            // Na ordem do menu (as ações novas entram no fim da lista interna).
            ForEach(Workspace.allCases.compactMap { ShortcutAction(rawValue: $0.rawValue) }) { action in
                ShortcutRow(action: action).disabled(!areas || action.workspace?.isAvailable == false)
            }
            Text("O mesmo atalho fecha; aberto pelo teclado, o notch fica até o mouse passar por ele ou você clicar fora.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Captura") {
            Toggle("Atalhos de captura", isOn: $shots)
            ForEach(ShortcutAction.allCases.filter { $0.captureAction != nil }) { action in
                ShortcutRow(action: action).disabled(!shots)
            }
            if Rival.printou.isRunning {
                Text("O Printou está aberto e usa os mesmos atalhos: o Beiral só os registra quando ele estiver fechado.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        Section("Atalhos de captura do macOS") {
            LabeledContent("⇧⌘3, ⇧⌘4 e ⇧⌘5") {
                Button(adopted ? "Devolver ao macOS" : "Usar no Beiral…", action: toggleSystemShortcuts)
                    .disabled(!adopted && !AppModule.capture.isOn())
            }
            Text(!adopted ? "Hoje são do macOS. Nada muda sem o seu clique, e dá para devolver quando quiser."
                 : shots ? "Agora eles são do Beiral: tela, área e Tudo em um. Os do macOS estão desligados."
                 : "Estas teclas estão sem função: os do macOS estão desligados e os atalhos de captura daqui também. Ligue-os acima ou devolva ao macOS.")
                .font(.callout).foregroundStyle(adopted && !shots ? Color.orange : .secondary)
        }
        Section("API por URL") {
            Toggle("Aceitar links beiral://", isOn: $urlAPI)
            Text("Para Atalhos, scripts e lançadores: beiral://captureArea, beiral://recordScreen, beiral://openCaptureHistory, beiral://add?text=Oi. Com ela ligada, qualquer app pode abrir esses links.")
                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        }
        Section("Outros") {
            Toggle("Atalho da área de transferência", isOn: $clipboard)
            ShortcutRow(action: .clipboard).disabled(!clipboard)
            Toggle("Atalho da Pilha", isOn: $stack)
            ShortcutRow(action: .stack).disabled(!stack)
            Toggle("Atalho do Pocket", isOn: $pocket)
            ShortcutRow(action: .pocket).disabled(!pocket)
        }
        Section {
            Text("Clique no atalho e digite a nova combinação. Esc desiste; ⌫ deixa sem atalho. Combinações do macOS e as que são só ⌘ + tecla são recusadas. ⌘L (bloquear o notch aberto) é fixo.")
                .font(.callout).foregroundStyle(.secondary)
            Button("Restaurar padrões") {
                // Sem devolver ao macOS, ⇧⌘3 a 5 ficariam sem dono.
                if adopted { toggleSystemShortcuts() }
                ShortcutAction.allCases.forEach { UserDefaults.standard.removeObject(forKey: $0.prefKey) }
            }
        }
    }

    private func toggleSystemShortcuts() {
        if adopted {
            if !SystemShortcuts.giveBack() { SystemShortcuts.failed() }
        } else if SystemShortcuts.confirmAdopt(), !SystemShortcuts.adopt() {
            SystemShortcuts.failed()
        }
        adopted = SystemShortcuts.isAdopted()
    }
}

/// Uma linha com o gravador.
private struct ShortcutRow: View {
    let action: ShortcutAction
    @AppStorage private var stored: String
    @State private var monitor: Any?
    @State private var problem: String?
    @State private var hovering = false
    private var recording: Bool { monitor != nil }
    /// O que vale de fato: o padrão some se outra ação já o gravou. Ler `stored` redesenha a linha quando muda.
    private var effective: KeyShortcut? { _ = stored; return action.current() }

    init(action: ShortcutAction) {
        self.action = action
        _stored = AppStorage(wrappedValue: action.standard.stored, action.prefKey)
    }

    var body: some View {
        LabeledContent(action.title) {
            VStack(alignment: .trailing, spacing: 2) {
                HStack {
                    Button(recording ? "Digite o atalho…" : effective?.label ?? "Sem atalho") {
                        recording ? stop() : record()
                    }
                    .monospacedDigit()
                    .onHover { hovering = $0 }
                    .accessibilityLabel("Atalho de \(action.title)")
                    Button("Padrão") { use(action.standard) }
                        .controlSize(.small)
                        .disabled(stored == action.standard.stored)
                }
                if let problem { Text(problem).font(.callout).foregroundStyle(.orange) }
                else if WorkspaceHotKeys.shared.failed.contains(action) {
                    Text("Outro app já usa este atalho.").font(.callout).foregroundStyle(.orange)
                }
            }
        }
        .onDisappear(perform: stop)
        // Trocar de app ou de janela desiste: os atalhos globais ficam suspensos só enquanto se grava aqui.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
    }

    private func use(_ keys: KeyShortcut) {
        if let p = keys.problem(for: action, others: ShortcutAction.all(), system: KeyShortcut.systemShortcuts()) {
            problem = p.message
        } else {
            problem = nil
            stored = keys.stored
        }
    }

    private func record() {
        problem = nil
        WorkspaceHotKeys.shared.isSuspended = true
        // Clicar em outro lugar desiste; no próprio botão quem desiste é a ação dele.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { event in
            guard event.type == .keyDown else {
                if !hovering { DispatchQueue.main.async { stop() } }
                return event
            }
            let keys = KeyShortcut(event: event)
            if keys.modifiers == 0 && event.keyCode == 53 {
                stop()
            } else if keys.modifiers == 0 && (event.keyCode == 51 || event.keyCode == 117) {
                stored = ""
                stop()
            } else {
                use(keys)
                if problem == nil { stop() }
            }
            return nil
        }
    }

    private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        WorkspaceHotKeys.shared.isSuspended = false
    }
}
