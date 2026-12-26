import SwiftUI

/// Uma Live Activity: algo em andamento (ou que acabou de acontecer) que o notch fechado mostra.
struct LiveActivity: Identifiable, Equatable {
    enum Kind: String, CaseIterable {
        case battery, bluetooth, download, videoDownload, timer, timerDone, event, eventNow, agent, agentApproval, message, unlock, update, conversion, trayFiles, capture, recording
        /// Preferência que liga/desliga a fonte (nil = sempre aparece).
        var prefKey: String? {
            switch self {
            case .battery: Pref.laBattery
            case .bluetooth: Pref.laBluetooth
            case .download: Pref.laDownloads
            // Você pediu o vídeo: o andamento aparece mesmo com os downloads dos navegadores desligados.
            case .videoDownload: nil
            case .timer: Pref.laTimer
            // Você iniciou o timer: o fim aparece sempre (antes tocava o som sem mostrar de onde vinha).
            case .timerDone: nil
            case .event, .eventNow: Pref.calendarCountdown
            case .agent: Pref.laAgents
            // O cartão de aprovação segue só "Aprovar pelo notch": sem ele o hook ficaria esperando um cartão invisível.
            case .agentApproval: Pref.agentApprovals
            case .message: Pref.laMessages
            case .unlock: Pref.unlockAnimation
            case .update: Pref.updateCheck
            // Você pediu a conversão: aparece sempre.
            case .conversion: nil
            case .trayFiles: Pref.trayBeside
            // Resposta à captura que você pediu.
            case .capture: nil
            // Gravar sem ver que está gravando não: aparece sempre.
            case .recording: nil
            }
        }

        /// O que decide se ela aparece por cima de um app em tela cheia.
        var fullscreenItem: FullscreenItem {
            switch self {
            case .battery: .battery
            case .bluetooth: .bluetooth
            case .download, .videoDownload: .downloads
            case .timer: .timer
            case .timerDone: .timerDone
            case .event, .eventNow: .calendar
            case .agent: .agents
            case .agentApproval: .approvals
            case .message: .messages
            case .unlock: .unlock
            case .update: .updates
            case .conversion, .capture: .conversion
            case .trayFiles: .trayFiles
            case .recording: .recording
            }
        }

        /// Resposta a algo que você pediu: aparece mesmo com a chave geral das atividades desligada.
        private var ignoresMasterSwitch: Bool {
            self == .agentApproval || self == .timerDone || self == .videoDownload || self == .conversion || self == .trayFiles || self == .capture || self == .recording
        }

        func isAllowed(master: Bool, _ d: UserDefaults = .standard) -> Bool {
            (master || ignoresMasterSwitch) && (prefKey.map(d.bool(forKey:)) ?? true)
        }
    }

    /// Cartão sob o notch fechado, além do texto das laterais.
    enum Card: Equatable {
        /// Download concluído.
        case download(URL, reveal: Bool)
        /// Vídeo baixado de um link: miniatura, Copiar e Mostrar no Finder.
        case video(URL)
        /// Fones que acabaram de conectar (nil = o macOS ainda não informou a bateria).
        case headset(AccessoryBattery.Headset?)
        /// Versão nova: Atualizar, Lembrar, Pular.
        case update(String)
        /// Mensagem nova: foto, texto e Responder (os dados vêm em `notice`).
        case message
        /// Fim de uma conversão ou de um ZIP (o resumo vem em `detail`).
        case converted
    }

    let id: String
    var kind: Kind
    var symbol: String
    var tint: Color = .white
    /// Nome completo (cartão do fim do timer, rolagem).
    var title: String
    /// Texto curto na lateral direita.
    var detail: String
    /// 0...1 desenha um anel de progresso no lugar do ícone solto.
    var progress: Double?
    /// Maior aparece primeiro; o segundo vira a bolha.
    var priority: Int
    /// O que abrir ao clicar/abrir o notch (id da conversa, para mensagens).
    var target: String? = nil
    /// Valor à direita no estilo Inline, onde o título já aparece à esquerda (nil = `detail`).
    var inlineDetail: String? = nil
    /// Tempo que falta, quando dá para estimar (downloads).
    var eta: String? = nil
    var card: Card? = nil
    /// Só nas mensagens.
    var notice: MessageNotice? = nil

    /// Dispensar vale para este assunto neste estado: o timer que acaba volta a aparecer.
    var dismissKey: String { "\(id)|\(kind.rawValue)" }
    /// Um pedido de permissão não se dispensa (o agente fica parado esperando), nem a gravação em andamento.
    var isDismissible: Bool { kind != .agentApproval && kind != .recording }
}

/// Reúne as atividades ativas, expira as passageiras e decide qual ocupa o notch e qual vira bolha.
@MainActor
final class LiveActivityService: ObservableObject {
    static let shared = LiveActivityService()

    private(set) var all: [LiveActivity] = [] { didSet { refreshVisible() } }
    private var order: [String: Int] = [:]
    private var counter = 0
    private var expiry: [String: DispatchWorkItem] = [:]
    private var lifetime: [String: TimeInterval] = [:]
    /// Quem está com o mouse sobre a atividade: enquanto houver alguém, ela não expira.
    private var holders: [String: Set<ObjectIdentifier>] = [:]

    private init() {}

    private var prefsObserver: NSObjectProtocol?
    private var lastMonitorState: [Bool] = []

    /// Liga e desliga cada monitor conforme as preferências (chave geral e a de cada tipo), na hora e sem reabrir o app.
    /// Monitor desligado não faz nada nem pede permissão (Bluetooth e Downloads só pedem quando o tipo está ligado).
    func syncMonitors() {
        let on = Preferences.liveActivitiesEnabled
        let d = UserDefaults.standard
        let state = [on && d.bool(forKey: Pref.laBattery), on && d.bool(forKey: Pref.laBluetooth), on && d.bool(forKey: Pref.laDownloads)]
        guard state != lastMonitorState else { return }
        lastMonitorState = state
        if state[0] { BatteryMonitor.shared.start() } else { BatteryMonitor.shared.stop() }
        if state[1] { BluetoothMonitor.shared.start() } else { BluetoothMonitor.shared.stop() }
        if state[2] { DownloadsMonitor.shared.start() } else { DownloadsMonitor.shared.stop() }
    }

    func start() {
        syncMonitors()
        if prefsObserver == nil {
            prefsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncMonitors(); self?.refreshVisible() }
            }
        }
        if ProcessInfo.processInfo.environment["BEIRAL_DEBUG"] != nil { DebugActivities.install() }
    }

    /// Atividades que passam pelas preferências, da mais importante para a menos.
    /// Guardada pronta: é lida várias vezes a cada movimento do mouse.
    @Published private(set) var visible: [LiveActivity] = []

    private func refreshVisible() {
        let on = Preferences.liveActivitiesEnabled
        let new = Self.arrange(all, order: order) { $0.kind.isAllowed(master: on) && !dismissed.contains($0.dismissKey) }
        if new != visible { visible = new }
    }

    /// Atividades que você mandou embora com um deslize para cima.
    private var dismissed = Set<String>()
    var hasDismissed: Bool { !dismissed.isEmpty }

    /// Manda embora as atividades à vista. O fim do timer é encerrado de vez.
    @discardableResult
    func dismiss(_ shown: [LiveActivity]) -> Bool {
        let gone = shown.filter(\.isDismissible)
        guard !gone.isEmpty else { return false }
        for a in gone where a.kind == .timerDone { ActivityControls.stop(a) }
        for a in gone where a.kind != .timerDone { dismissed.insert(a.dismissKey) }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { refreshVisible() }
        return true
    }

    func restoreDismissed() {
        guard !dismissed.isEmpty else { return }
        dismissed = []
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { refreshVisible() }
    }

    /// Traz de volta uma atividade dispensada, sem mudar o lugar dela na fila.
    func undismiss(_ id: String) {
        let kept = dismissed.filter { !$0.hasPrefix(id + "|") }
        guard kept != dismissed else { return }
        dismissed = kept
        refreshVisible()
    }

    /// Filtra e ordena: maior prioridade primeiro; no empate, a que chegou antes.
    nonisolated static func arrange(_ all: [LiveActivity], order: [String: Int], allowed: (LiveActivity) -> Bool) -> [LiveActivity] {
        all.filter(allowed).sorted { ($0.priority, order[$1.id] ?? 0) > ($1.priority, order[$0.id] ?? 0) }
    }

    /// Publica (ou atualiza) uma atividade. `duration` faz ela sumir sozinha.
    func post(_ a: LiveActivity, duration: TimeInterval? = nil) {
        guard a.kind.prefKey.map(UserDefaults.standard.bool(forKey:)) ?? true else { return }
        // Republicação idêntica (o timer posta 2×/s mas o texto muda 1×/s) não redesenha o notch nem recria a animação.
        if duration == nil, expiry[a.id] == nil, all.first(where: { $0.id == a.id }) == a { return }
        // Uma novidade passageira (outra mensagem da mesma conversa) volta a aparecer mesmo dispensada.
        if duration != nil, dismissed.remove(a.dismissKey) != nil { refreshVisible() }
        if order[a.id] == nil { counter += 1; order[a.id] = counter }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            if let i = all.firstIndex(where: { $0.id == a.id }) { all[i] = a } else { all.append(a) }
        }
        expiry[a.id]?.cancel()
        expiry[a.id] = nil
        lifetime[a.id] = duration
        if let duration, holders[a.id, default: []].isEmpty { expire(a.id, after: duration) }
    }

    private func expire(_ id: String, after seconds: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in self?.remove(id) }
        expiry[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// O mouse entrou ou saiu de uma atividade passageira. Ao sair, ela ainda fica alguns segundos.
    func hold(_ id: String, by owner: AnyObject, _ on: Bool) {
        let who = ObjectIdentifier(owner)
        if on {
            guard lifetime[id] != nil, holders[id, default: []].insert(who).inserted else { return }
            expiry[id]?.cancel(); expiry[id] = nil
        } else {
            guard holders[id]?.remove(who) != nil, holders[id]?.isEmpty == true, let total = lifetime[id] else { return }
            expire(id, after: min(total, 3))
        }
    }

    func remove(_ id: String) {
        expiry[id]?.cancel()
        expiry[id] = nil
        lifetime[id] = nil
        holders[id] = nil
        order[id] = nil
        // Acabou: a próxima com o mesmo nome é outra e aparece.
        dismissed = dismissed.filter { !$0.hasPrefix(id + "|") }
        guard all.contains(where: { $0.id == id }) else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { all.removeAll { $0.id == id } }
    }
}

/// Tamanhos do notch fechado com uma atividade.
enum ActivityLayout {
    static var compactExtra: CGFloat { Tunable.closedCompactExtra.value() }
    static var wing: CGFloat { 96 + compactExtra }
    static let cardExtraHeight: CGFloat = 58
    static let approvalExtraHeight: CGFloat = 84
    static var inlineWing: CGFloat { Tunable.closedInlineSide.value() }
    static let peekHeight: CGFloat = 38
    static let peekWidth: CGFloat = 340
    static let bubbleGap: CGFloat = 8

    /// A atividade abre um cartão embaixo do notch. O de versão nova não cabe no estilo Inline: é sempre cartão.
    static func isCard(_ a: LiveActivity, style: ClosedStyle) -> Bool {
        // Versão nova não cabe no Inline; na mensagem quem manda é o estilo escolhido para ela.
        if case .update = a.card { return true }
        if case .message = a.card { return true }
        return (a.card != nil && style == .compact) || isCard(a.kind, style: style)
    }

    /// Só pelo tipo: pedido de permissão e, no Compacto, fim do timer e reunião.
    static func isCard(_ kind: LiveActivity.Kind, style: ClosedStyle) -> Bool {
        kind == .agentApproval || ((kind == .timerDone || kind == .eventNow) && style == .compact)
    }

    static func size(notch: CGSize, activity: LiveActivity, style: ClosedStyle = .compact) -> CGSize {
        if let card = activity.card, isCard(activity, style: style) {
            switch card {
            case .download: return CGSize(width: max(notch.width + 80, 320), height: notch.height + cardExtraHeight + 8)
            case .video: return CGSize(width: max(notch.width + 180, 400), height: notch.height + cardExtraHeight + 8)
            case .headset: return CGSize(width: max(notch.width + 160, 390), height: notch.height + cardExtraHeight + 8)
            case .update: return CGSize(width: max(notch.width + 140, 380), height: notch.height + cardExtraHeight + 8)
            case .message: return CGSize(width: max(notch.width + 180, 410), height: notch.height + cardExtraHeight + 8)
            case .converted: return CGSize(width: max(notch.width + 140, 380), height: notch.height + cardExtraHeight + 8)
            }
        }
        if activity.kind == .timerDone || activity.kind == .eventNow, style == .compact {
            return CGSize(width: max(notch.width + 60, 300), height: notch.height + cardExtraHeight)
        }
        if activity.kind == .agentApproval {
            return CGSize(width: max(notch.width + 140, 380), height: notch.height + approvalExtraHeight)
        }
        return CGSize(width: notch.width + 2 * (style == .inline ? inlineSide(for: activity.kind) : wing), height: notch.height)
    }

    /// Os que têm botões ou miniaturas não cabem num lado mais estreito que o de fábrica.
    static func inlineSide(for kind: LiveActivity.Kind) -> CGFloat {
        switch kind {
        case .timerDone, .eventNow, .recording, .trayFiles, .download: max(inlineWing, Tunable.closedInlineSide.standard)
        default: inlineWing
        }
    }

    static func bubbleDiameter(notch: CGSize) -> CGFloat { notch.height - 4 }
}

/// Atalhos para disparar atividades sem o evento real (só com BEIRAL_DEBUG=1 no ambiente).
/// `notifyutil -p beiral.debug.<battery|bluetooth|download|timer|timerdone|clear>` (notificação Darwin)
@MainActor
enum DebugActivities {
    private static let names = ["battery", "bluetooth", "download", "timer", "timerdone", "timers2", "timerpause", "pomodoro", "event", "eventnow", "agentinstall", "agentuninstall", "lock", "unlock", "lockscreen", "message", "messagecompact", "fullscreen", "headphones", "hud", "alldisplays", "downloaddone", "headsetcard", "updatecard", "batterylow", "clear", "tour", "news", "update", "menu", "notes", "todos", "droplink", "clipshelf", "tray"]
        + AppModule.allCases.map { "module-\($0.rawValue)" }
        + SettingsPage.allCases.map { "settings-\($0.rawValue)" }
        + ["capture"] + CaptureAction.allCases.map { "capture-\($0.rawValue)" }
        + ["rec-pause", "rec-stop", "rec-restart", "rec-camera"]
    static func install() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        for name in names {
            CFNotificationCenterAddObserver(center, UnsafeRawPointer(bitPattern: 1), { _, _, cfName, _, _ in
                guard let raw = cfName?.rawValue as String? else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { DebugActivities.fire(String(raw.dropFirst("beiral.debug.".count))) } }
            }, "beiral.debug.\(name)" as CFString, nil, .deliverImmediately)
        }
    }
    fileprivate static func fire(_ name: String) {
        let s = LiveActivityService.shared
        switch name {
        case "battery": BatteryMonitor.shared.announce(.pluggedIn, percent: 64)
        case "bluetooth": BluetoothMonitor.shared.announce(name: "AirPods Pro", symbol: "airpodspro")
        case "download": s.post(DownloadsMonitor.activity(name: "ubuntu-26.04-desktop.iso", progress: 0.42, detail: "42%"))
        case "timer": TimerService.shared.start(minutes: 1, name: String(localized: "Test timer"))
        case "timerdone": TimerService.shared.finishFirst()
        case "timers2":
            TimerService.shared.start(minutes: 3, name: String(localized: "Tea"))
            TimerService.shared.startStopwatch(name: String(localized: "Meeting"))
        case "timerpause": if let t = TimerService.shared.timers.first { TimerService.shared.toggle(t.id) }
        case "pomodoro": PomodoroService.shared.toggle()
        case "event": EventCountdownService.shared.debugEvent(in: 70)
        case "eventnow": EventCountdownService.shared.debugEvent(in: -5)
        case "agentinstall": for k in AgentKind.allCases { try? HookInstaller.install(k) }
        case "agentuninstall": for k in AgentKind.allCases { try? HookInstaller.uninstall(k) }
        case "clipshelf": ClipShelfController.shared.toggle()
        // Liga e desliga o módulo, como nos Ajustes.
        case let n where n.hasPrefix("module-"):
            if let module = AppModule(rawValue: String(n.dropFirst("module-".count))) {
                UserDefaults.standard.set(!module.isOn(), forKey: module.prefKey)
            }
        // Abre a Bandeja já com o teclado, como depois de um clique num item.
        case "tray":
            NotificationCenter.default.post(name: .beiralShowTray, object: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { NotchManager.current?.beginTyping() }
        case "capture": WorkspaceHotKeys.shared.onPress?(.capture)
        case let n where n.hasPrefix("capture-"):
            CaptureAction(rawValue: String(n.dropFirst("capture-".count))).map { CaptureCoordinator.shared.perform($0) }
        case "rec-pause": RecordingController.shared.togglePause()
        case "rec-stop": RecordingController.shared.stop()
        case "rec-restart": RecordingController.shared.restart()
        case "rec-camera": RecordingController.shared.toggleCamera()
        case "lock": LockScreenService.shared.didLock()
        case "unlock": LockScreenService.shared.didLock(); LockScreenService.shared.didUnlock()
        case "lockscreen": LockScreenOverlay.shared.preview()
        // Aviso de mentira, sem banco: confere o desenho, o X, o deslize e o Responder.
        case "message", "messagecompact":
            s.post(MessagesStore.activity(title: String(localized: "Sample Ana"), text: String(localized: "Are you coming tonight? Bring the charger."), hidden: false,
                                          style: name == "message" ? .card : .compact,
                                          notice: MessageNotice(chat: -1, handle: "+5500000000000", more: 0)),
                   duration: MessageStyle.duration(UserDefaults.standard.integer(forKey: Pref.messageSeconds)))
        // Lê a bateria de verdade do primeiro fone que o sistema conhece.
        case "headphones":
            if let h = AccessoryBattery.headsets().first { BluetoothMonitor.shared.announce(name: h.name, symbol: "airpods", battery: h) }
        case "downloaddone":
            let url = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent(String(localized: "annual-report.pdf"))
            DownloadsMonitor.shared.announceDone(url)
        case "headsetcard":
            BluetoothMonitor.shared.announce(name: "AirPods Pro", symbol: "airpodspro",
                                             battery: .init(name: "AirPods Pro", left: 84, right: 79, caseLevel: 55), card: true)
        case "updatecard": UpdateChecker.shared.announce("9.9.9", force: true)
        case "batterylow": BatteryMonitor.shared.announce(.low, percent: 18)
        case "hud": HUDService.shared.show(HUDEvent(kind: .volume, value: 0.62))
        case "fullscreen": FullscreenMonitor.shared.forced.toggle()
        case "tour": AppWindowController.showTour()
        // Alterna "todas as telas": mostra que o notch já existente não é recriado.
        case "alldisplays":
            let all = Preferences.displays == .allScreens
            UserDefaults.standard.set((all ? DisplayChoice.notchScreen : .allScreens).rawValue, forKey: Pref.displays)
        case "menu": (NSApp.delegate as? AppDelegate)?.openStatusMenu()
        case "news": AppWindowController.showNews()
        case "notes": AppWindowController.showNotes()
        case "todos": AppWindowController.showTodos()
        // O mesmo caminho de soltar um link na bandeja, sem o arrasto.
        case "droplink": TrayStore.shared.add(providers: [NSItemProvider(object: URL(string: "https://youtu.be/S2N3tsawsjE")! as NSURL)])
        case "update": UpdateChecker.shared.check(manual: true)
        case _ where name.hasPrefix("settings-"):
            if let page = SettingsPage(rawValue: String(name.dropFirst("settings-".count))) { SettingsWindowController.shared.show(page: page) }
        default:
            EventCountdownService.shared.debugClear()
            TimerService.shared.cancelAll()
            PomodoroService.shared.reset()
            for a in s.all { s.remove(a.id) }
        }
    }
}
