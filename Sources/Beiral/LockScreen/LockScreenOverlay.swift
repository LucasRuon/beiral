import AppKit
import Combine
import SwiftUI

/// Janelas sobre a tela de bloqueio: fundo da capa, cartões, controles nas bordas e o cadeado no notch.
/// Só existem enquanto são mostradas, nunca recebem o teclado (a senha continua no campo do macOS) e somem
/// ao desbloquear, ao apagar a tela ou ao trocar de usuário.
@MainActor
final class LockScreenOverlay {
    static let shared = LockScreenOverlay()

    /// A API privada respondeu: dá para mostrar.
    var isAvailable: Bool { SkyLightSpace.shared != nil }

    private var panels: [NSPanel] = []
    /// As telas de quando as janelas foram criadas.
    private var screenFrames: [CGRect] = []
    private var watchdog: Timer?
    /// O sistema já confirmou o bloqueio atual: a partir daí, deixar de confirmar quer dizer desbloqueado.
    private var confirmed = false
    private var previewEnd: DispatchWorkItem?
    private var screensAsleep = false
    private var sessionInactive = false
    private var observers: [Any] = []
    private var playing: AnyCancellable?
    private let awake = LockAwake()
    private var levels: LockLevels?

    private init() {}

    func start() {
        guard observers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        func on(_ name: Notification.Name, _ center: NotificationCenter, _ run: @escaping @MainActor (LockScreenOverlay) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { run(self) } }
            })
        }
        on(NSWorkspace.screensDidSleepNotification, ws) { $0.screensAsleep = true; $0.update() }
        on(NSWorkspace.screensDidWakeNotification, ws) { $0.screensAsleep = false; $0.update() }
        on(NSWorkspace.sessionDidResignActiveNotification, ws) { $0.sessionInactive = true; $0.update() }
        on(NSWorkspace.sessionDidBecomeActiveNotification, ws) { $0.sessionInactive = false; $0.update() }
        on(NSApplication.didChangeScreenParametersNotification, .default) {
            // O brilho também dispara este aviso: recriar apagaria a barra no meio do arraste.
            if !$0.panels.isEmpty, $0.screenFrames != NSScreen.screens.map(\.frame) { $0.dismiss(); $0.update() }
        }
        playing = NowPlayingService.shared.$isPlaying.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.updateAwake() } }
    }

    nonisolated static func shouldPresent(enabled: Bool, locked: Bool, preview: Bool, asleep: Bool, inactive: Bool) -> Bool {
        !asleep && !inactive && (preview || (enabled && locked))
    }

    /// Mostra por alguns segundos, com a tela desbloqueada, para ver como fica.
    func preview(seconds: TimeInterval = 10) {
        previewEnd?.cancel()
        let end = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.previewEnd = nil
                self?.dismiss()
                self?.update()
            }
        }
        previewEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: end)
        dismiss()   // recria com o aviso de prévia
        update()
    }

    func update() {
        let locked = LockScreenService.shared.isLocked
        // Bloqueou durante a prévia: vale o que está nos Ajustes.
        if locked, previewEnd != nil { previewEnd?.cancel(); previewEnd = nil; dismiss() }
        if !locked { confirmed = false }
        updateAwake()
        if Self.shouldPresent(enabled: Preferences.lockWidgets, locked: locked, preview: previewEnd != nil,
                              asleep: screensAsleep, inactive: sessionInactive) {
            present()
        } else {
            dismiss()
        }
    }

    private func updateAwake() {
        awake.set(Preferences.lockAwake.wants(enabled: Preferences.lockWidgets, locked: LockScreenService.shared.isLocked,
                                              playing: NowPlayingService.shared.isPlaying,
                                              asleep: screensAsleep, inactive: sessionInactive))
    }

    private func present() {
        // Centrada na tela principal: é onde o macOS põe o campo da senha.
        guard panels.isEmpty, let space = SkyLightSpace.shared, let screen = NSScreen.screens.first else { return }
        let d = UserDefaults.standard
        let preview = previewEnd != nil
        screenFrames = NSScreen.screens.map(\.frame)
        let media = NowPlayingService.shared
        let artwork = d.bool(forKey: Pref.lockMusic) && d.bool(forKey: Pref.lockArtwork)

        func show(_ frame: CGRect, clicks: Bool = true, _ view: some View) {
            let p = LockScreenPanel()
            let host = NotchHostingView(rootView: view.environment(\.colorScheme, .dark).environmentObject(media))
            host.sizingOptions = []
            p.contentView = host
            // Só mexe quando é para ignorar: atribuir `false` desligaria o clique que atravessa o transparente.
            if !clicks { p.ignoresMouseEvents = true }
            p.setFrame(frame, display: true)
            panels.append(p)
            p.orderFrontRegardless()
            space.add(p)
        }

        // A ordem é a das camadas: o fundo primeiro.
        if artwork { show(screen.frame, clicks: false, LockBackdrop()) }
        let wide = artwork && d.bool(forKey: Pref.lockLyrics) && Preferences.lockLayout == .coverLyrics
        show(LockLayoutMath.cards(in: screen.frame, position: d.double(forKey: Pref.lockPosition), wide: wide),
             LockScreenView(isPreview: preview, wide: wide, coverSide: LockLayoutMath.cover(screenHeight: screen.frame.height)))

        let levels = LockLevels(
            volumeControl: d.bool(forKey: Pref.lockVolumeControl), volumeIndicator: d.bool(forKey: Pref.lockVolumeIndicator),
            brightnessControl: d.bool(forKey: Pref.lockBrightnessControl), brightnessIndicator: d.bool(forKey: Pref.lockBrightnessIndicator))
        if levels.volumeControl || levels.volumeIndicator {
            show(LockLayoutMath.edge(in: screen.frame, left: false), LockEdgeSlider(levels: levels, kind: .volume))
        }
        if (levels.brightnessControl || levels.brightnessIndicator), DisplayBrightness.isAvailable {
            show(LockLayoutMath.edge(in: screen.frame, left: true), LockEdgeSlider(levels: levels, kind: .brightness))
        }
        levels.start()
        self.levels = levels

        if Preferences.unlockAnimation, let notch = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }),
           let left = notch.auxiliaryTopLeftArea, let right = notch.auxiliaryTopRightArea {
            let height = notch.safeAreaInsets.top
            let width = notch.frame.width - left.width - right.width + 2 * LockNotch.wing
            show(CGRect(x: notch.frame.midX - width / 2, y: notch.frame.maxY - height, width: width, height: height),
                 clicks: false, LockNotch())
        }
        watch()
    }

    private func dismiss() {
        watchdog?.invalidate(); watchdog = nil
        levels?.stop(); levels = nil
        for panel in panels {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        panels = []
    }

    /// Recuo para um aviso de desbloqueio perdido: as janelas ficam acima de tudo, então não podem sobrar na mesa.
    private func watch() {
        guard previewEnd == nil, watchdog == nil else { return }
        // Confirma já: um desbloqueio antes do primeiro disparo não pode passar sem registro.
        if LockScreenService.sessionIsLocked == true { confirmed = true }
        watchdog = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if LockScreenService.sessionIsLocked == true {
                    self.confirmed = true
                } else if self.confirmed {
                    LockScreenService.shared.didUnlock()
                }
            }
        }
        watchdog?.tolerance = 0.5
    }
}

/// Não vira janela ativa nem pega o teclado: um clique nos controles não tira o foco do campo da senha.
private final class LockScreenPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
