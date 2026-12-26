import AppKit

/// Os módulos que ligam e desligam em Ajustes > Módulos. Desligado, um módulo não deixa timer, monitor nem
/// atalho vivo, e nada dele pede permissão.
enum AppModule: String, CaseIterable, Identifiable {
    case tray, clipboard, capture, messages, agents
    var id: String { rawValue }

    /// Mensagens, agentes e a área de transferência usam a chave que já tinham.
    var prefKey: String {
        switch self {
        case .tray: Pref.trayModule
        case .clipboard: Pref.clipboardHistory
        case .capture: Pref.captureModule
        case .messages: Pref.messages
        case .agents: Pref.agents
        }
    }

    func isOn(_ d: UserDefaults = .standard) -> Bool { d.object(forKey: prefKey) as? Bool ?? true }

    var title: String {
        switch self {
        case .tray: String(localized: "Shelf")
        case .clipboard: String(localized: "Clipboard")
        case .capture: String(localized: "Capture and recording")
        case .messages: String(localized: "Messages")
        case .agents: String(localized: "AI Agents")
        }
    }

    var symbol: String {
        switch self {
        case .tray: "tray.fill"
        case .clipboard: "doc.on.clipboard"
        case .capture: "camera.viewfinder"
        case .messages: "message.fill"
        case .agents: "sparkles"
        }
    }

    var summary: String {
        switch self {
        case .tray: String(localized: "Files, text and links kept in the notch, Baskets and video downloads.")
        case .clipboard: String(localized: "History of what you copy, Clipboard panel, direct paste and Stack.")
        case .capture: String(localized: "Captures, scrolling, image and video editor, screen recording and pinned images.")
        case .messages: String(localized: "Messages app conversations and their notices.")
        case .agents: String(localized: "Claude Code, Codex and other agents in the notch.")
        }
    }

    /// O que o macOS vai pedir, e quando. Ligar o módulo não pede nada.
    var permissions: String {
        switch self {
        case .tray: String(localized: "No permission needed.")
        case .clipboard: String(localized: "Accessibility only to paste directly into the app; without it, the item is just copied.")
        case .capture: String(localized: "Screen Recording on the first capture; Microphone and Camera only if you turn them on while recording.")
        case .messages: String(localized: "Full Disk Access to read conversations; Automation on the first reply.")
        case .agents: String(localized: "Nothing until you install the hooks in Settings > Agents.")
        }
    }
}

/// Os apps que o Beiral substitui. Abertos, eles ficam com os atalhos deles; o Beiral nunca os encerra.
enum Rival: String, CaseIterable, Identifiable {
    case prancheta, printou, ledge, entalhe
    var id: String { rawValue }

    var bundleID: String {
        switch self {
        case .prancheta: "com.lucasruon.Prancheta"
        case .printou: "app.printou.Printou"
        case .ledge: "io.github.lucasruon.ledge"
        case .entalhe: "io.github.lucasruon.entalhe.prototipo"
        }
    }

    var name: String {
        switch self {
        case .prancheta: "Prancheta"
        case .printou: "Printou"
        case .ledge: "Ledge"
        case .entalhe: "Entalhe"
        }
    }

    var module: AppModule {
        switch self {
        case .prancheta: .clipboard
        case .printou: .capture
        case .ledge, .entalhe: .tray
        }
    }

    var warning: String {
        switch self {
        case .prancheta: String(localized: "Prancheta is open: both keep what you copy.")
        case .printou: String(localized: "Printou is open: the capture shortcuts stay with it.")
        case .ledge: String(localized: "Ledge is open: when you drag a file, both shelves appear.")
        case .entalhe: String(localized: "Entalhe is open: both occupy the notch.")
        }
    }

    /// Os atalhos de fábrica de cada um (os que você trocou dentro deles o Beiral não lê).
    var shortcuts: Set<KeyShortcut> {
        switch self {
        case .prancheta: [KeyShortcut(code: 9, modifiers: KeyShortcut.shiftCommand),     // ⇧⌘V
                          KeyShortcut(code: 8, modifiers: KeyShortcut.shiftCommand)]     // ⇧⌘C
        case .printou: Set(ShortcutAction.allCases.filter { $0.captureAction != nil }.map(\.standard))
        case .ledge: [KeyShortcut(code: 49, modifiers: KeyShortcut.controlOption)]       // ⌃⌥Espaço
        case .entalhe: []
        }
    }

    /// Os abertos, a partir dos identificadores dos apps em execução.
    static func running(in bundleIDs: Set<String>) -> [Rival] {
        allCases.filter { bundleIDs.contains($0.bundleID) }
    }

    @MainActor static var running: [Rival] {
        allCases.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).isEmpty }
    }

    @MainActor var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }

    /// Se o Beiral deve deixar este atalho sem registrar: com o Printou, todos os de captura; com os outros,
    /// a combinação que eles usam.
    /// `adopted`: as combinações que eram do macOS e passaram para cá; soltá-las deixaria as teclas sem função.
    static func claims(_ keys: KeyShortcut, action: ShortcutAction, running: [Rival], adopted: Set<KeyShortcut> = []) -> Bool {
        running.contains { $0 == .printou && action.captureAction != nil && !adopted.contains(keys) || $0.shortcuts.contains(keys) }
    }
}

/// Aplica o ligar e desligar dos módulos (o que não se resolve sozinho ao ler o ajuste) e avisa dos apps antigos.
@MainActor
final class ModuleService {
    static let shared = ModuleService()

    private var applied: [AppModule: Bool] = [:]
    private var announced: Set<Rival> = []
    private var defaultsObserver: NSObjectProtocol?
    private var appWatcher: NSKeyValueObservation?

    private static var current: [AppModule: Bool] {
        Dictionary(uniqueKeysWithValues: AppModule.allCases.map { ($0, $0.isOn()) })
    }

    func start() {
        guard defaultsObserver == nil else { return }
        TrayDoubleCopy.shared.start()
        applied = Self.current
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
        appWatcher = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.announceRivals() } }
        }
        // Depois de o notch estar na tela.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated {
                self?.announceRivals()
                self?.announceDuplicate()
            }
        }
    }

    private func sync() {
        let now = Self.current
        let changed = AppModule.allCases.filter { now[$0] != applied[$0] }
        guard !changed.isEmpty else { return }
        // Antes de aplicar: o que roda aqui pode gravar ajustes e voltar a este ponto.
        applied = now
        for module in changed { apply(module, on: now[module] == true) }
        TrayDoubleCopy.shared.sync()
        NookStore.shared.modulesChanged()
        for c in NotchManager.current?.controllers ?? [] where !c.model.workspace.isAvailable
            && c.model.workspace != .widgets && c.model.workspace != .terminal {
            c.model.workspace = .nook
        }
        announceRivals()
    }

    private func apply(_ module: AppModule, on: Bool) {
        switch module {
        case .tray:
            PocketController.shared.sync()
            // Baixando, para: o único "Cancelar" mora na área que sai.
            if !on {
                if case .downloading = VideoDownloader.shared.job?.phase { VideoDownloader.shared.cancel() }
                VideoDownloader.shared.dismiss()
            }
        case .capture:
            // De volta, a gravação que ficou pela metade é oferecida.
            if on { Task { await RecordingController.shared.offerRecovery() } }
            else { Self.stopCapture() }
        case .clipboard:
            if !on { ClipShelfController.shared.hide() }
        // Mensagens e agentes já seguem o próprio ajuste.
        case .messages, .agents: break
        }
    }

    /// Para o que estiver em andamento. Os editores abertos e as miniaturas ficam: têm coisas suas.
    private static func stopCapture() {
        _ = CaptureCountdown.cancel()
        ScrollingCaptureSession.current?.cancel()
        AllInOneBar.close()
        SelectionSession.current?.finish(nil)
        // Gravando, salva o que já foi gravado.
        Task { await RecordingController.shared.finishBeforeQuit() }
        PinWindow.closeAll()
        if DesktopIcons.shared.isHidden { DesktopIcons.shared.toggle() }
        AppWindowController.captureHistory.close()
        // Sem o módulo, ⇧⌘3 a 5 ficariam sem dono.
        if SystemShortcuts.isAdopted(), !SystemShortcuts.giveBack() { SystemShortcuts.failed() }
    }

    /// Um aviso no notch, uma vez por abertura, para cada app antigo aberto com o módulo dele ligado.
    /// "A, B, and C" / "A, B e C".
    static func list(_ names: [String], language: AppLanguage = .current) -> String {
        names.formatted(.list(type: .and).locale(language.locale))
    }

    private func announceRivals() {
        let running = Rival.running
        announced.formIntersection(running)
        let new = running.filter { $0.module.isOn() && !announced.contains($0) }
        guard !new.isEmpty else { return }
        announced.formUnion(new)
        Self.notice(new.count == 1 ? new[0].warning
                    : String(localized: "\(Self.list(new.map(\.name))) are open (Settings > Modules)"))
    }

    /// Duas cópias do Beiral dobram tudo (dois notches, dois históricos gravando).
    private func announceDuplicate() {
        guard let id = Bundle.main.bundleIdentifier,
              NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 else { return }
        Self.notice(String(localized: "Another copy of Beiral is open. Close one of them."))
    }

    private static func notice(_ text: String) {
        LiveActivityService.shared.post(LiveActivity(id: "modules", kind: .capture, symbol: "square.stack.3d.up.badge.automatic",
                                                     tint: .orange, title: "Beiral", detail: text, priority: 55), duration: 6)
    }
}
