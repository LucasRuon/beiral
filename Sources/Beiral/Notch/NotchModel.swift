import AppKit
import SwiftUI
import Combine

enum Workspace: String, CaseIterable, Identifiable {
    case nook, music, calendar, tray, capture, widgets, messages, agents, terminal
    var id: String { rawValue }
    var title: String {
        switch self {
        case .nook: String(localized: "Home")
        case .music: String(localized: "Music")
        case .calendar: String(localized: "Calendar")
        case .tray: String(localized: "Shelf")
        case .capture: String(localized: "Capture")
        case .widgets: String(localized: "Widgets")
        case .messages: String(localized: "Messages")
        case .agents: String(localized: "Agents")
        case .terminal: String(localized: "Terminal")
        }
    }
    var symbol: String {
        switch self {
        case .nook: "house.fill"
        case .music: "play.fill"
        case .calendar: "calendar"
        case .tray: "tray.fill"
        case .capture: "camera.viewfinder"
        case .widgets: "square.grid.2x2.fill"
        case .messages: "message.fill"
        case .agents: "sparkles"
        case .terminal: "terminal.fill"
        }
    }
    /// Música e Calendário vêm ligadas e têm chave própria; o Terminal só é uma área quando você o põe no menu.
    var isAvailable: Bool { isAvailable(.standard) }

    func isAvailable(_ d: UserDefaults) -> Bool {
        switch self {
        case .tray: AppModule.tray.isOn(d)
        case .messages: AppModule.messages.isOn(d)
        case .agents: AppModule.agents.isOn(d)
        case .music: d.object(forKey: Pref.musicArea) as? Bool ?? true
        case .calendar: d.object(forKey: Pref.calendarArea) as? Bool ?? true
        case .terminal: TerminalMenu.isOn(d)
        case .capture: AppModule.capture.isOn(d) && d.object(forKey: Pref.captureArea) as? Bool ?? true
        case .nook, .widgets: true
        }
    }

    /// Áreas com largura em células; `nil` usa a largura geral. O player sozinho ocupa o mesmo que o Tray de fábrica.
    var widthCells: Double? {
        switch self {
        case .tray: Tunable.trayWidth.value()
        case .music: Tunable.trayWidth.standard
        default: nil
        }
    }
}

/// Lembra a área em que o usuário estava antes de o app abrir outra sozinho.
struct WorkspaceHome {
    private var detour: (shown: Workspace, home: Workspace)?

    /// O app vai mostrar `ws` por conta própria.
    mutating func leave(_ current: Workspace, to ws: Workspace) -> Workspace {
        if current != ws { detour = (ws, current) }   // já está nela: mantém o desvio anterior, se houver
        return ws
    }

    /// Área da próxima abertura normal. Se o usuário trocou de área nesse meio-tempo, vale a escolha dele.
    mutating func back(from current: Workspace) -> Workspace {
        defer { detour = nil }
        if let d = detour, d.shown == current { return d.home }
        return current
    }
}

extension EnvironmentValues {
    /// O notch em que a atividade está desenhada (`nil` nas prévias).
    @Entry var notchModel: NotchModel?
}

/// Estado de um notch (um por tela).
@MainActor
final class NotchModel: ObservableObject {
    enum State { case closed, open }

    /// Muda sem recriar o notch quando a tela só trocou de lugar na mesa.
    var geometry: NotchGeometry
    /// Preso aberto (⌘L ou "bloquear enquanto digito"): nem o mouse fora nem um clique fora fecham.
    @Published var isLocked = false
    /// O mouse está numa aba do notch fechado (ou no cartão que ela abriu).
    @Published var hoverZone: ClosedZone?
    @Published private(set) var state: State = .closed
    @Published var workspace: Workspace = .nook {
        willSet { if newValue != workspace && isOpen { onAreaWillChange?() } }
        didSet { if workspace != .nook { finishEditing() } }
    }
    /// A largura muda com a área: a janela anota onde o notch estava para não fechar sob o mouse.
    var onAreaWillChange: (() -> Void)?
    /// Largura medida do menu de áreas quando ele fica no cabeçalho ("No notch").
    @Published var headerMenuWidth: CGFloat = 0
    /// Modo de edição do Nook: a tela escurece com a galeria e o notch fica aberto até o ✕, um clique fora ou Esc.
    @Published var isEditingNook = false {
        didSet { if !isEditingNook { nookDrag = nil } }
    }
    @Published var nookDrag: NookDrag?
    /// A fileira como aparece agora, contando o widget que está sendo arrastado.
    var nookRow: [NookItem] { NookLayout.preview(NookStore.shared.visible, drag: nookDrag) }
    /// ✕ ou clique no fundo: sai da edição e fecha o notch, como no original.
    var onExitEditing: (() -> Void)?
    /// O notch encolhe ao terminar de editar e o botão usado pode ficar fora dele: a janela decide se segura.
    var onEditFinished: (() -> Void)?
    /// Entrou na edição: a janela pega o teclado, senão o Esc iria para o app da frente.
    var onEditStarted: (() -> Void)?
    /// Cadeado e menu: quem prende e solta é a janela.
    var onToggleLock: (() -> Void)?

    /// Fim da edição (✕, Esc, clique fora ou troca de área).
    func finishEditing() {
        guard isEditingNook else { return }
        isEditingNook = false
        onEditFinished?()
    }
    private var home = WorkspaceHome()
    @Published var hoveringClosed = false

    /// Aberto pelos Ajustes para mostrar um tamanho enquanto você o muda: acompanha o controle sem a mola lenta de abrir.
    @Published var isPreviewing = false
    /// Os lados do notch fechado estão sendo ajustados: sem nada para mostrar neles, entra um exemplo.
    @Published var closedSample = false
    var showsSample: Bool { closedSample && !isOpen && !showsHUD && closedActivity == nil && !showsClosedMusic }

    /// Há um app em tela cheia nesta tela e o notch deve sair da frente: só aparece o que o usuário liberou.
    @Published var isFullscreen = false

    private var cancellables = Set<AnyCancellable>()

    init(geometry: NotchGeometry) {
        self.geometry = geometry
        // Republica quando a música muda, porque a largura do notch fechado depende dela.
        NowPlayingService.shared.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        HUDService.shared.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        LiveActivityService.shared.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        ClosedMusicService.shared.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // A largura do notch aberto depende do que está na fileira.
        NookStore.shared.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    /// O HUD (volume, brilho, Caps Lock) ocupa o notch fechado por alguns instantes.
    var showsHUD: Bool { !isOpen && hudVisible }
    /// Com o notch aberto o HUD vira uma cápsula no cabeçalho.
    var showsHeaderHUD: Bool { isOpen && hudVisible }
    private var hudVisible: Bool { HUDService.shared.isShowing && allows(.hud) }

    func allows(_ item: FullscreenItem) -> Bool { !isFullscreen || item.isOn() }

    /// Não há nada a mostrar por cima do app em tela cheia: a janela inteira some.
    var isHidden: Bool { isFullscreen && !isOpen && !showsHUD && closedActivity == nil && !showsClosedMusic }

    var isOpen: Bool { state == .open }

    /// Mostra a música no notch fechado (capa à esquerda, barras à direita).
    var showsClosedMusic: Bool {
        UserDefaults.standard.bool(forKey: Pref.musicInClosedNotch)
            && allows(.music)
            && NowPlayingService.shared.track != nil && ClosedMusicService.shared.present
    }

    /// Cartão sob o notch fechado: a música que acabou de mudar, ou o resumo do que está sob o mouse.
    enum Peek: Equatable {
        case song(title: String, artist: String)
        case activity(LiveActivity)
    }

    var peek: Peek? {
        guard !isOpen, !showsHUD else { return nil }
        let hovering = hoverZone == .leading || hoverZone == .card
        if let a = closedActivity {
            // A gravação já mostra tudo na faixa: o resumo só tiraria espaço da tela gravada.
            guard Preferences.hoverPeek, a.kind != .recording, !ActivityLayout.isCard(a, style: Preferences.closedStyle) else { return nil }
            return hovering || hoverZone == .trailing ? .activity(a) : nil
        }
        guard showsClosedMusic, let t = NowPlayingService.shared.track,
              hovering || ClosedMusicService.shared.changed else { return nil }
        return .song(title: t.title, artist: t.artist)
    }

    /// Atividade que ocupa o notch fechado (some com o HUD ou com o notch aberto).
    var closedActivity: LiveActivity? { showsHUD || isOpen ? nil : activities.first }

    /// Atividades desta tela, da mais importante para a menos.
    private var activities: [LiveActivity] {
        var all = LiveActivityService.shared.visible
        // Sem a segunda bolha, o atalho do Tray (que fica para sempre) esconderia a música.
        if !Preferences.secondBubble && showsClosedMusic { all.removeAll { $0.kind == .trayFiles } }
        return isFullscreen ? all.filter { allows($0.kind.fullscreenItem) } : all
    }

    /// O que está na tela agora: a atividade do notch e a da bolha. O resto da fila não conta.
    var shownActivities: [LiveActivity] {
        guard let first = closedActivity else { return [] }
        let second = hasBubbleRoom ? activities.dropFirst().first : nil
        return [first] + (second.map { [$0] } ?? [])
    }

    /// A música aparece: no próprio notch ou na bolha (e não escondida atrás de atividades).
    var musicInSight: Bool {
        showsClosedMusic && (closedActivity == nil || (hasBubbleRoom && activities.count == 1))
    }

    /// Há atividade no notch e a bolha pode ir ao lado (o cartão de resumo a recolhe só por um instante).
    private var hasBubbleRoom: Bool {
        guard Preferences.secondBubble, let first = closedActivity else { return false }
        return !ActivityLayout.isCard(first, style: Preferences.closedStyle)
    }

    /// Segunda bolha ao lado do notch: outra atividade ou, se não houver, a música.
    var bubble: SecondBubble.Content? {
        // Um cartão maior engole a bolha: ela volta quando o cartão fecha.
        guard Preferences.secondBubble, peek == nil, let first = closedActivity,
              !ActivityLayout.isCard(first, style: Preferences.closedStyle) else { return nil }
        if let a = activities.dropFirst().first { return .activity(a) }
        if showsClosedMusic { return .music(NowPlayingService.shared.artwork) }
        return nil
    }

    /// Identifica o conteúdo da bolha para recriá-la (e animar de novo) quando ele troca.
    var bubbleKey: String {
        switch bubble {
        case .activity(let a): "a-\(a.id)"
        case .music: "music"
        case nil: ""
        }
    }

    /// Retângulo da bolha em coordenadas de tela, para a área quente do mouse.
    var bubbleRect: NSRect? {
        guard bubble != nil else { return nil }
        let d = ActivityLayout.bubbleDiameter(notch: geometry.notchSize)
        let f = geometry.screen.frame, k = geometry.scale
        let x = f.midX + (closedSize.width / 2 + ActivityLayout.bubbleGap) * k
        return NSRect(x: x, y: f.maxY - (geometry.topGap + d + 2) * k, width: d * k, height: (d + 2) * k)
    }

    var closedSize: CGSize {
        let s = stripSize
        guard peek != nil else { return s }
        return CGSize(width: max(s.width, ActivityLayout.peekWidth), height: s.height + ActivityLayout.peekHeight)
    }

    /// A faixa na altura da câmera (o notch fechado sem o cartão de baixo).
    var stripSize: CGSize {
        let n = geometry.notchSize
        if showsHUD { return HUDLayout.size(notch: n, style: Preferences.hudStyle, labels: Preferences.hudLabels) }
        if let a = closedActivity { return ActivityLayout.size(notch: n, activity: a, style: Preferences.closedStyle) }
        guard showsClosedMusic || showsSample else { return geometry.idleSize }
        if Preferences.closedStyle == .inline { return CGSize(width: n.width + 2 * ActivityLayout.inlineWing, height: n.height) }
        // Uma "aba" de cada lado com a altura do notch.
        return CGSize(width: n.width + 2 * (n.height + 12 + ActivityLayout.compactExtra), height: n.height)
    }

    var openSize: CGSize { CGSize(width: openWidth(for: workspace), height: openHeight(for: workspace)) }

    /// O que o Calendário precisa mostrar (0 sem eventos): a área dele cresce com isso.
    @Published var calendarContentHeight: CGFloat = 0 {
        // Encolher com o mouse embaixo não pode fechar o notch: vale a mesma folga da troca de área.
        willSet { if newValue < calendarContentHeight && isOpen && workspace == .calendar { onAreaWillChange?() } }
    }

    /// Quanto as perguntas de um agente passam da altura padrão: a área cresce isso, até o limite.
    @Published var agentsOverflow: CGFloat = 0 {
        willSet { if newValue < agentsOverflow && isOpen && workspace == .agents { onAreaWillChange?() } }
    }

    static func agentsHeight(overflow: CGFloat, limit: CGFloat) -> CGFloat {
        let base = NotchGeometry.openHeight
        return min(base + overflow.rounded(.up), max(base, min(440, limit)))
    }

    func openHeight(for ws: Workspace) -> CGFloat {
        if ws == .agents { return Self.agentsHeight(overflow: agentsOverflow, limit: geometry.maxOpenHeight) }
        guard ws == .calendar else { return NotchGeometry.openHeight }
        return CalendarLayout.areaHeight(content: calendarContentHeight,
                                         header: max(geometry.notchSize.height, 30),
                                         margin: Tunable.contentMargin.value(),
                                         base: NotchGeometry.openHeight, limit: geometry.maxOpenHeight)
    }

    /// Cada área tem a sua largura: o Nook acompanha a fileira, Tray e Música têm a sua em células e as outras usam a geral.
    func openWidth(for ws: Workspace) -> CGFloat {
        let inHeader = Preferences.showWorkspaceMenu && !Preferences.menuStyle.floats
        // À direita, o cadeado e o HUD pedem lugar enquanto aparecem (a engrenagem sozinha sempre cabe).
        var trailing: CGFloat = isLocked || showsHeaderHUD ? 28 : 0
        if isLocked { trailing += 36 }
        if showsHeaderHUD { trailing += HeaderHUD.width + 8 }
        let floor = NookLayout.headerFloor(side: max(inHeader ? headerMenuWidth : 0, trailing), notch: geometry.notchSize.width)
        let general = CGFloat(Tunable.openWidth.value())
        if ws == .nook {
            return NookLayout.notchWidth(for: nookRow, limit: geometry.maxOpenWidth,
                                         minimum: general, chosen: Tunable.nookWidth.chosen().map { CGFloat($0) }, headerFloor: floor)
        }
        return NookLayout.areaWidth(cells: ws.widthCells, general: general,
                                    headerFloor: floor, limit: geometry.maxOpenWidth)
    }

    /// Nada no notch fechado de uma tela sem recorte: desenha a alça (ou nada) no lugar do notch.
    var isIdleHandle: Bool {
        !isOpen && !geometry.hasNotch && Preferences.emptyNotch != .full && !showsHUD && closedActivity == nil
            && !showsClosedMusic && !showsSample && peek == nil
    }

    var showsFloatingMenu: Bool { isOpen && Preferences.showWorkspaceMenu && Preferences.menuStyle.floats }
    /// Largura medida do menu flutuante, para a área quente não engolir cliques ao lado dele.
    var floatingMenuWidth: CGFloat = 0

    /// O notch aberto e, se houver, o menu logo abaixo (coordenadas de tela). `margin` afrouxa a borda.
    func openContains(_ p: NSPoint, margin: CGSize = .zero) -> Bool {
        let body = geometry.rect(for: openSize)
        if body.insetBy(dx: -margin.width, dy: -margin.height).contains(p) { return true }
        guard showsFloatingMenu else { return false }
        let w = floatingMenuWidth * geometry.scale, h = MenuStyle.floatingHeight * geometry.scale
        return NSRect(x: body.midX - w / 2, y: body.minY - h, width: w, height: h)
            .insetBy(dx: -margin.width, dy: -margin.height).contains(p)
    }

    var currentSize: CGSize { isOpen ? openSize : closedSize }

    static var openAnimation: Animation {
        .spring(response: 0.42 * Preferences.animationSpeed.factor, dampingFraction: 0.78)
    }
    static var closeAnimation: Animation {
        .spring(response: 0.38 * Preferences.animationSpeed.factor, dampingFraction: 0.95)
    }

    /// `preferred`: falso quando quem abre já escolheu a área (atalho), para a área de partida não mexer em nada.
    func open(preferred: Bool = true) {
        guard state != .open else { return }
        let back = home.back(from: workspace)
        let wanted = preferred ? Preferences.clipboardStart(inRow: NookStore.shared.visible.contains(.clipboard))
            ?? Preferences.openWorkspace ?? back : back
        let ws = wanted.isAvailable ? wanted : .nook
        if ws != workspace { workspace = ws }
        present()
    }

    /// Botão direito no notch: abre o Nook já editando.
    func editNook() {
        guard !isFullscreen else { return }
        withAnimation(Self.openAnimation) {
            open(showing: .nook)
            isEditingNook = true
        }
        onEditStarted?()
    }

    /// "Responder" no cartão: abre na conversa, com o teclado no campo.
    func reply(to chat: Int64) {
        // Em tela cheia o cartão só aparece se você liberou: o clique vale como o do corpo dele.
        let store = MessagesStore.shared
        if chat >= 0 { store.select(chat); store.replyRequest = chat }
        LiveActivityService.shared.remove("message")
        _ = home.back(from: workspace)
        workspace = .messages
        present()
        onReply?()
    }

    /// A janela pega o teclado e segura o notch aberto enquanto você escreve.
    var onReply: (() -> Void)?

    /// Abre a partir do que o notch fechado mostra: mensagem nova abre direto na conversa dela,
    /// e um agente (trabalhando, pronto ou esperando você) abre na área Agentes. `onBubble`: vale o que está na segunda bolha.
    func openFromClosed(onBubble: Bool = false) {
        var source = closedActivity
        if onBubble { if case .activity(let a) = bubble { source = a } else { source = nil } }
        var target: Workspace?
        if let a = source, a.kind == .message, let id = a.target.flatMap(Int64.init) {
            MessagesStore.shared.select(id)
            target = .messages
        } else if source?.kind == .conversion {
            target = .tray
        } else if source?.kind == .agent || source?.kind == .agentApproval {
            target = .agents
        } else if source?.kind == .event || source?.kind == .eventNow {
            // Onde o Calendário estiver: na fileira do Nook, na área própria ou na área Widgets.
            if NookStore.shared.visible.contains(.calendar) {
                target = .nook
            } else if Workspace.calendar.isAvailable {
                target = .calendar
            } else if UserDefaults.standard.bool(forKey: WidgetKind.calendar.prefKey) {
                UserDefaults.standard.set(WidgetKind.calendar.rawValue, forKey: Pref.widgetSelected)
                target = .widgets
            }
        }
        // O que o aviso pede vale mais que a área preferida.
        guard let target, state != .open else { return open() }
        _ = home.back(from: workspace)
        workspace = target
        present()
    }

    private func present() {
        guard state != .open else { return }
        if Preferences.hapticOnOpen {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        withAnimation(Self.openAnimation) { state = .open }
    }

    /// Abre numa área escolhida pelo app (arrasto, link de vídeo), ou troca para ela se já estiver aberto: a próxima abertura normal volta para a de antes.
    func open(showing ws: Workspace) {
        let from = state == .closed ? home.back(from: workspace) : workspace
        workspace = home.leave(from, to: ws)
        present()
    }

    func close() {
        guard state != .closed else { return }
        isEditingNook = false
        isLocked = false
        withAnimation(Self.closeAnimation) { state = .closed }
    }

    func toggle() { isOpen ? close() : open() }
}
