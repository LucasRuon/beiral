import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ServiceManagement

@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    private let router = SettingsRouter()

    /// Abre na página pedida (sem pedir, fica onde estava).
    func show(page: SettingsPage? = nil) {
        if let page { router.page = page }
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(router: router)))
            w.title = "Ajustes do Beiral"
            w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            w.setContentSize(NSSize(width: 700, height: 520))
            w.isReleasedWhenClosed = false
            w.center()
            window = w
            // Fechou, solta a janela: as páginas param de reler permissões.
            var token: NSObjectProtocol?
            token = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                if let token { NotificationCenter.default.removeObserver(token) }
                MainActor.assumeIsolated { self?.window = nil }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor
final class SettingsRouter: ObservableObject {
    @Published var page: SettingsPage = .general { didSet { if !moving && oldValue != page { back.append(oldValue); forward = [] } } }
    /// Páginas visitadas, para os botões voltar e avançar.
    @Published private(set) var back: [SettingsPage] = []
    @Published private(set) var forward: [SettingsPage] = []
    private var moving = false

    func goBack() { move(from: \.back, to: \.forward) }
    func goForward() { move(from: \.forward, to: \.back) }

    private func move(from: ReferenceWritableKeyPath<SettingsRouter, [SettingsPage]>, to: ReferenceWritableKeyPath<SettingsRouter, [SettingsPage]>) {
        guard let next = self[keyPath: from].popLast() else { return }
        self[keyPath: to].append(page)
        moving = true
        page = next
        moving = false
    }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, modules, appearance, behavior, shortcuts, displays, music, hud, activities, lock, tray, capture, clipboard, calendar, widgets, messages, agents, permissions, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "Geral"
        case .modules: "Módulos"
        case .appearance: "Aparência"
        case .shortcuts: "Atalhos"
        case .behavior: "Comportamento"
        case .displays: "Telas"
        case .music: "Música"
        case .hud: "HUD"
        case .activities: "Live Activities"
        case .lock: "Tela de bloqueio"
        case .tray: "Tray"
        case .capture: "Captura"
        case .clipboard: "Área de transferência"
        case .calendar: "Calendário"
        case .widgets: "Nook e widgets"
        case .messages: "Mensagens"
        case .agents: "Agentes"
        case .permissions: "Permissões"
        case .about: "Sobre"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .modules: "switch.2"
        case .appearance: "paintbrush"
        case .shortcuts: "keyboard"
        case .behavior: "cursorarrow.motionlines"
        case .displays: "display.2"
        case .music: "music.note"
        case .hud: "speaker.wave.2"
        case .activities: "livephoto"
        case .lock: "lock.display"
        case .tray: "tray.fill"
        case .capture: "camera.viewfinder"
        case .clipboard: "doc.on.clipboard"
        case .calendar: "calendar"
        case .widgets: "square.grid.2x2"
        case .messages: "message.fill"
        case .agents: "sparkles"
        case .permissions: "hand.raised"
        case .about: "info.circle"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var router: SettingsRouter
    private var page: SettingsPage { router.page }
    @State private var query = ""

    var body: some View {
        NavigationSplitView {
            let matches = SettingsIndex.search(query)
            List(selection: Binding(get: { router.page }, set: { p in
                // No ciclo seguinte: a lista grava durante o próprio desenho, e publicar ali é indefinido.
                if let p { DispatchQueue.main.async { router.page = p } }
            })) {
                ForEach(matches) { m in
                    VStack(alignment: .leading, spacing: 2) {
                        Label(m.page.title, systemImage: m.page.symbol)
                        if !m.hits.isEmpty {
                            Text(m.hits.prefix(3).joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2).padding(.leading, 28)
                        }
                    }
                    .tag(m.page)
                }
                if matches.isEmpty { Text("Nada encontrado.").foregroundStyle(.secondary) }
            }
            .searchable(text: $query, placement: .sidebar, prompt: "Buscar ajustes")
            // Enter leva à primeira página encontrada.
            .onSubmit(of: .search) { if let first = SettingsIndex.search(query).first { router.page = first.page } }
            .navigationSplitViewColumnWidth(210)
        } detail: {
            Form { pageContent }
                .formStyle(.grouped)
                .navigationTitle(page.title)
                // Sem isto a rolagem de uma página ficaria na seguinte.
                .id(page)
                .toolbar {
                    ToolbarItemGroup(placement: .navigation) {
                        Button { router.goBack() } label: { Image(systemName: "chevron.left") }
                            .disabled(router.back.isEmpty).help("Voltar").accessibilityLabel("Voltar")
                        Button { router.goForward() } label: { Image(systemName: "chevron.right") }
                            .disabled(router.forward.isEmpty).help("Avançar").accessibilityLabel("Avançar")
                    }
                }
        }
        .frame(minWidth: 680, minHeight: 440)
    }

    @ViewBuilder private var pageContent: some View {
        switch page {
        case .general: GeneralSettings()
        case .modules: ModuleSettings()
        case .appearance: AppearanceSettings()
        case .shortcuts: ShortcutSettings()
        case .behavior: BehaviorSettings()
        case .displays: DisplaySettings()
        case .music: MusicSettings()
        case .hud: HUDSettings()
        case .activities: ActivitySettings()
        case .lock: LockScreenSettings()
        case .tray: TraySettings()
        case .capture: CaptureSettingsPage()
        case .clipboard: ClipboardSettings()
        case .calendar: CalendarSettings()
        case .widgets: WidgetSettings()
        case .messages: MessageSettings()
        case .agents: AgentSettings()
        case .permissions: PermissionSettings()
        case .about: AboutSettings()
        }
    }
}

private struct GeneralSettings: View {
    @AppStorage(Pref.showMenuBarIcon) private var menuIcon = true
    @State private var confirmReset = false

    var body: some View {
        Section("Sistema") {
            LoginItemRows()
            Toggle("Ícone na barra de menus", isOn: $menuIcon)
                .onChange(of: menuIcon) { _, on in
                    (NSApp.delegate as? AppDelegate)?.setMenuBarIconVisible(on)
                }
        }
        Section("Redefinir e sair") {
            LabeledContent("Redefinir todos os ajustes") {
                Button("Redefinir…", role: .destructive) { confirmReset = true }
            }
            LabeledContent("Sair do Beiral") {
                Button("Sair") { NSApp.terminate(nil) }
            }
        }
        .alert("Redefinir todos os ajustes?", isPresented: $confirmReset) {
            Button("Redefinir e reabrir", role: .destructive) { Self.resetAndRelaunch() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Os ajustes voltam ao padrão e o Beiral reabre; sessões do Terminal são encerradas. Notas, tarefas, arquivos e histórico ficam, assim como o que protege seus dados: área de transferência, Mensagens e os avisos delas, agentes e aprovações, links copiados, aviso de versão e privacidade.")
        }
    }

    private static func resetAndRelaunch() {
        // Antes de apagar qualquer coisa: "Voltar ao editor" cancela a redefinição inteira.
        guard AppDelegate.confirmDiscardingEdits() else { return }
        // Os atalhos voltam ao padrão: sem devolver ao macOS, ⇧⌘3 a 5 ficariam sem dono.
        if SystemShortcuts.isAdopted(), !SystemShortcuts.giveBack() {
            AppDelegate.keepEdits()
            return SystemShortcuts.failed()
        }
        // A previsão guardada leva o lugar: sai do disco junto.
        WeatherService.shared.use(.none)
        Preferences.resetAll()
        // Os serviços leem os ajustes ao abrir: reabrir é o que aplica tudo de uma vez.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\"", "sh",
                       "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }
}

private struct BehaviorSettings: View {
    @AppStorage(Pref.openOnHover) private var hover = true
    @AppStorage(Pref.openDelay) private var openDelay = 0.0
    @AppStorage(Pref.closeDelay) private var closeDelay = 0.18
    @AppStorage(Pref.hapticOnOpen) private var haptic = true
    @AppStorage(Pref.keepOpenTyping) private var typing = true
    @AppStorage(Pref.openWorkspace) private var openWorkspace = Workspace.nook.rawValue
    @AppStorage(Pref.clipboardHistory) private var clipboardHistory = true
    @AppStorage(Pref.gesturesVertical) private var vertical = true
    @AppStorage(Pref.gesturesHorizontal) private var horizontal = true
    @AppStorage(Pref.gesturesInvert) private var invert = false
    @AppStorage(Pref.lockWhileTyping) private var lockTyping = false
    @AppStorage(Pref.hoverPeek) private var hoverPeek = true
    @AppStorage(Pref.autoUnhide) private var autoUnhide = true

    var body: some View {
        Section("Abrir e fechar") {
            Picker("Ao abrir, mostrar", selection: $openWorkspace) {
                Text("A última área usada").tag(Pref.lastWorkspace)
                // A área desligada some da lista, a não ser que seja a escolhida.
                ForEach(Workspace.allCases.filter { $0 == .terminal || $0.isAvailable || $0.rawValue == openWorkspace }) {
                    Text($0.title).tag($0.rawValue)
                }
                if clipboardHistory || openWorkspace == Pref.openClipboard {
                    Text("Área de transferência").tag(Pref.openClipboard)
                }
            }
            // Fora da fileira do Nook, é o widget da área Widgets que mostra o histórico.
            .onChange(of: openWorkspace) { _, new in
                if new == Pref.openClipboard { UserDefaults.standard.set(true, forKey: WidgetKind.clipboard.prefKey) }
            }
            Toggle("Abrir ao passar o mouse", isOn: $hover)
            LabeledContent("Espera para abrir") {
                Slider(value: $openDelay, in: 0...1, step: 0.05) { EmptyView() }
                Text("\(openDelay, specifier: "%.2f") s").monospacedDigit().frame(width: 52)
            }
            .disabled(!hover)
            LabeledContent("Fica aberto depois de sair") {
                // Sem `step`: 200 marcas cobririam o controle. Arredonda em centésimos (o padrão é 0,18 s).
                Slider(value: Binding(get: { closeDelay }, set: { closeDelay = ($0 * 100).rounded() / 100 }), in: 0...2) { EmptyView() }
                Text("\(closeDelay, specifier: "%.2f") s").monospacedDigit().frame(width: 52)
            }
            Toggle("Resposta tátil ao abrir e ao soltar arquivos", isOn: $haptic)
        }
        Section("Gestos (dois dedos sobre o notch)") {
            Toggle("Para baixo abre, para cima fecha", isOn: $vertical)
            Toggle("Para os lados troca de faixa", isOn: $horizontal)
            Toggle("Inverter os lados", isOn: $invert).disabled(!horizontal)
            Text("Com o notch fechado, deslizar para cima dispensa a música e os avisos; para baixo, traz de volta. Para a esquerda avança a faixa. Sobre uma lista que rola, o deslize é só rolagem.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Notch fechado") {
            Toggle("Mostrar um resumo ao passar o mouse nas laterais", isOn: $hoverPeek)
            Text("Sobre a capa ou um aviso aparece o nome; sobre as barras, o botão de pausar. O meio, no recorte da câmera, continua abrindo o notch.")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("Trazer de volta a música dispensada quando a faixa mudar", isOn: $autoUnhide)
        }
        Section("Digitação") {
            Toggle("Não fechar enquanto escrevo", isOn: $typing)
            Toggle("Bloquear o notch enquanto escrevo", isOn: $lockTyping)
            Text("Bloqueado, ele não fecha nem com um clique fora. ⌘L, o cadeado do cabeçalho ou o botão direito no notch bloqueiam e soltam; o Esc num campo também fecha.")
                .font(.callout).foregroundStyle(.secondary)
            Text("Depois da primeira letra num campo do notch, ele fica aberto mesmo com o mouse fora. Fecha ao clicar fora, ao passar para outra janela ou com Esc (no Terminal, o Esc vai para o Terminal).")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct DisplaySettings: View {
    @AppStorage(Pref.displays) private var displays = DisplayChoice.allScreens.rawValue
    @AppStorage(Pref.fullscreenMode) private var fullscreen = FullscreenMode.notch.rawValue
    @AppStorage(Pref.islandMode) private var island = IslandMode.auto.rawValue
    @State private var screens = NSScreen.screens

    private var chosen: Set<String> { Preferences.chosenDisplays }

    /// Em Automático mostra o que vale na tela principal.
    private var previewIsland: Bool {
        switch IslandMode(rawValue: island) ?? .auto {
        case .always: true
        case .never: false
        case .auto: NSScreen.screens.first.map { NotchGeometry(screen: $0).isIsland } ?? false
        }
    }

    private func binding(for screen: NSScreen) -> Binding<Bool> {
        Binding(
            get: { screen.stableID.map(chosen.contains) ?? false },
            set: { on in
                guard let id = screen.stableID else { return }
                var ids = chosen
                if on { ids.insert(id) } else { ids.remove(id) }
                UserDefaults.standard.set(ids.sorted(), forKey: Pref.chosenDisplays)
                screens = NSScreen.screens  // força a releitura da marca
            })
    }

    var body: some View {
        Section("Onde mostrar o notch") {
            Picker("Telas", selection: $displays) {
                ForEach(DisplayChoice.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.radioGroup)
        }
        Section("Telas conectadas") {
            ForEach(screens, id: \.self) { s in
                if displays == DisplayChoice.chosen.rawValue {
                    Toggle(isOn: binding(for: s)) {
                        VStack(alignment: .leading) {
                            Text(s.localizedName)
                            Text(Self.kind(of: s)).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    LabeledContent(s.localizedName, value: Self.kind(of: s))
                }
            }
            if displays == DisplayChoice.chosen.rawValue {
                Text("Marque as telas que terão o notch. Sem nenhuma marcada, vale a tela principal.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        Section("Tela cheia") {
            Picker("Manter o notch sobre apps em tela cheia", selection: $fullscreen) {
                ForEach(FullscreenMode.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Text("\((FullscreenMode(rawValue: fullscreen) ?? .notch).caption) Vale por tela: conta só a tela onde o app está em tela cheia.")
                .font(.callout).foregroundStyle(.secondary)
        }
        if fullscreen != FullscreenMode.all.rawValue {
            Section("Mostrar mesmo em tela cheia") {
                ForEach(FullscreenItem.allCases) { FullscreenToggle(item: $0) }
                Text("O item ligado aparece por cima do app, só enquanto dura; em tela cheia o notch não abre ao passar o mouse, só com clique. Sem os pedidos de permissão ligados, o agente pergunta no próprio terminal.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        Section("Forma do notch") {
            IslandPreview(island: previewIsland)
            Picker("Ilha da câmera", selection: $island) {
                ForEach(IslandMode.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Text("A ilha é o notch solto da borda, com cantos redondos. Em Automático ela aparece nas telas cuja câmera é uma ilha; em telas externas, escolha \"Sempre ilha\" se preferir esse visual.")
                .font(.callout).foregroundStyle(.secondary)
        }
        NotchlessSettings()
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screens = NSScreen.screens
        }
    }

    private static func kind(of s: NSScreen) -> String {
        s.safeAreaInsets.top > 0 ? "com notch" : "sem notch"
    }
}

private struct FullscreenToggle: View {
    let item: FullscreenItem
    @AppStorage private var on: Bool

    init(item: FullscreenItem) {
        self.item = item
        _on = AppStorage(wrappedValue: item.defaultValue, item.prefKey)
    }

    var body: some View { Toggle(item.title, isOn: $on) }
}

/// Música e Calendário: ligar a área no menu e abrir o notch direto nela.
struct AreaSettings: View {
    let area: Workspace
    let text: String
    @AppStorage private var shown: Bool
    @AppStorage(Pref.openWorkspace) private var openWorkspace = Workspace.nook.rawValue

    init(area: Workspace, key: String, text: String) {
        self.area = area
        self.text = text
        _shown = AppStorage(wrappedValue: true, key)
    }

    var body: some View {
        Section("Área no notch") {
            Toggle("Mostrar \(area.title) no menu de áreas", isOn: $shown)
            // Só uma área é o ponto de partida: desmarcar volta ao Nook.
            Toggle("Abrir o notch em \(area.title)", isOn: Binding(
                get: { openWorkspace == area.rawValue },
                set: { openWorkspace = $0 ? area.rawValue : Workspace.nook.rawValue }))
                .disabled(!shown)
            Text(text).font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct MusicSettings: View {
    @AppStorage(Pref.musicInClosedNotch) private var closedMusic = true
    @AppStorage(Pref.songPeek) private var songPeek = true
    @AppStorage(Pref.hideMusicWhenFront) private var hideWhenFront = false
    @AppStorage(Pref.inactivityTimeout) private var timeout = 10.0
    @AppStorage(Pref.realtimeSpectrum) private var spectrum = false
    @AppStorage(Pref.mediaSource) private var source = MediaSource.system.rawValue
    @AppStorage(Pref.playerAction) private var action = PlayerAction.shuffle.rawValue
    @AppStorage(Pref.lyrics) private var lyrics = false
    @AppStorage(Pref.playerLayout) private var layout = PlayerLayout.expanded.rawValue
    @State private var hasPermission = SpectrumAnalyzer.hasPermission
    /// O macOS só pergunta uma vez: depois do primeiro pedido, restam os Ajustes do Sistema.
    @AppStorage(Pref.screenAudioAsked) private var asked = false

    var body: some View {
        AreaSettings(area: .music, key: Pref.musicArea,
                     text: "O player sozinho, numa área do menu, com o mesmo layout e a mesma fonte do Nook.")
        Section("Tocando agora") {
            Toggle("Mostrar a música com o notch fechado", isOn: $closedMusic)
            Toggle("Mostrar o título quando a faixa mudar", isOn: $songPeek).disabled(!closedMusic)
            Toggle("Ocultar quando o app da música estiver na frente", isOn: $hideWhenFront).disabled(!closedMusic)
            LabeledContent("Depois de pausar, some em") {
                Slider(value: $timeout, in: 0...60, step: 1) { EmptyView() }
                Text("\(Int(timeout)) s").monospacedDigit().frame(width: 52)
            }
            .onChange(of: timeout) { _, _ in ClosedMusicService.shared.timeoutChanged() }
            .disabled(!closedMusic)
            Text("Funciona com qualquer player que apareça no \"Tocando agora\" do macOS (Spotify, Apple Music, navegadores, VLC…). Deslize dois dedos para os lados, sobre o player ou o notch fechado, para trocar de faixa.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Player") {
            Picker("Fonte de mídia", selection: $source) {
                ForEach(MediaSource.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Picker("Layout do player", selection: $layout) {
                ForEach(PlayerLayout.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Picker("Botão extra", selection: $action) {
                ForEach(PlayerAction.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Text("Com Spotify ou Apple Music, o Beiral mostra só aquele app, por Apple Events. O botão extra aparece onde o player permite: aleatório e repetir no Music e no Spotify, curtir no Music. Na primeira vez, o macOS pede a permissão de Automação.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Letra") {
            Toggle("Mostrar letra sincronizada", isOn: $lyrics)
            Text("Com a opção ligada, o título, o artista, o álbum e a duração da música que está no player são enviados ao LRCLIB (lrclib.net), uma base comunitária de letras. Em navegadores e outros players que não são de música, só vai o que informa o álbum (vídeos comuns não informam). Quando há letra, aparece um \"L\" ao lado do título.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("No notch fechado") {
            VisualizationOptions()
        }
        .disabled(!closedMusic)
        Section("Barras de música") {
            Toggle("Espectro de áudio em tempo real", isOn: $spectrum)
            if spectrum && !hasPermission {
                HStack {
                    Label("Falta a permissão de Gravação de Tela e Áudio do Sistema.", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                    Spacer()
                    if asked {
                        Button("Abrir Ajustes") { NSWorkspace.shared.open(AppPermission.screenAudio.settingsURL) }
                    } else {
                        Button("Conceder") {
                            AppPermission.screenAudio.request()
                            hasPermission = SpectrumAnalyzer.hasPermission
                        }
                    }
                }
            }
            Text("As barras passam a seguir o som de verdade, capturando o áudio do sistema só enquanto há música tocando e o notch está à vista (com um app em tela cheia, para). Sem a permissão, ou com a opção desligada, elas usam a animação simulada. Depois de conceder, reabra o Beiral.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .onAppear { hasPermission = SpectrumAnalyzer.hasPermission }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasPermission = SpectrumAnalyzer.hasPermission
        }
    }
}

private struct VisualizationOptions: View {
    @AppStorage(Pref.musicVisual) private var visual = MusicVisual.bars.rawValue
    @AppStorage(Pref.visualColors) private var colors = true
    @AppStorage(Pref.artworkRadius) private var radius = 5.0
    @ObservedObject private var gifs = GIFStore.shared
    @State private var error: String?

    var body: some View {
        let kind = MusicVisual(rawValue: visual) ?? .bars
        let gif = gifs.image
        VisualizationPreview(visual: kind, radius: radius, gif: gif)
        Picker("Visualização", selection: $visual) {
            ForEach(MusicVisual.allCases) { Text($0.title).tag($0.rawValue) }
        }
        if kind == .gif {
            LabeledContent("Seu GIF") {
                HStack {
                    Text(gif == nil ? "Nenhum (ficam as barras)" : "Escolhido").foregroundStyle(.secondary)
                    Button("Escolher…", action: choose)
                    if gif != nil { Button("Remover") { try? FileManager.default.removeItem(at: CustomGIF.url); gifs.reload() } }
                }
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
        } else {
            Toggle("Usar a cor da capa", isOn: $colors)
        }
        LabeledContent("Cantos da capa") {
            Slider(value: $radius, in: 0...12, step: 1) { EmptyView() }
            Text("\(Int(radius))").monospacedDigit().frame(width: 52)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.gif]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try CustomGIF.install(url); error = nil } catch { self.error = error.localizedDescription }
        gifs.reload()
    }
}

private struct HUDSettings: View {
    @AppStorage(Pref.hudEnabled) private var enabled = true
    @AppStorage(Pref.hudStyle) private var style = HUDStyle.classic.rawValue
    @AppStorage(Pref.hudLabels) private var labels = true
    @AppStorage(Pref.hudColors) private var colors = true
    @AppStorage(Pref.hudAllScreens) private var allScreens = false
    @AppStorage(Pref.volumeSound) private var sound = VolumeSound.system.rawValue
    @AppStorage(Pref.hudVolume) private var volume = true
    @AppStorage(Pref.hudBrightness) private var brightness = true
    @AppStorage(Pref.hudCapsLock) private var caps = true
    @AppStorage(Pref.hudReplaceSystem) private var replace = false
    @State private var trusted = HUDService.hasAccessibility

    var body: some View {
        Section("HUD no notch") {
            Toggle("Mostrar volume, brilho e Caps Lock no notch", isOn: $enabled)
            HUDPreview(style: HUDStyle(rawValue: style) ?? .classic, labels: labels)
                .opacity(enabled ? 1 : 0.4)
            Picker("Estilo", selection: $style) {
                ForEach(HUDStyle.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .disabled(!enabled)
            Text("Classic abre uma barra segmentada embaixo do notch; Inline usa as laterais do notch, na altura da câmera. Com o notch aberto, o HUD aparece no cabeçalho.")
                .font(.callout).foregroundStyle(.secondary)
            if style == HUDStyle.inline.rawValue {
                Toggle("Escrever Volume, Brilho e Caps Lock ao lado do ícone", isOn: $labels).disabled(!enabled)
            }
            Toggle("Cores na barra de volume", isOn: $colors).disabled(!enabled)
            Toggle("Mostrar em todas as telas", isOn: $allScreens).disabled(!enabled)
            SettingsText("Desligado, o HUD aparece só nas telas que têm o notch do Beiral (Ajustes > Telas).")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("O que mostrar") {
            Toggle("Volume", isOn: $volume)
            Toggle("Brilho", isOn: $brightness)
            Toggle("Caps Lock", isOn: $caps)
        }
        .disabled(!enabled)
        Section("HUD do sistema") {
            Toggle("Substituir o HUD do macOS", isOn: $replace)
                .onChange(of: replace) { _, on in
                    if on && !HUDService.hasAccessibility { HUDService.requestAccessibility() }
                }
                .disabled(!enabled)
            if replace && enabled && !trusted {
                HStack {
                    Label("Falta a permissão de Acessibilidade.", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                    Spacer()
                    Button("Conceder") {
                        HUDService.requestAccessibility()
                        trusted = HUDService.hasAccessibility
                    }
                }
            }
            Picker("Som ao mudar o volume", selection: $sound) {
                ForEach(VolumeSound.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .disabled(!enabled || !replace)
            Text("\"Como no macOS\" segue Ajustes do Sistema > Som. Segurar ⇧ ao mudar o volume inverte a escolha naquele toque. No zero, o som é silenciado.")
                .font(.callout).foregroundStyle(.secondary)
            Text("Com a permissão, o Beiral intercepta as teclas de volume, mudo e brilho (⇧⌥ juntos dão passos menores) e o HUD do macOS deixa de aparecer. Sem ela, o notch ainda mostra o HUD, mas junto com o do sistema.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .task {
            // O macOS não avisa quando a permissão muda: relê enquanto a página está aberta.
            while !Task.isCancelled {
                trusted = HUDService.hasAccessibility
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

private struct PermissionSettings: View {
    var body: some View {
        Section {
            Text("Todas são opcionais: cada uma libera só o recurso descrito. O macOS pergunta uma vez; depois de negar, a mudança é nos Ajustes do Sistema. Algumas só valem depois de reabrir o Beiral.")
                .font(.callout).foregroundStyle(.secondary)
            PermissionRows()
        }
        Section {
            Button("Ver o tour de boas-vindas") { AppWindowController.showTour() }
        }
    }
}

private struct AboutSettings: View {
    @AppStorage(Pref.updateCheck) private var updates = true
    @AppStorage(Pref.updateSkipped) private var skipped = ""
    @ObservedObject private var checker = UpdateChecker.shared

    var body: some View {
        Section {
            LabeledContent("Versão", value: AppVersion.current)
            Text("Uma área prática no notch para arquivos, notas e atividades do dia.")
                .foregroundStyle(.secondary)
            Button("Novidades") { AppWindowController.showNews() }
        }
        Section("Atualização") {
            Toggle("Avisar quando houver versão nova", isOn: $updates)
                .onChange(of: updates) { _, _ in checker.preferenceChanged() }
            if updates { ActivitiesOffNotice(what: "a versão nova só aparece aqui e no menu da barra") }
            LabeledContent {
                Button("Verificar agora") { checker.check() }.disabled(checker.state == .checking)
            } label: {
                status
            }
            if !skipped.isEmpty {
                LabeledContent("A versão \(skipped) não aparece mais no notch") {
                    Button("Voltar a avisar") {
                        skipped = ""
                        UserDefaults.standard.removeObject(forKey: Pref.updateNotified)
                        checker.preferenceChanged()
                    }
                }
            }
            if checker.available != nil {
                LabeledContent("Para atualizar, rode no Terminal") {
                    Button("Copiar comando") {
                        NSPasteboard.general.clearForOwnWrite()
                        NSPasteboard.general.setString(UpdateChecker.updateCommand, forType: .string)
                    }
                }
                Text(UpdateChecker.updateCommand).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            }
            Text("Uma vez por dia o Beiral pede ao gh (GitHub CLI) instalado neste Mac a versão escrita na main do seu repositório privado. Ele não baixa nem instala nada.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Privacidade") {
            Text("O Beiral não coleta dados de uso e não tem servidor próprio. Ele só usa a internet para buscar a capa da música quando o player entrega apenas o endereço, baixar o vídeo que você pedir (yt-dlp), buscar a previsão do widget Clima no Open-Meteo (se você o ligar), a letra da música (se ligar) e conferir a versão nova no GitHub. O que os seus atalhos, scripts e o Terminal fizerem é por sua conta.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var status: some View {
        switch checker.state {
        case .available(let v):
            Label("Versão \(v) disponível", systemImage: "arrow.down.circle.fill").foregroundStyle(.blue)
        case .checking: Text("Verificando…")
        case .upToDate: Text("Você está na versão mais nova.")
        case .failed(let why): Text(why).foregroundStyle(.orange)
        case .idle:
            Text(checker.lastCheck.map { "Última verificação: \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Ainda não verificado")
                .foregroundStyle(.secondary)
        }
    }
}

private struct ActivitySettings: View {
    @AppStorage(Pref.liveActivities) private var enabled = true
    @AppStorage(Pref.laBattery) private var battery = true
    @AppStorage(Pref.laBluetooth) private var bluetooth = false
    @AppStorage(Pref.laDownloads) private var downloads = false
    @AppStorage(Pref.laTimer) private var timer = true
    @AppStorage(Pref.bluetoothCard) private var headsetCard = true
    @AppStorage(Pref.secondBubble) private var bubble = true
    @AppStorage(Pref.musicInClosedNotch) private var musicClosed = true
    @AppStorage(Pref.closedStyle) private var closedStyle = ClosedStyle.compact.rawValue
    @State private var minutes = 5.0
    @ObservedObject private var timerService = TimerService.shared

    var body: some View {
        Section("Live Activities") {
            Toggle("Mostrar atividades no notch", isOn: $enabled)
            ActivityPreview(activity: ActivityPreview.battery, style: ClosedStyle(rawValue: closedStyle) ?? .compact, bubble: bubble)
                .opacity(enabled ? 1 : 0.4)
            Toggle("Segunda bolha ao lado do notch", isOn: $bubble).disabled(!enabled)
            Text("Quando há duas coisas acontecendo (por exemplo, um download e música), a segunda sai do notch como uma bolha.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("O que mostrar") {
            Toggle("Bateria (carregador, carga completa, bateria fraca)", isOn: $battery)
            Toggle("Fones e acessórios Bluetooth (AirPods…)", isOn: $bluetooth)
            if bluetooth { BluetoothDeniedNotice() }
            Toggle("Downloads (Safari, Chrome, Firefox, Arc…)", isOn: $downloads)
            Toggle("Timers e cronômetro em andamento", isOn: $timer)
            Toggle("Música tocando no notch fechado", isOn: $musicClosed)
        }
        .disabled(!enabled)
        Section("Bateria") {
            BatteryOptions()
        }
        .disabled(!enabled || !battery)
        Section("Fones") {
            Toggle("Cartão com a bateria ao conectar, que depois recolhe", isOn: $headsetCard)
            Text("O aviso do próprio macOS continua aparecendo: não há forma pública de um app escondê-lo. No estilo Inline não há cartão.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .disabled(!enabled || !bluetooth)
        Section("Downloads") {
            DownloadOptions(browserOn: enabled && downloads)
        }
        Section("Timers") {
            HStack {
                Stepper(value: $minutes, in: 1...180, step: 1) { Text("\(Int(minutes)) min") }
                Spacer()
                Button("Cronômetro") { timerService.startStopwatch() }.disabled(timerService.isFull)
                Button("Iniciar") { timerService.start(minutes: minutes) }.disabled(timerService.isFull)
            }
            if !timerService.timers.isEmpty {
                LabeledContent("\(timerService.timers.count) no notch") {
                    Button("Parar todos") { timerService.cancelAll() }
                }
            }
            Text("Nomes, durações livres e a régua estão no widget Timers. Passe o mouse no tempo, ao lado do notch fechado, para pausar ou cancelar. Ao terminar, um cartão abre sob o notch com Parar e Repetir, mesmo com a contagem desligada.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section {
            Text("Ao ligar Downloads ou Fones, o macOS pede a permissão correspondente. Downloads lê só os nomes e tamanhos dos arquivos temporários da pasta; Fones usa o Bluetooth do sistema e mostra a bateria quando o macOS a informa (AirPods, Beats e parte dos outros fones).")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct BatteryOptions: View {
    @AppStorage(Pref.batteryPlugged) private var plugged = true
    @AppStorage(Pref.batteryUnplugged) private var unplugged = true
    @AppStorage(Pref.batteryFull) private var full = true
    @AppStorage(Pref.batteryLowWarn) private var lowWarn = true
    @AppStorage(Pref.batteryLow) private var low = 20

    var body: some View {
        Toggle("Ao conectar o carregador", isOn: $plugged)
        Toggle("Ao desconectar o carregador", isOn: $unplugged)
        Toggle("Quando a carga chegar a 100%", isOn: $full)
        Toggle("Quando a bateria ficar fraca", isOn: $lowWarn)
        Stepper("Bateria fraca a partir de \(low)%", value: $low, in: 5...50, step: 5).disabled(!lowWarn)
    }
}

private struct DownloadOptions: View {
    /// Os downloads do navegador. O cartão vale também para os vídeos baixados por link, que não dependem deles.
    let browserOn: Bool
    @AppStorage(Pref.downloadStyle) private var style = DownloadStyle.ring.rawValue
    @AppStorage(Pref.downloadCard) private var card = true
    @AppStorage(Pref.downloadReveal) private var reveal = true
    @AppStorage(Pref.closedStyle) private var closedStyle = ClosedStyle.compact.rawValue

    var body: some View {
        let current = DownloadStyle(rawValue: style) ?? .ring
        ActivityPreview(activity: ActivityPreview.download, style: ClosedStyle(rawValue: closedStyle) ?? .compact)
        Picker("Ao lado do notch", selection: $style) {
            ForEach(DownloadStyle.allCases) { Text($0.title).tag($0.rawValue) }
        }
        .pickerStyle(.segmented)
        .disabled(!browserOn)
        Text("\(current.caption). A porcentagem e o tempo restante dependem de o navegador informar o tamanho total (o Safari informa); sem isso aparece o tamanho já baixado.")
            .font(.callout).foregroundStyle(.secondary)
        Toggle("Cartão ao concluir um download ou um vídeo de link", isOn: $card)
        Toggle("Clique no cartão para mostrar o arquivo no Finder", isOn: $reveal).disabled(!card || !browserOn)
    }
}

private struct TraySettings: View {
    @AppStorage(Pref.trayDoubleCopy) private var doubleCopy = false
    @AppStorage(Pref.trayShortcutGestures) private var gestures = true
    @AppStorage(Pref.traySkipKey) private var skipKey = DragSkipKey.function
    @AppStorage(Pref.trayDragFormat) private var dragFormat = DragFormat.none
    @State private var ignoredApps = DragRules.ignored()
    @State private var pdfState = PDFService().state
    @State private var pdfError: String?
    @AppStorage(Pref.trayOpenOnDrag) private var openOnDrag = true
    @AppStorage(Pref.trayPocket) private var pocket = true
    @AppStorage(Pref.trayVideoDownload) private var video = true
    @AppStorage(Pref.videoQuality) private var videoQuality = VideoQuality.auto
    @AppStorage(Pref.videoFolder) private var videoFolder = ""
    @AppStorage(Pref.videoAutoTrim) private var autoTrim = false
    @ObservedObject private var videos = VideoHistory.shared
    @AppStorage(Pref.trayMenuBadge) private var badge = true
    @AppStorage(Pref.trayList) private var asList = false
    @AppStorage(Pref.trayBeside) private var beside = false
    @AppStorage(Pref.trayBesideStyle) private var besideStyle = TrayBesideStyle.count
    @AppStorage(Pref.pocketInstant) private var instant = false
    @AppStorage(Pref.pocketSensitivity) private var sensitivity = ShakeSensitivity.normal
    @AppStorage(Pref.pocketAutoHide) private var autoHide = false
    @AppStorage(Pref.pocketShortcut) private var shortcut = true
    @AppStorage(Pref.pocketMultiple) private var multiple = false
    @AppStorage(Pref.pocketRestore) private var restore = true
    @AppStorage(Pref.pocketSync) private var sync = false
    @ObservedObject private var pockets = PocketStore.shared
    @AppStorage(Pref.convertQuality) private var quality = FileConverter.Quality.high
    @ObservedObject private var store = TrayStore.shared

    private func setIgnored(_ apps: [String]) {
        ignoredApps = apps
        UserDefaults.standard.set(apps, forKey: Pref.trayIgnoredApps)
    }

    private func addIgnoredApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Ignorar"
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier,
              !ignoredApps.contains(id) else { return }
        setIgnored(ignoredApps + [id])
    }

    private func appName(_ id: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { FileManager.default.displayName(atPath: $0.path) } ?? id
    }

    var body: some View {
        Section("Tray") {
            Toggle("Abrir o Tray ao arrastar arquivos até o notch", isOn: $openOnDrag)
            Toggle("Mostrar a contagem de arquivos na barra de menus", isOn: $badge)
            Toggle("Mostrar os arquivos ao lado do notch fechado", isOn: $beside)
            if beside {
                Picker("Ao lado do notch", selection: $besideStyle) {
                    ForEach(TrayBesideStyle.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("Ícone e contador mostra quantos arquivos o Tray guarda. Miniaturas mostra os três primeiros, que dá para arrastar dali.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Picker("Ver os arquivos em", selection: $asList) {
                Text("Grade").tag(false)
                Text("Lista").tag(true)
            }
            .pickerStyle(.segmented)
            LabeledContent("Arquivos guardados", value: "\(store.items.count)")
            Button("Mostrar a pasta no Finder") { NSWorkspace.shared.open(store.directory) }
            Text("Os arquivos soltos no Tray são copiados para a pasta do Beiral; os originais não são movidos. Links e textos viram atalhos da web e TXT, e saem de novo como link e texto ao serem arrastados. Arquivos soltos juntos formam uma pilha. Clique para selecionar (AirDrop e Converter agem nos selecionados, ou em todos); duplo clique abre; o botão direito fixa, empilha, separa, renomeia e compacta. Esvaziar deixa os fixados, e o botão de desfazer traz de volta o que saiu por último.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Arrastar") {
            Picker("Segurando esta tecla, o arrasto não abre o notch nem um Pocket", selection: $skipKey) {
                ForEach(DragSkipKey.allCases) { Text($0.title).tag($0) }
            }
            Picker("Ao arrastar uma imagem para fora, oferecer também", selection: $dragFormat) {
                ForEach(DragFormat.allCases) { Text($0.title).tag($0) }
            }
            LabeledContent("Apps em que o arrasto não abre nada") {
                Button("Adicionar app…") { addIgnoredApp() }
            }
            ForEach(ignoredApps, id: \.self) { id in
                LabeledContent(appName(id)) {
                    Button("Remover") { setIgnored(ignoredApps.filter { $0 != id }) }
                }
            }
        }
        Section("Tamanho") {
            TunableSlider("Largura do Tray", .trayWidth, preview: .area(.tray)) { "\(Int($0.rounded())) células" }
            Text("A largura do Tray não depende dos widgets do Nook. Com o menu de áreas \"No notch\", ele não fica mais estreito do que o menu pede.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Converter") {
            Picker("Qualidade", selection: $quality) {
                ForEach(FileConverter.Quality.allCases) { Text($0.title).tag($0) }
            }
            Text("Imagens, PDF, documentos (DOCX, DOC, RTF, ODT, TXT), áudio e vídeo, tudo no próprio Mac. Média e Pequena reduzem imagens e vídeos; assim dá para converter um arquivo para o mesmo formato só para diminuir. WebP e GIF usam o cwebp e o ffmpeg, se já estiverem instalados.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Pocket") {
            Toggle("Sacudir o que estou arrastando abre um Pocket", isOn: $pocket)
            Toggle("Aparecer assim que começo a arrastar", isOn: $instant).disabled(!pocket)
            Picker("Sensibilidade da sacudida", selection: $sensitivity) {
                ForEach(ShakeSensitivity.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(!pocket || instant)
            Toggle("Atalho \(ShortcutAction.pocket.label) para abrir, esconder e trazer de volta", isOn: $shortcut)
            Toggle("Minimizar sozinho depois de 8 segundos sem o mouse", isOn: $autoHide)
                .onChange(of: autoHide) { _, _ in PocketController.shared.autoHideChanged() }
            Toggle("Permitir vários Pockets ao mesmo tempo", isOn: $multiple)
            Toggle("Restaurar os Pockets ao abrir o Beiral", isOn: $restore)
            Toggle("Copiar para o Tray o que entrar num Pocket", isOn: $sync)
            LabeledContent("\(pockets.minimized.count) Pocket(s) minimizado(s)") {
                Button("Mostrar") { PocketController.shared.showAll() }.disabled(pockets.minimized.isEmpty)
                Button("Fechar todos", role: .destructive) { pockets.closeAll() }.disabled(pockets.filled.isEmpty)
            }
            Text("O Pocket não move nada: guarda o caminho dos arquivos para você soltá-los depois. Fechar o Pocket deixa os originais onde estão.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Entradas") {
            Toggle("⌘C duas vezes seguidas guarda na Bandeja", isOn: $doubleCopy)
            Toggle("No atalho da Bandeja (\(ShortcutAction.tray.label)): toque duplo guarda o que foi copiado; segurar restaura o último removido",
                   isOn: $gestures)
            Toggle("“Beiral” no menu PDF das janelas de impressão", isOn: Binding(
                get: { pdfState == .installed },
                set: { on in
                    do { if on { try PDFService().install() } else { try PDFService().remove() }; pdfError = nil }
                    catch { pdfError = error.localizedDescription }
                    pdfState = PDFService().state
                }))
            if let pdfError { Text(pdfError).font(.callout).foregroundStyle(.orange) }
            Text("Também dá para usar Compartilhar > Beiral, “Abrir com > Beiral” no Finder, o menu Serviços (“Adicionar à Bandeja do Beiral”) e o botão + da Bandeja (colar ou importar do iPhone ou iPad). Para o Beiral aparecer no Compartilhar, ligue-o uma vez em Ajustes do Sistema > Geral > Itens de Início e Extensões > Compartilhamento.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Teclado na Bandeja") {
            Text("Depois de clicar num item: Espaço mostra a visualização rápida, ↩ abre, ⌘C copia, ⌘V cola para dentro, ⌘A seleciona tudo, Delete manda para a Lixeira, ⌘Z restaura, as setas andam (com ⇧, somam) e Esc limpa a seleção.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Baixar vídeo de link copiado") {
            Toggle("Oferecer o download ao copiar o link de um vídeo", isOn: $video)
            if VideoDownloader.ytdlp == nil {
                Label("O yt-dlp não está instalado neste Mac; sem ele a oferta não aparece.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
            Picker("Qualidade", selection: $videoQuality) {
                ForEach(VideoQuality.available(ffmpeg: VideoTrimmer.ffmpeg != nil)) { Text($0.title).tag($0) }
            }
            LabeledContent("Salvar em") {
                HStack {
                    Text(videoFolder.isEmpty ? "Downloads" : (videoFolder as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle).help(videoFolder.isEmpty ? VideoFolder.downloads.path : videoFolder)
                    Button("Escolher…") { VideoFolder.choose() }
                    if !videoFolder.isEmpty { Button("Usar Downloads") { videoFolder = "" } }
                }
            }
            if !videoFolder.isEmpty, VideoFolder.current().path != videoFolder {
                Label("A pasta escolhida não está disponível; os vídeos vão para Downloads.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
            Toggle("Abrir o editor de corte quando o download terminar", isOn: $autoTrim)
            LabeledContent("\(videos.available.count) vídeo(s) no histórico") {
                Button("Abrir Vídeos…") { AppWindowController.showVideos() }
            }
            Text("Funciona com YouTube, Vimeo, TikTok, Instagram, X, Facebook, Reddit e outros. O vídeo é salvo em MP4; na qualidade Automática, na maior resolução que o Mac reproduz sem converter (em geral 1080p). Usa o yt-dlp e o ffmpeg já instalados; o Beiral não instala nada. O corte cria um arquivo novo e não altera o original.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct MessageSettings: View {
    @AppStorage(Pref.messages) private var enabled = true
    @AppStorage(Pref.laMessages) private var activity = true
    @AppStorage(Pref.messagesHideText) private var hideText = false
    @AppStorage(Pref.messageStyle) private var style = MessageStyle.card.rawValue
    @AppStorage(Pref.messageSeconds) private var seconds = 10
    @AppStorage(Pref.messageQuiet) private var quiet = true
    @AppStorage(Pref.closedStyle) private var closedStyle = ClosedStyle.compact.rawValue
    @ObservedObject private var store = MessagesStore.shared
    @ObservedObject private var contacts = ContactNames.shared

    var body: some View {
        Section("Mensagens") {
            Toggle("Mostrar mensagens no notch", isOn: $enabled)
            Toggle("Avisar no notch fechado quando chegar uma mensagem", isOn: $activity).disabled(!enabled)
            if enabled { ActivitiesOffNotice(what: "nenhum aviso de mensagem aparece") }
            Picker("Como avisar", selection: $style) {
                ForEach(MessageStyle.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented).disabled(!enabled || !activity)
            Picker("Mostrar por", selection: $seconds) {
                ForEach(MessageStyle.durations, id: \.self) { Text("\($0) s").tag($0) }
            }
            .pickerStyle(.segmented).disabled(!enabled || !activity)
            Toggle("Esconder o texto no aviso", isOn: $hideText).disabled(!enabled || !activity)
            Toggle("Não avisar com o app Mensagens na frente", isOn: $quiet).disabled(!enabled || !activity)
            ActivityPreview(activity: ActivityPreview.message(hidden: hideText, style: MessageStyle(rawValue: style) ?? .card),
                            style: ClosedStyle(rawValue: closedStyle) ?? .compact)
                .opacity(enabled && activity ? 1 : 0.4)
            Text("Passe o mouse no aviso para ele esperar. Feche no X ou deslizando para os lados. Conversas com \u{201C}Ocultar Alertas\u{201D} no app Mensagens não avisam. Esconder o texto é útil ao compartilhar a tela.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("Banner do macOS") {
                Button("Abrir Notificações") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
                }
            }
            Text("O aviso do próprio macOS aparece junto; se quiser só o do notch, desligue os banners das Mensagens ali.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Lê o banco local do app Mensagens (iMessage, SMS e RCS), somente leitura, e envia pelo próprio app Mensagens. O Beiral não manda nada para servidor nenhum. As notas de voz e as cópias dos anexos ficam em Imagens/Beiral e são apagadas depois de um dia. Desligar para de ler e limpa a área na hora.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Permissões") {
            LabeledContent("Acesso total ao disco") {
                HStack {
                    Text(!enabled ? "Desligado" : store.access == .ok ? "Concedido" : store.access == .denied ? "Necessário" : "Verificando")
                        .foregroundStyle(store.access == .ok ? .green : .secondary)
                    Button("Abrir Ajustes do Sistema") { MessagesStore.openFullDiskAccess() }
                    Button("Verificar") { store.retryAccess() }
                }
            }
            LabeledContent("Contatos (nomes no lugar de números)") {
                HStack {
                    Text(contacts.isAuthorized ? "Concedido" : "Não concedido").foregroundStyle(contacts.isAuthorized ? .green : .secondary)
                    if !contacts.isAuthorized { Button("Conceder") { contacts.request() } }
                }
            }
            .onAppear { contacts.refreshStatus() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in contacts.refreshStatus() }
            Text("O Acesso total ao disco é exigido pelo macOS para ler ~/Library/Messages. Adicione o Beiral em Privacidade e Segurança > Acesso total ao disco e reabra o app se a área continuar pedindo. Na primeira resposta, o macOS também pede permissão para o Beiral controlar o app Mensagens.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct AgentSettings: View {
    @AppStorage(Pref.agents) private var enabled = true
    @AppStorage(Pref.agentApprovals) private var approvals = true
    @AppStorage(Pref.agentCopilotApprovals) private var copilotApprovals = false
    @AppStorage(Pref.agentReplyWindow) private var replyWindow = 0
    @AppStorage(Pref.laAgents) private var activity = true
    @AppStorage(Pref.agentSound) private var sound = false
    @AppStorage(Pref.agentPrivacy) private var privacy = false
    @AppStorage(Pref.agentShowSpeed) private var showSpeed = true
    @AppStorage(Pref.agentShowTokens) private var showTokens = true
    @AppStorage(Pref.agentShowDuration) private var showDuration = true
    @AppStorage(Pref.agentShowModel) private var showModel = true
    @AppStorage(Pref.agentPrimary) private var primary = AgentKind.claude.rawValue
    @AppStorage(Pref.agentLimitRing) private var limitRing = false
    @AppStorage(Pref.agentDoneSeconds) private var doneSeconds = DoneCardTime.short.rawValue
    @State private var statusline = false
    @State private var installed: [AgentKind: Bool] = [:]
    @State private var outdated: [AgentKind: Bool] = [:]
    @State private var error: String?
    @ObservedObject private var store = AgentStore.shared

    var body: some View {
        Section("Agentes de IA") {
            Toggle("Acompanhar agentes no notch", isOn: $enabled)
            Toggle("Mostrar o agente trabalhando no notch fechado", isOn: $activity).disabled(!enabled)
            if enabled { ActivitiesOffNotice(what: "no notch fechado só aparecem os pedidos de aprovação") }
            Toggle("Anel do limite restante em volta do indicador", isOn: $limitRing).disabled(!enabled || !activity)
            Toggle("Tocar um som quando um agente precisar de você ou terminar", isOn: $sound).disabled(!enabled)
            Toggle("Aprovar pedidos, perguntas e planos no notch", isOn: $approvals).disabled(!enabled)
            Toggle("Modo privacidade: ocultar prompts e comandos", isOn: $privacy).disabled(!enabled)
            Toggle("Incluir os pedidos do Copilot CLI", isOn: $copilotApprovals).disabled(!enabled || !approvals)
            Text("Vale para o Claude Code e o Codex. O Copilot fica à parte porque ele consulta o notch antes de toda ferramenta que não é leitura, mesmo as que você já liberou. Cursor, Antigravity e Grok não têm um hook de pedido de permissão: deles o notch só acompanha.")
                .font(.callout).foregroundStyle(.secondary)
            Picker("Cartão de conclusão fica aberto", selection: $doneSeconds) {
                ForEach(DoneCardTime.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .disabled(!enabled)
            Picker("Esperar sua resposta quando o agente termina", selection: $replyWindow) {
                Text("Não esperar").tag(0)
                Text("30 segundos").tag(30)
                Text("1 minuto").tag(60)
                Text("5 minutos").tag(300)
            }
            .disabled(!enabled)
            Text("Durante a espera, a sessão concluída ganha um campo na área Agentes e o que você escrever volta para o agente. Enquanto isso, o terminal dele mostra o hook rodando (Esc encerra).")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("O que cada sessão mostra") {
            Toggle("Velocidade (tokens por segundo)", isOn: $showSpeed)
            Toggle("Tokens e custo estimado", isOn: $showTokens)
            Toggle("Duração", isOn: $showDuration)
            Toggle("Modelo", isOn: $showModel)
            Picker("Agente principal", selection: $primary) {
                ForEach(AgentKind.withUsage) { Text($0.title).tag($0.rawValue) }
            }
            Text("O principal vem primeiro em Uso, Limites, Visão geral e no widget Uso de IA. O anel do notch fechado mostra o limite mais apertado do agente que está trabalhando; para o Claude Code ele precisa da barra de status abaixo.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .disabled(!enabled)
        AgentStyleSettings().disabled(!enabled)
        Section("Limites do Claude") {
            LabeledContent("Barra de status do Claude Code") {
                HStack {
                    Text(statusline ? "Instalada" : "Não instalada").foregroundStyle(statusline ? .green : .secondary)
                    if statusline {
                        Button("Remover") { run { try HookInstaller.uninstallStatusline(); AgentUsage.shared.refreshClaudeLimits() } }
                    } else {
                        Button("Instalar") { run { try HookInstaller.installStatusline() } }
                    }
                }
            }
            Text("O Claude Code só informa os limites de 5 horas e de 7 dias à barra de status dele (planos Pro e Max). Instalar põe em ~/.claude/settings.json um script que guarda essa leitura no Beiral e chama a barra que você já tinha; Remover a devolve. Nenhuma senha ou credencial é lida, e nada sai do Mac. Os limites do Codex vêm dos registros dele, sem instalar nada.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Agentes e hooks") {
            ForEach(AgentKind.allCases) { k in
                AgentHookRow(kind: k, installed: installed[k] == true, outdated: outdated[k] == true, enabled: enabled) { run($0) }
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            LabeledContent("Receptor") {
                Text(store.isServing ? "Ouvindo" : "Parado").foregroundStyle(store.isServing ? .green : .secondary)
            }
            Text("Instalar adiciona hooks ao arquivo do agente: ~/.claude/settings.json, ~/.codex/hooks.json, ~/.cursor/hooks.json, ~/.copilot/hooks/meunotch.json, ~/.gemini/config/hooks.json ou ~/.grok/hooks/meunotch.json (o que já existe é preservado, com uma cópia do original ao lado, de sufixo .meunotch-backup). Os hooks chamam um script que só repassa o evento ao Beiral e não faz nada se ele estiver fechado. Sessões já abertas precisam ser reiniciadas. “Desatualizado” quer dizer que faltam os avisos de interrupção, subagentes e tarefas: clique em Atualizar. No Codex, confirme o hook novo em /hooks no primeiro uso.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        statusline = HookInstaller.statuslineInstalled()
        for k in AgentKind.allCases {
            installed[k] = HookInstaller.isInstalled(k)
            outdated[k] = HookInstaller.isOutdated(k)
        }
    }

    private func run(_ action: () throws -> Void) {
        do { try action(); error = nil } catch { self.error = "Não foi possível alterar o arquivo: \(error.localizedDescription)" }
        refresh()
    }
}

/// Os estilos das animações, cada um com a prévia.
private struct AgentStyleSettings: View {
    @AppStorage(Pref.agentThinkingIcon) private var icon = ThinkingIcon.orbits.rawValue
    @AppStorage(Pref.agentTaskEffect) private var effect = TaskEffect.dots.rawValue
    @AppStorage(Pref.agentChartParticles) private var particles = false

    var body: some View {
        Section("Animações") {
            LabeledContent("Ícone de pensamento") {
                HStack(spacing: 8) {
                    ForEach(ThinkingIcon.allCases) { style in
                        card(style.title, selected: icon == style.rawValue) { icon = style.rawValue } preview: {
                            ThinkingIndicator(color: .green, size: 22, lineWidth: 2.5, style: style)
                        }
                    }
                }
            }
            LabeledContent("Efeito de tarefa") {
                HStack(spacing: 8) {
                    ForEach(TaskEffect.allCases) { style in
                        card(style.title, selected: effect == style.rawValue) { effect = style.rawValue } preview: {
                            TaskEffectBar(color: .green, style: style).frame(width: 74)
                        }
                    }
                }
            }
            Toggle("Partículas no gráfico de uso", isOn: $particles)
            Text("O ícone aparece enquanto um agente trabalha e o efeito, na sessão dele. As partículas desenham os gráficos de linha e de área quando a página Uso abre. Com “Reduzir movimento”, tudo fica parado.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func card(_ title: String, selected: Bool, _ pick: @escaping () -> Void,
                      @ViewBuilder preview: () -> some View) -> some View {
        Button(action: pick) {
            VStack(spacing: 4) {
                preview().frame(width: 92, height: 34).background(.black, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(title).font(.caption)
            }
            .padding(4)
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(selected ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Um agente: acompanhar (liga/desliga) e os hooks dele.
private struct AgentHookRow: View {
    let kind: AgentKind
    let installed: Bool
    let outdated: Bool
    let enabled: Bool
    let run: (() throws -> Void) -> Void
    @AppStorage private var follow: Bool

    init(kind: AgentKind, installed: Bool, outdated: Bool, enabled: Bool, run: @escaping (() throws -> Void) -> Void) {
        self.kind = kind
        self.installed = installed
        self.outdated = outdated
        self.enabled = enabled
        self.run = run
        _follow = AppStorage(wrappedValue: true, Preferences.agentKey(kind))
    }

    var body: some View {
        LabeledContent {
            HStack {
                Text(installed ? (outdated ? "Desatualizado" : "Instalado") : "Não instalado")
                    .foregroundStyle(installed ? (outdated ? .orange : .green) : .secondary)
                if outdated { Button("Atualizar") { run { try HookInstaller.install(kind) } } }
                if installed {
                    Button("Remover") { run { try HookInstaller.uninstall(kind) } }
                } else {
                    Button("Instalar") { run { try HookInstaller.install(kind) } }
                }
            }
        } label: {
            Toggle(kind.title, isOn: $follow).disabled(!enabled)
        }
    }
}

private struct WidgetSettings: View {
    @AppStorage(Pref.widgetsRevision) private var revision = 0
    @AppStorage(Pref.pomoFocus) private var focus = 25
    @AppStorage(Pref.pomoShort) private var short = 5
    @AppStorage(Pref.pomoLong) private var long = 15
    @AppStorage(Pref.pomoAutoStart) private var autoStart = false
    @AppStorage(Pref.pomoFocusSound) private var focusSound = AmbientSound.off.rawValue
    @AppStorage(Pref.pomoBreakSound) private var breakSound = AmbientSound.off.rawValue
    @AppStorage(Pref.ambientVolume) private var ambientVolume = 0.5
    @AppStorage(Pref.timerSound) private var alarm = AlarmSound.bell.rawValue
    @AppStorage(Pref.terminalTheme) private var theme = "dark"
    @AppStorage(Pref.terminalFont) private var font = ""
    @AppStorage(Pref.terminalFontSize) private var fontSize = 11
    @State private var fonts: [String] = []

    @ObservedObject private var nook = NookStore.shared

    var body: some View {
        Section("Fileira do Nook") {
            let items = nook.visible
            ForEach(Array(items.enumerated()), id: \.element) { index, item in
                HStack {
                    Label(item.title, systemImage: item.symbol)
                    Text("\(item.cells) células").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button { nook.move(item, to: index - 1) } label: { Image(systemName: "arrow.up") }
                        .disabled(index == 0).help("Mais à esquerda")
                    Button { nook.move(item, to: index + 1) } label: { Image(systemName: "arrow.down") }
                        .disabled(index == items.count - 1).help("Mais à direita")
                    Button { nook.remove(item) } label: { Image(systemName: "minus.circle") }.help("Tirar do Nook")
                }
                .buttonStyle(.borderless)
            }
            HStack {
                Menu("Adicionar ao Nook") {
                    ForEach(nook.missing) { item in Button(item.title) { nook.add(item); revision += 1 } }
                }
                .disabled(nook.missing.isEmpty)
                .fixedSize()
                Spacer()
                Button("Restaurar padrão") { nook.restoreDefaults(); revision += 1 }
            }
            Toggle("Mostrar divisões entre widgets", isOn: $nook.dividers)
            Text("O primeiro da lista fica à esquerda. No notch, clique com o botão direito e escolha Editar espaço de trabalho para arrastar os widgets. O notch aberto cresce com a fileira, até a largura da tela; o que não couber rola de lado.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Widgets ligados") {
            ForEach(WidgetKind.allCases) { k in
                Toggle(isOn: Binding(
                    get: { UserDefaults.standard.bool(forKey: k.prefKey) },
                    set: {
                        UserDefaults.standard.set($0, forKey: k.prefKey); revision += 1
                        // A fileira, logo acima, mostra só os ligados.
                        nook.modulesChanged()
                        if k == .prompter && !$0 { PrompterWindowController.shared.close() }
                        if k == .weather && !$0 { WeatherService.shared.forget() }
                    })) {
                    Label(k.title, systemImage: k.symbol)
                }
            }
            LabeledContent("Desligar o widget Clipboard não para o histórico") {
                Button("Área de transferência…") { SettingsWindowController.shared.show(page: .clipboard) }
            }
            Text("Widget desligado some do Nook e da área Widgets. Os ligados que não estão na fileira (Terminal e Prompter, sempre) ficam na área Widgets.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Pomodoro") {
            Stepper("Foco: \(focus) min", value: $focus, in: 1...120)
            Stepper("Pausa curta: \(short) min", value: $short, in: 1...60)
            Stepper("Pausa longa: \(long) min", value: $long, in: 1...120)
            Toggle("Começar a próxima fase sozinho", isOn: $autoStart)
            Picker("Som durante a pausa", selection: $breakSound) {
                ForEach(AmbientSound.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Picker("Som durante o foco", selection: $focusSound) {
                ForEach(AmbientSound.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Slider(value: $ambientVolume, in: 0.05...1) { Text("Volume desses sons") }
        }
        .onChange(of: [breakSound, focusSound]) { _, _ in PomodoroService.shared.updateAmbient() }
        .onChange(of: ambientVolume) { _, _ in PomodoroService.shared.updateAmbient() }
        Section("Aviso de fim (timers e Pomodoro)") {
            Picker("Som", selection: $alarm) {
                ForEach(AlarmSound.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .onChange(of: alarm) { _, _ in AlarmSound.current.play() }
            Button("Ouvir") { AlarmSound.current.play() }
        }
        .onChange(of: focus) { _, _ in PomodoroService.shared.refreshDurations(.focus) }
        .onChange(of: short) { _, _ in PomodoroService.shared.refreshDurations(.shortBreak) }
        .onChange(of: long) { _, _ in PomodoroService.shared.refreshDurations(.longBreak) }
        Section("Terminal") {
            Picker("Tema", selection: $theme) {
                ForEach(TerminalTheme.all) { Text($0.name).tag($0.id) }
            }
            Picker("Fonte", selection: $font) {
                Text("Do sistema (SF Mono)").tag("")
                ForEach(fonts, id: \.self) { Text($0).tag($0) }
            }
            Stepper("Tamanho: \(fontSize) pt", value: $fontSize, in: TerminalFont.sizes)
            let preview = TerminalTheme.named(theme)
            Text("~ $ ls -la   Ação 0O 1lI |")
                .font(Font(TerminalFont.font(family: font, size: fontSize)))
                .foregroundStyle(Color(nsColor: NSColor(hex: preview.foreground)))
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: NSColor(hex: preview.background)), in: RoundedRectangle(cornerRadius: 8))
            TerminalOptionSettings()
        }
        .onAppear { if fonts.isEmpty { fonts = TerminalFont.families() } }
        PrompterSettings()
        MirrorSettings()
        PulseSettings()
        ActionSettings()
        WeatherSettings()
        Section("Permissões") {
            Text("O Calendário e os Lembretes pedem a permissão do macOS quando você clica para permitir no widget; o Mirror pede a da Câmera na primeira vez que você liga o espelho.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
