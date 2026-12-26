import AppKit
import AVFoundation
import Combine
import SwiftUI

/// A gravação de tela: barra de opções, contagem, peças na tela, o estado no notch, a entrega e a recuperação.
/// Portado do Printou.
@MainActor
final class RecordingController: ObservableObject {
    static let shared = RecordingController()
    nonisolated static let activityID = "recording"

    enum Phase: Equatable { case idle, preparing, starting, recording, paused, saving }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var cameraOn = false
    private(set) var asGIF = false

    /// Há o que parar.
    var isActive: Bool { phase == .recording || phase == .paused }

    private var session: RecordingSession?
    private var target: RecordingTarget?
    private var cocoaRect = CGRect.zero
    private var timer: Timer?
    private var ticks = 0
    private var diskWarned = false
    private var awake: NSObjectProtocol?

    private var prepPanel: RecordingPrepPanel?
    private var border: AreaBorderWindow?
    private var overlay: InputOverlayWindow?
    private var camera: CameraWindow?
    private var studio: StudioEventRecorder?
    private var hidIcons = false
    /// Pediram para sair enquanto a gravação ainda começava.
    private var quitRequested = false
    /// Quem estava na frente quando a barra de opções abriu.
    private var previousApp: NSRunningApplication?

    private var d: UserDefaults { .standard }

    // MARK: Começo

    /// O pedido de gravar: para a que está em andamento, ou fecha a barra de opções aberta, ou escolhe a área.
    func toggle(gif: Bool) {
        switch phase {
        case .recording, .paused: stop()
        case .preparing: closePrep()
        case .idle: CaptureCoordinator.shared.selectForRecording(gif: gif)
        case .starting, .saving: break
        }
    }

    /// Depois de escolher a área: a barra de opções ou direto a contagem.
    func prepare(screen: NSScreen, rect: CGRect?, gif: Bool, returnTo: NSRunningApplication?) {
        guard phase == .idle else { return }
        previousApp = returnTo
        let area = rect.map { screen.cocoaRect(fromTopLeft: $0) } ?? screen.frame
        phase = .preparing
        if rect != nil { showBorder(area) }
        guard d.bool(forKey: Pref.recordPrepBar) else {
            Task { await start(screen: screen, rect: rect, gif: gif) }
            return
        }
        let panel = RecordingPrepPanel(screen: screen, area: area, preferGIF: gif,
                                       start: { [weak self] gif in Task { await self?.start(screen: screen, rect: rect, gif: gif) } },
                                       cancel: { [weak self] in self?.closePrep() })
        prepPanel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func closePrep() {
        guard phase == .preparing else { return }
        hidePrep()
        hideBorder()
        phase = .idle
        previousApp?.activate()
        previousApp = nil
    }

    private func hidePrep() {
        prepPanel?.orderOut(nil)
        prepPanel?.contentView = nil
        prepPanel = nil
    }

    private func start(screen: NSScreen, rect: CGRect?, gif: Bool) async {
        guard phase == .preparing else { return }
        phase = .starting
        quitRequested = false
        hidePrep()
        previousApp?.activate()
        previousApp = nil
        asGIF = gif
        var options = RecordingOptions.current(gif: gif, d)
        let root = RecordingFolder.root
        if let free = [DiskSpace.available(at: root), DiskSpace.available(at: CaptureFolders.save(d))].compactMap({ $0 }).min(),
           free < DiskSpace.minimumToStart {
            return abandon("Pouco espaço no disco (\(DiskSpace.text(free)) livres). Libere espaço para gravar.")
        }
        let fake = CaptureSource.isFake
        if options.microphone, !fake, !(await AVCaptureDevice.requestAccess(for: .audio)) {
            options.microphone = false
            CaptureNotice.error("Sem acesso ao microfone: gravando sem ele.")
        }

        let area = rect ?? CGRect(origin: .zero, size: screen.frame.size)
        target = RecordingTarget(screen: screen, rect: rect)
        cocoaRect = screen.cocoaRect(fromTopLeft: area)
        showOverlay(screen: screen, area: area, fake: fake)
        if d.bool(forKey: Pref.recordCamera) { await openCamera() }
        hidIcons = await DesktopIcons.shared.hideForCapture(d)
        // Cada espera acima pode ter levado um pedido de permissão: se pediram para sair, não começa.
        guard !quitRequested else { return abandon(nil) }
        if d.bool(forKey: Pref.recordCountdown) {
            guard await CaptureCountdown.run(seconds: 3), !quitRequested else { return abandon(nil) }
        }
        // A cobertura dos ícones é refeita ao trocar de Espaço ou de monitor: o vídeo acompanha as janelas novas.
        DesktopIcons.shared.onChange = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                await self.session?.include(self.includedWindows())
            }
        }

        let scale = screen.backingScaleFactor
        do {
            let folder = try RecordingFolder.create(.init(asGIF: gif, scale: Double(scale)), in: root)
            let session = RecordingSession(folder: folder) { [unowned self] url in
                if fake { return FakeRecorder(url: url, area: area.size, fps: options.fps) }
                return ScreenRecorder(url: url, target: RecordingTarget(screen: screen, rect: rect), options: options,
                                      include: includedWindows())
            }
            session.onFailure = { [weak self] error in
                CaptureNotice.error("A gravação parou: \(error.localizedDescription)")
                self?.stop()
            }
            self.session = session
            try await session.start()
            // O GIF não passa pelo editor de vídeo: não anota nada para ele.
            if !gif, d.bool(forKey: Pref.recordStudio) {
                studio = StudioEventRecorder(area: cocoaRect) { [weak session] in
                    session?.phase == .recording ? session?.elapsed : nil
                }
                studio?.start(monitors: !fake)
            }
        } catch {
            session?.folder.removeIfEmpty()
            session = nil
            return abandon("Não consegui começar a gravar: \(error.localizedDescription)")
        }
        phase = .recording
        elapsed = 0
        ticks = 0
        diskWarned = false
        awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled],
                                                      reason: "Gravação de tela")
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        post()
    }

    /// Desistiu ou falhou antes de gravar.
    private func abandon(_ message: String?) {
        closeOverlays()
        phase = .idle
        if let message { CaptureNotice.error(message) }
    }

    // MARK: Durante

    private func tick() {
        guard let session, isActive else { return }
        elapsed = session.elapsed
        post()
        ticks += 1
        if ticks % 10 == 0 { checkDisk() } // a cada cinco segundos
    }

    private func checkDisk() {
        guard phase == .recording, let free = DiskSpace.available(at: RecordingFolder.root) else { return }
        switch DiskSpace.level(free) {
        case .critical:
            CaptureNotice.error("Disco quase cheio (\(DiskSpace.text(free))). Gravação parada e salva.")
            stop()
        case .low where !diskWarned:
            diskWarned = true
            CaptureNotice.error("Pouco espaço no disco: \(DiskSpace.text(free)) livres.")
        default: break
        }
    }

    func togglePause() {
        guard let session, isActive else { return }
        let pausing = phase == .recording
        phase = pausing ? .paused : .recording
        post()
        Task {
            do {
                if pausing {
                    try await session.pause()
                    if self.session === session, let studio { session.folder.save(studio.events) }
                } else {
                    try await session.resume()
                }
            } catch {
                if self.session === session, isActive { phase = .paused }
                CaptureNotice.error("Não consegui retomar: \(error.localizedDescription)")
            }
            guard self.session === session, isActive else { return }
            elapsed = session.elapsed
            post()
        }
    }

    func restart() {
        guard let session, isActive else { return }
        phase = .recording
        // Zera antes: se o gravador não voltar, o que foi para a Lixeira não pode deixar eventos.
        studio?.reset()
        session.folder.removeEvents()
        Task {
            do {
                try await session.restart()
                guard self.session === session, isActive else { return }
                studio?.reset()
                elapsed = 0
                CaptureNotice.info("Gravação reiniciada. O que havia foi para a Lixeira.")
            } catch {
                if self.session === session, isActive { phase = .paused }
                CaptureNotice.error("Não consegui reiniciar: \(error.localizedDescription)")
            }
            post()
        }
    }

    func toggleCamera() {
        guard isActive else { return }
        Task {
            if let camera {
                camera.shutdown()
                self.camera = nil
                cameraOn = false
            } else {
                await openCamera()
            }
            await session?.include(includedWindows())
        }
    }

    /// A pasta que está sendo juntada e entregue.
    private var delivering: URL?
    private var recovering = false

    // MARK: Fim

    func stop() {
        Task { await finish() }
    }

    /// Para, junta os trechos e entrega. Chamada de novo enquanto salva, não faz nada.
    private func finish() async {
        guard let session, isActive else { return }
        phase = .saving
        timer?.invalidate()
        timer = nil
        post()
        await session.stop()
        if let studio { session.folder.save(studio.events) }
        closeOverlays()
        endAwake()
        self.session = nil
        delivering = session.folder.url
        await deliver(session.folder)
        delivering = nil
        LiveActivityService.shared.remove(Self.activityID)
        elapsed = 0
        phase = .idle
    }

    /// Antes de sair: o que está sendo gravado é salvo.
    func finishBeforeQuit() async {
        closePrep()
        quitRequested = true
        CaptureCountdown.cancel()
        // Sem sessão ainda não há nada gravado: não espera um pedido de permissão que pode estar na tela.
        while phase == .starting, session != nil { try? await Task.sleep(for: .milliseconds(100)) }
        await finish()
        while phase == .saving { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private func deliver(_ folder: RecordingFolder) async {
        let name = Self.baseName(pattern: d.string(forKey: Pref.captureNamePattern), date: folder.manifest.started,
                                 app: "Mac")
        let events = folder.events
        let result = await RecordingAssembly.assemble(folder, name: name, into: CaptureFolders.save(d))
        folder.removeIfEmpty()
        // Só num vídeo inteiro: com um trecho de fora, os tempos não batem mais.
        if let events, result.problem == nil, result.files.count == 1, !folder.manifest.asGIF {
            StudioEventStore.save(events, for: result.files[0])
        }
        if let problem = result.problem { CaptureNotice.error(problem) }
        guard !result.files.isEmpty else {
            if result.problem == nil { CaptureNotice.error("A gravação não gerou arquivo.") }
            return
        }
        for file in result.files {
            await CaptureCoordinator.shared.deliverVideo(file, scale: CGFloat(folder.manifest.scale),
                                                         asGIF: folder.manifest.asGIF)
        }
    }

    /// O padrão de nome das capturas, trocando "Captura" por "Gravação" quando é o de fábrica.
    nonisolated static func baseName(pattern: String?, date: Date, app: String) -> String {
        let pattern = pattern ?? CaptureOutput.defaultPattern
        return CaptureOutput.baseName(pattern: pattern == CaptureOutput.defaultPattern ? "Gravação {data} às {hora}" : pattern,
                                      date: date, app: app)
    }

    // MARK: Recuperação

    /// Na abertura: gravações que não terminaram (o app caiu, faltou energia).
    func offerRecovery() async {
        // Uma pergunta de cada vez: religar o módulo no meio não repete a entrega dos mesmos trechos.
        guard !recovering else { return }
        recovering = true
        defer { recovering = false }
        for folder in RecordingFolder.pending(in: RecordingFolder.root, excluding: session?.folder.url)
        where folder.url.standardizedFileURL != delivering?.standardizedFileURL {
            var seconds = 0.0
            var broken: [URL] = []
            var playable = 0
            for segment in folder.segments {
                if await RecordingAssembly.isPlayable(segment) {
                    playable += 1
                    seconds += await RecordingAssembly.duration(segment)
                } else {
                    broken.append(segment)
                }
            }
            guard playable > 0 else {
                // Nada abre: vai para a Lixeira, sem perguntar, mas avisando.
                Self.trash(folder.url)
                if !broken.isEmpty { CaptureNotice.error("Gravação interrompida sem recuperação: foi para a Lixeira.") }
                continue
            }
            let alert = NSAlert()
            alert.messageText = "Há uma gravação interrompida"
            let when = folder.manifest.started.formatted(date: .abbreviated, time: .shortened)
            var info = "Começou em \(when). Dá para recuperar \(Self.clock(seconds))."
            if !broken.isEmpty { info += " O último trecho ficou incompleto e vai para a Lixeira." }
            alert.informativeText = info
            alert.addButton(withTitle: "Recuperar")
            alert.addButton(withTitle: "Descartar")
            alert.addButton(withTitle: "Depois")
            NSApp.activate(ignoringOtherApps: true)
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                broken.forEach(Self.trash)
                await deliver(folder)
            case .alertSecondButtonReturn: Self.trash(folder.url)
            default: break // continua guardada: pergunta de novo na próxima abertura
            }
        }
    }

    private static func trash(_ url: URL) { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }

    // MARK: Notch

    nonisolated static func clock(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }

    nonisolated static func activity(phase: Phase, elapsed: TimeInterval, gif: Bool) -> LiveActivity {
        let paused = phase == .paused, saving = phase == .saving
        let title = saving ? (gif ? "Criando o GIF" : "Salvando") : paused ? "Pausada" : gif ? "Gravando GIF" : "Gravando"
        return LiveActivity(id: activityID, kind: .recording,
                            symbol: saving ? "hourglass" : paused ? "pause.circle.fill" : "record.circle.fill",
                            tint: saving ? .white : paused ? .orange : .red, title: title,
                            detail: saving ? "…" : clock(elapsed), priority: 100)
    }

    private func post() {
        LiveActivityService.shared.post(Self.activity(phase: phase, elapsed: elapsed, gif: asGIF))
    }

    // MARK: Peças na tela

    private func showBorder(_ rect: CGRect) {
        border = AreaBorderWindow(cocoaRect: rect)
        border?.orderFrontRegardless()
    }

    private func hideBorder() {
        border?.orderOut(nil)
        border = nil
    }

    private func showOverlay(screen: NSScreen, area: CGRect, fake: Bool) {
        let clicks = d.bool(forKey: Pref.recordClicks)
        let keys = KeystrokeMode(rawValue: d.string(forKey: Pref.recordKeys) ?? "") ?? .off
        guard clicks || keys != .off else { return }
        let overlay = InputOverlayWindow(screen: screen, area: area)
        overlay.orderFrontRegardless()
        if !overlay.startListening(clicks: clicks, keys: fake ? .off : keys) {
            CaptureNotice.error("Para mostrar as teclas, ligue o Beiral em Privacidade e Segurança > Monitoramento de Entrada.")
        }
        self.overlay = overlay
    }

    private func openCamera() async {
        let fake = CaptureSource.isFake
        if !fake, !(await AVCaptureDevice.requestAccess(for: .video)) {
            CaptureNotice.error("Sem acesso à câmera: ligue o Beiral em Privacidade e Segurança > Câmera.")
            return
        }
        // A permissão pode ter demorado: a gravação acabou, ou outro pedido já abriu a câmera.
        guard camera == nil, phase == .starting || isActive else { return }
        guard let camera = CameraWindow(near: cocoaRect, deviceID: d.string(forKey: Pref.recordCameraID) ?? "", fake: fake) else {
            CaptureNotice.error("Não achei uma câmera.")
            return
        }
        camera.orderFrontRegardless()
        self.camera = camera
        cameraOn = true
    }

    /// Cliques, teclas, câmera e a cobertura dos ícones da mesa saem no vídeo; o resto do Beiral, não.
    private func includedWindows() -> Set<CGWindowID> {
        let windows: [NSWindow] = [overlay, camera].compactMap { $0 } + DesktopIcons.shared.windows
        return Set(windows.filter { $0.windowNumber > 0 }.map { CGWindowID($0.windowNumber) })
    }

    private func closeOverlays() {
        studio?.stop()
        studio = nil
        hidePrep()
        hideBorder()
        overlay?.stopListening()
        overlay?.orderOut(nil)
        overlay = nil
        camera?.shutdown()
        camera = nil
        cameraOn = false
        DesktopIcons.shared.onChange = nil
        if hidIcons { DesktopIcons.shared.restoreAfterCapture() }
        hidIcons = false
    }

    private func endAwake() {
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        awake = nil
    }
}

/// Os controles da gravação na área Captura do notch.
struct RecordingControlsRow: View {
    @ObservedObject private var recording = RecordingController.shared

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: recording.phase == .paused ? "pause.circle.fill" : "record.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(recording.phase == .paused ? .orange : .red)
            Text(recording.phase == .saving ? "Salvando…" : RecordingController.clock(recording.elapsed))
                .font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                .fixedSize()
            Spacer(minLength: 8)
            if recording.isActive {
                button(recording.phase == .paused ? "Retomar" : "Pausar",
                       recording.phase == .paused ? "play.fill" : "pause.fill") { recording.togglePause() }
                button("Reiniciar", "arrow.counterclockwise") { recording.restart() }
                button("Câmera", recording.cameraOn ? "video.fill" : "video.slash") { recording.toggleCamera() }
                button("Parar", "stop.fill", tint: .red) { recording.stop() }
            }
        }
        .frame(height: 54)
        .padding(.horizontal, 12)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func button(_ title: String, _ symbol: String, tint: Color = .white.opacity(0.14),
                        _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 10).frame(height: 28)
                .background(tint, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}
