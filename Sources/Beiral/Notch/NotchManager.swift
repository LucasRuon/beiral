import AppKit
import SwiftUI
import Combine
import SwiftTerm

/// Uma janela de notch por tela escolhida.
@MainActor
final class NotchWindowController {
    let model: NotchModel
    let panel: NotchPanel
    private var openWork: DispatchWorkItem?
    private var closeWork: DispatchWorkItem?

    private var hideWork: DispatchWorkItem?
    private var cancellables = Set<AnyCancellable>()

    private var keyObserver: Any?

    init(screen: NSScreen) {
        let geometry = NotchGeometry(screen: screen)
        model = NotchModel(geometry: geometry)
        panel = NotchPanel(frame: geometry.windowFrame)
        let root = NotchRootView()
            .environmentObject(model)
            .environmentObject(NowPlayingService.shared)
        let host = NotchHostingView(rootView: root)
        host.sizingOptions = []
        // No modo de edição a janela cobre a tela inteira.
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        panel.orderFrontRegardless()
        keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.endTyping() }
        }
        // A janela de escolher arquivo fechou: o mouse está longe e o notch não pode recolher antes do envio.
        MessagesStore.shared.$choosingFile.dropFirst().filter { !$0 }.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.holdAfterFilePanel() }
            .store(in: &cancellables)
        // A mensagem pode surgir sob um mouse parado, sem nenhum evento de movimento.
        LiveActivityService.shared.$visible.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.holdMessageUnderMouse() }
            .store(in: &cancellables)
        panel.isNotchOpen = { [weak self] in self?.model.isOpen == true }
        panel.onKeyDown = { [weak self] e in self?.keyDown(e) ?? false }
        model.onEditStarted = { [weak self] in
            // Depois de o menu de contexto fechar: pedido durante ele, o teclado fica no app da frente e o Esc vai para lá.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                guard let self, self.model.isEditingNook else { return }
                self.panel.makeKeyAndOrderFront(nil)
            }
        }
        model.onExitEditing = { [weak self] in self?.exitEditing() }
        // No ciclo seguinte: redimensionar antes de o valor mudar redesenharia o notch com o antigo.
        model.$isEditingNook.dropFirst().removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] on in self?.editingChanged(on) }
            .store(in: &cancellables)
        model.onReply = { [weak self] in
            guard let self else { return }
            self.panel.makeKey()
            self.typing = true
        }
        // Como na abertura pelo teclado: fica até o mouse passar por ele, um clique fora ou o atalho.
        model.onEditFinished = { [weak self] in
            guard let self, self.model.isOpen else { return }
            // Trocar de área encerra a edição: ali quem segura é a folga, que solta quando o mouse sai.
            self.heldByKeyboard = self.areaGrace == nil && !self.isOverOpenNotch(NSEvent.mouseLocation)
        }
        model.onAreaWillChange = { [weak self] in
            guard let self, self.model.openContains(NSEvent.mouseLocation) else { return }
            let old = self.model.geometry.rect(for: self.model.openSize)
            self.areaGrace = self.areaGrace.map { $0.union(old) } ?? old
        }
        panel.onLockShortcut = { [weak self] in self?.toggleLock() ?? false }
        model.onToggleLock = { [weak self] in _ = self?.toggleLock() }
        // O aviso vem antes da mudança: confere no próximo ciclo, com o valor novo.
        model.objectWillChange.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateVisibility() }
            .store(in: &cancellables)
    }

    /// A janela cresce para a galeria de edição e volta ao tamanho do notch depois que ela some.
    private func editingChanged(_ on: Bool) {
        if on {
            openWork?.cancel(); openWork = nil
            closeWork?.cancel(); closeWork = nil
            panel.setFrame(model.geometry.screen.frame, display: true)
            panel.ignoresMouseEvents = false
        } else {
            // Fechado, a janela deixa o clique passar: quem decide o contrário é o próximo movimento do mouse.
            panel.ignoresMouseEvents = !(model.isOpen && isOverOpenNotch(NSEvent.mouseLocation))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, !self.model.isEditingNook else { return }
                self.panel.setFrame(self.model.geometry.windowFrame, display: true)
            }
        }
    }

    private func exitEditing() {
        guard model.isEditingNook else { return }
        model.isEditingNook = false
        guard !model.isLocked else { return }
        typing = false
        // O mouse parado sobre o notch não o reabre em seguida.
        hoverBlocked = true
        close()
    }

    private func holdAfterFilePanel() {
        guard model.isOpen, model.workspace == .messages else { return }
        closeWork?.cancel(); closeWork = nil
        heldByKeyboard = !isOverOpenNotch(NSEvent.mouseLocation)
        panel.makeKey()
        // Com o cursor ainda sobre o notch a regra do teclado não basta: vale como quem está escrevendo.
        typing = true
        MessagesStore.shared.replyRequest = MessagesStore.shared.selectedChat
    }

    func takeKeyboard() {
        guard model.isOpen else { return }
        panel.makeKey()
    }

    /// Um campo de texto apareceu no notch aberto (renomear): pega o teclado e não fecha enquanto se digita.
    func beginTyping() {
        guard model.isOpen else { return }
        panel.makeKey()
        typing = true
    }

    private func holdMessageUnderMouse() {
        guard shown, !model.isOpen, model.closedActivity?.kind == .message,
              model.geometry.rect(for: model.closedSize).insetBy(dx: -6, dy: 0).contains(NSEvent.mouseLocation) else { return }
        // O clique sem mover o mouse também é do aviso, não do app de baixo.
        panel.ignoresMouseEvents = false
        LiveActivityService.shared.hold("message", by: self, true)
    }

    /// Abre o notch no Tray (link de vídeo copiado, arquivo guardado pelo Pocket).
    /// `held`: foi um pedido seu, com o mouse longe daqui, e fica até o mouse passar por ele ou um clique fora.
    /// Aberto pelo app, fica alguns segundos: sem isso o primeiro movimento do mouse já o fecharia.
    func showTray(held: Bool) {
        // Não abre sobre um app em tela cheia.
        guard !model.isFullscreen, AppModule.tray.isOn() else { return }
        openWork?.cancel(); openWork = nil
        // O mouse já tinha saído: cancelado o fechamento, é o fim da prévia que o recolhe.
        let closing = closeWork != nil
        closeWork?.cancel(); closeWork = nil
        let wasOpen = model.isOpen
        model.open(showing: .tray)
        guard !isOverOpenNotch(NSEvent.mouseLocation) else { return }
        if held {
            previewWork?.cancel(); previewWork = nil
            model.isPreviewing = false
            previewReturn = nil
            heldByKeyboard = true
        } else if !wasOpen || closing || previewWork != nil {
            // Fim já agendado: outra chegada renova o prazo. Controle sendo arrastado não tem fim, e não ganha um.
            model.isPreviewing = true
            schedulePreviewEnd(after: 5)
        }
    }

    // MARK: Tela cheia

    /// A sessão do Terminal é uma só para todas as telas: só encerra quando nenhum outro notch está aberto.
    private func endTerminalIfAsked() {
        guard TerminalSession.exists,
              !NSApp.windows.contains(where: { $0 !== panel && $0.isVisible && ($0 as? NotchPanel)?.isNotchOpen?() == true })
        else { return }
        TerminalSession.shared.notchClosed()
    }

    /// A janela está na tela.
    private(set) var shown = true

    /// Um app entrou ou saiu de tela cheia nesta tela; ao entrar, o notch aberto fecha junto.
    func setFullscreen(_ on: Bool) {
        if on != model.isFullscreen {
            if on {
                openWork?.cancel(); closeWork?.cancel(); openWork = nil; closeWork = nil
                typing = false
                heldByKeyboard = false
                model.close()
                endTerminalIfAsked()
                model.hoveringClosed = false
                setHoverZone(nil)
                panel.ignoresMouseEvents = true
            }
            model.isFullscreen = on
            if on && model.isHidden { hideNow() }
        }
        updateVisibility()
    }

    /// Em tela cheia a janela só existe enquanto há algo liberado para mostrar.
    private func updateVisibility() {
        guard model.isHidden else {
            hideWork?.cancel(); hideWork = nil
            if !shown { shown = true; panel.orderFrontRegardless() }
            return
        }
        guard shown, hideWork == nil else { return }
        // Deixa a atividade recolher antes de tirar a janela.
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hideWork = nil
            if self.model.isHidden { self.hideNow() }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    private func hideNow() {
        hideWork?.cancel(); hideWork = nil
        shown = false
        panel.ignoresMouseEvents = true
        panel.orderOut(nil)
    }

    // MARK: Digitação

    /// Começou a escrever num campo do notch: ele fica aberto mesmo com o mouse fora, até clicar fora,
    /// apertar Esc (menos no Terminal, que usa a tecla) ou passar para outra janela.
    private var typing = false
    /// Aberto pelo teclado com o mouse fora: só o mouse passar por ele, um clique fora ou o atalho devolvem a regra normal.
    private var heldByKeyboard = false
    /// Onde o notch estava, com o mouse dentro, antes de uma área mais estreita: ali ele ainda não fecha.
    private var areaGrace: NSRect?
    var isTyping: Bool { typing && panel.isKeyWindow && panel.textFocus != nil && Preferences.keepOpenTyping }

    /// Depois de fechar ou dispensar com um deslize, o mouse ainda em cima não reabre.
    private var hoverBlocked = false

    // MARK: Bloquear

    /// ⌘L, o menu do botão direito e o cadeado do cabeçalho.
    @discardableResult
    func toggleLock() -> Bool {
        guard shown, model.isLocked || !model.isFullscreen else { return false }
        if model.isLocked {
            model.isLocked = false
            handleMouse(at: NSEvent.mouseLocation, dragging: false)
        } else {
            openWork?.cancel(); openWork = nil
            closeWork?.cancel(); closeWork = nil
            model.open()
            model.isLocked = true
        }
        return true
    }

    // MARK: Gestos

    /// O mouse está onde um deslize vale para este notch.
    func takesSwipe(at p: NSPoint) -> Bool {
        guard shown else { return false }
        let g = model.geometry
        if model.isOpen { return model.openContains(p) }
        let atTop = p.y >= g.screen.frame.maxY - 2 && p.y <= g.screen.frame.maxY
        return g.rect(for: model.closedSize).insetBy(dx: -6, dy: 0).contains(p)
            || (atTop && abs(p.x - g.screen.frame.midX) < g.rect(for: model.closedSize).width / 2)
    }

    func swipe(_ swipe: Swipe, at p: NSPoint) {
        // Sobre um pedido de permissão ou o HUD, nenhum gesto.
        guard model.closedActivity?.kind != .agentApproval, !model.showsHUD else { return }
        let music = ClosedMusicService.shared
        let activities = LiveActivityService.shared
        let context = SwipeAction.Context(isOpen: model.isOpen, vertical: Preferences.gesturesVertical,
                                          horizontal: Preferences.gesturesHorizontal, invert: Preferences.gesturesInvert,
                                          hasDismissed: music.dismissed && music.recent || activities.hasDismissed,
                                          message: model.closedActivity?.kind == .message)
        switch SwipeAction.resolve(swipe, context) {
        case .open:
            openWork?.cancel(); openWork = nil
            hoverBlocked = false
            model.openFromClosed()
        case .close:
            guard !model.isLocked, !model.isEditingNook, !isTyping, !isRecording, !scrollsVertically(at: p) else { return }
            typing = false
            hoverBlocked = true
            close()
        case .dismiss:
            let shown = model.shownActivities
            let showedMusic = model.musicInSight
            if showedMusic { music.dismiss() }
            guard activities.dismiss(shown) || showedMusic else { return }
            openWork?.cancel(); openWork = nil
            hoverBlocked = true
            setHoverZone(nil)
            feedback()
        case .restore:
            if model.isOpen {
                // Só no cabeçalho (onde o mouse chega ao abrir); no conteúdo, para baixo é rolagem.
                guard isOverHeader(p), !model.isLocked, !model.isEditingNook, !isTyping, !isRecording else { return }
                typing = false
                close()
            }
            music.restore()
            activities.restoreDismissed()
            openWork?.cancel(); openWork = nil
            hoverBlocked = true
            feedback()
        case .dismissMessage:
            activities.remove("message")
            openWork?.cancel(); openWork = nil
            hoverBlocked = true
            setHoverZone(nil)
            feedback()
        case .next:
            guard NowPlayingService.shared.track != nil else { return }
            NowPlayingService.shared.next()
            feedback()
        case .previous:
            guard NowPlayingService.shared.track != nil else { return }
            NowPlayingService.shared.previous()
            feedback()
        case nil: break
        }
    }

    private func feedback() {
        guard Preferences.hapticOnOpen else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    private func isOverHeader(_ p: NSPoint) -> Bool {
        p.y >= model.geometry.screen.frame.maxY - model.geometry.screenTopGap
            - max(model.geometry.notchSize.height, 30) * model.geometry.scale
    }

    /// Sobre uma lista que rola (ou o Terminal), o deslize para cima é rolagem, não "fechar".
    private func scrollsVertically(at p: NSPoint) -> Bool {
        guard let content = panel.contentView else { return false }
        // `hitTest` recebe o ponto no sistema da superview; o conteúdo é invertido (flipped) e espelharia o Y.
        let inWindow = panel.convertPoint(fromScreen: p)
        var view = content.hitTest(content.superview?.convert(inWindow, from: nil) ?? inWindow)
        while let v = view {
            if v is TerminalView { return true }
            if let ruler = v as? DurationRulerView, !ruler.horizontalOnly { return true }
            if let s = v as? NSScrollView, let doc = s.documentView, doc.frame.height > s.contentView.bounds.height + 1 { return true }
            view = v.superview
        }
        return false
    }

    private func setHoverZone(_ zone: ClosedZone?) {
        if model.hoverZone != zone { model.hoverZone = zone }
        ClosedMusicService.shared.hold(self, zone != nil)
    }

    private func keyDown(_ e: NSEvent) -> Bool {
        if e.keyCode == 53, model.isEditingNook {
            exitEditing()
            return true
        }
        if panel.textFocus == nil, prompterKey(e) { return true }
        if panel.textFocus == nil, model.isOpen, model.workspace == .tray, AppModule.tray.isOn(), TrayKeyboard.handle(e) { return true }
        guard model.isOpen, let focus = panel.textFocus else { return false }
        if e.keyCode == 53, focus == .field {
            guard !panel.isComposing else { return false }
            typing = false
            close()
        } else {
            typing = true
            closeWork?.cancel(); closeWork = nil
            if Preferences.lockWhileTyping && !model.isLocked { model.isLocked = true }
        }
        return false
    }

    /// ⌘P, ⌘R, ⇧setas e ⌘1-3 com o Prompter lendo no notch.
    private func prompterKey(_ e: NSEvent) -> Bool {
        let p = PrompterService.shared
        guard model.isOpen, model.workspace == .widgets, !p.isEditing,
              // Desligado, a área mostra outro widget, mas a escolha gravada continua sendo o Prompter.
              NookStore.shared.outside.contains(.prompter),
              UserDefaults.standard.string(forKey: Pref.widgetSelected) == WidgetKind.prompter.rawValue,
              let key = PrompterKey.from(keyCode: e.keyCode, characters: e.charactersIgnoringModifiers, flags: e.modifierFlags)
        else { return false }
        p.perform(key, inWindow: false)
        return true
    }

    func isOverOpenNotch(_ p: NSPoint) -> Bool { model.openContains(p) }

    private var demoWork: DispatchWorkItem?
    /// Abre e fecha sozinho, para mostrar a velocidade ou o menu que você acabou de escolher nos Ajustes.
    func demo() {
        guard shown, !model.isFullscreen else { return }
        demoWork?.cancel()
        let wasOpen = model.isOpen && demoWork == nil
        if wasOpen { return }
        close()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.heldByKeyboard = true
            self.model.open()
            let end = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.demoWork = nil
                if !self.isOverOpenNotch(NSEvent.mouseLocation) && !self.model.isLocked && !self.isTyping { self.close() }
            }
            self.demoWork = end
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6 * Preferences.animationSpeed.factor, execute: end)
        }
        demoWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 * Preferences.animationSpeed.factor, execute: work)
    }

    private var previewWork: DispatchWorkItem?
    /// A área de antes da prévia, se foi ela que abriu o notch. Fica até ser restaurada.
    private var previewReturn: Workspace?

    /// Um ajuste de tamanho ou de aparência mudando: mostra o notch de verdade com ele. `held` enquanto o controle
    /// está sendo arrastado; solto, a prévia some sozinha.
    func preview(_ target: NotchPreview, held: Bool) {
        sampleSides(target == .closedSides, held: held)
        guard shown, !model.isFullscreen, !model.isEditingNook, !isTyping, !isRecording else {
            if !held && model.isPreviewing { schedulePreviewEnd(after: 2) }
            return
        }
        previewWork?.cancel(); previewWork = nil
        demoWork?.cancel(); demoWork = nil
        guard let area = target.workspace(current: model.workspace, isOpen: model.isOpen) else { return endPreview() }
        openWork?.cancel(); openWork = nil
        closeWork?.cancel(); closeWork = nil
        if !model.isOpen {
            previewReturn = previewReturn ?? model.workspace
            model.isPreviewing = true
            model.workspace = area
            model.open(preferred: false)
        } else {
            if previewReturn == nil && !model.isPreviewing { previewReturn = model.workspace }
            model.isPreviewing = true
        }
        if model.workspace != area { model.workspace = area }
        guard !held else { return }
        schedulePreviewEnd(after: 2)
    }

    private var sampleWork: DispatchWorkItem?

    /// Antes de qualquer condição da prévia: soltar o controle sempre agenda o fim do exemplo.
    private func sampleSides(_ on: Bool, held: Bool) {
        sampleWork?.cancel(); sampleWork = nil
        if model.closedSample != on { withAnimation(NotchModel.openAnimation) { model.closedSample = on } }
        guard on, !held else { return }
        let work = DispatchWorkItem { [weak self] in withAnimation(NotchModel.openAnimation) { self?.model.closedSample = false } }
        sampleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func schedulePreviewEnd(after seconds: Double) {
        previewWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.endPreview() }
        previewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func endPreview() {
        previewWork?.cancel(); previewWork = nil
        guard model.isPreviewing else { return }
        model.isPreviewing = false
        let back = previewReturn
        // Em uso, preso com ⌘L ou com o mouse em cima: continua aberto, na área em que está.
        guard model.isOpen, !model.isLocked, !isTyping, !isRecording, !heldByKeyboard, !model.isEditingNook,
              !DurationRulerView.isDragging, !isOverOpenNotch(NSEvent.mouseLocation) else { previewReturn = nil; return }
        close()
        // Outra prévia antes da restauração ainda precisa da área de antes, e não desta que está sendo mostrada.
        previewReturn = back
        // Depois de recolher: trocar já mudaria o conteúdo no meio da animação.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, !self.model.isPreviewing else { return }
            self.previewReturn = nil
            if let back, !self.model.isOpen { self.model.workspace = back }
        }
    }

    /// Clique fora do notch ou foco em outra janela: volta a valer a regra do mouse.
    func endTyping() {
        guard typing || heldByKeyboard || areaGrace != nil || model.isEditingNook else { return }
        areaGrace = nil
        model.isEditingNook = false
        typing = false
        heldByKeyboard = false
        handleMouse(at: NSEvent.mouseLocation, dragging: false)
    }

    /// Atalho ⌃⌘número: abre na área pedida; repetido na área já aberta, fecha.
    func toggle(_ workspace: Workspace) {
        guard shown, !model.isFullscreen else { return }
        openWork?.cancel(); openWork = nil
        if model.isOpen && model.workspace == workspace {
            typing = false
            heldByKeyboard = false
            close()
            return
        }
        closeWork?.cancel(); closeWork = nil
        heldByKeyboard = !isOverOpenNotch(NSEvent.mouseLocation)
        model.workspace = workspace
        if !model.isOpen {
            model.open(preferred: false)
            // A abertura normal volta à área de antes de um desvio; aqui vale a que você pediu.
            model.workspace = workspace
        }
    }

    private func close() {
        closeWork?.cancel(); closeWork = nil
        previewWork?.cancel(); previewWork = nil
        previewReturn = nil
        if model.isPreviewing { model.isPreviewing = false }
        heldByKeyboard = false
        areaGrace = nil
        setHoverZone(nil)
        model.close()
        endTerminalIfAsked()
        // Depois de fechar, o painel volta a deixar os cliques passarem.
        panel.ignoresMouseEvents = true
        guard panel.isKeyWindow else { return }
        // Devolve o teclado ao app da frente: um painel fechado não tem onde escrever.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, !self.model.isOpen, self.panel.isKeyWindow else { return }
            self.panel.orderOut(nil)
            if self.shown { self.panel.orderFrontRegardless() }
        }
    }

    func move(to geometry: NotchGeometry) {
        model.geometry = geometry
        let frame = model.isEditingNook ? geometry.screen.frame : geometry.windowFrame
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        model.objectWillChange.send()
    }

    func tearDown() {
        // Tirar a janela nem sempre avisa a tela que estava gravando.
        if model.isOpen { VoiceRecorder.shared.abandon() }
        ClosedMusicService.shared.hold(self, false)
        LiveActivityService.shared.hold("message", by: self, false)
        model.close()
        if let o = keyObserver { NotificationCenter.default.removeObserver(o); keyObserver = nil }
        cancellables.removeAll()
        openWork?.cancel(); closeWork?.cancel(); hideWork?.cancel()
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    /// Chamado a cada movimento do mouse (coordenadas globais).
    func handleMouse(at point: NSPoint, dragging: Bool) {
        guard shown else { return }
        let g = model.geometry
        // A área quente vai até o topo da tela e um pouco para os lados do notch fechado.
        let shapeRect = g.rect(for: model.closedSize).insetBy(dx: -6, dy: 0)
        let closedRect = model.bubbleRect.map { shapeRect.union($0) } ?? shapeRect
        if model.isOpen { setHoverZone(nil) }

        switch model.state {
        case .closed:
            // O limite de cima impede que o mouse numa tela empilhada acima conte como topo desta.
            let atTop = point.y >= g.screen.frame.maxY - 2 && point.y <= g.screen.frame.maxY
            let inside = closedRect.contains(point) || (atTop && abs(point.x - g.screen.frame.midX) < shapeRect.width / 2)
            panel.ignoresMouseEvents = !inside
            if !inside { hoverBlocked = false }
            // Numa aba com música ou atividade, o mouse mostra informação; o recorte, no meio, continua abrindo.
            var zone: ClosedZone?
            // A segunda bolha fica à direita, fora das abas: ali vale o de sempre (abrir), e ela não some do caminho.
            let onBubble = model.bubbleRect?.contains(point) ?? false
            // Timers têm os botões na aba: valem mesmo com o resumo ao passar o mouse desligado.
            let hasControls = model.closedActivity.map { ActivityControls.isRunning($0) != nil || $0.kind == .message || $0.kind == .recording || $0.kind == .trayFiles && Preferences.trayBesideStyle == .thumbnails } ?? false
            // O ícone e o número do Tray se clicam: sem reservar as abas, o hover abriria o notch antes do clique.
            let countsTray = model.closedActivity?.kind == .trayFiles && Preferences.trayBesideStyle == .count
            if inside && !onBubble && !dragging && (Preferences.hoverPeek || hasControls || countsTray) && !model.showsHUD && (model.closedActivity != nil || model.showsClosedMusic)
                && !(model.closedActivity.map { ActivityLayout.isCard($0, style: Preferences.closedStyle) } ?? false) {
                let z = ClosedZone.at(point, midX: g.screen.frame.midX, top: g.screen.frame.maxY - g.screenTopGap,
                                      notch: g.notchSize.width * g.scale, strip: model.stripSize.height * g.scale)
                // Sem o resumo, só a aba dos botões responde; a outra continua abrindo o notch.
                if Preferences.hoverPeek || countsTray ? z != .center : z == .trailing { zone = z }
            }
            setHoverZone(hoverBlocked ? nil : zone)
            // Mouse em cima da mensagem: ela espera você.
            LiveActivityService.shared.hold("message", by: self, inside && model.closedActivity?.kind == .message)
            let hovering = inside && zone == nil
            if model.hoveringClosed != hovering { model.hoveringClosed = hovering }
            // Com um cartão de botões aberto (timer, reunião, pedido) o hover não abre o notch, para dar tempo de clicar em Parar/Repetir.
            let cardShowing = model.closedActivity.map {
                [.timerDone, .eventNow, .agentApproval].contains($0.kind) || ActivityLayout.isCard($0, style: Preferences.closedStyle)
            } ?? false
            // Em tela cheia o topo é do app da frente: o notch só abre com clique na atividade.
            // Arrasto com a tecla de não aparecer, ou de um app ignorado: o notch fica como está.
            if inside && !model.isFullscreen && !TrayShortcut.isDragging && !(dragging && PocketController.dragHasContent && DragRules.suppressesDrag())
                && ((Preferences.openOnHover && !cardShowing && zone == nil && !hoverBlocked) || dragging) {
                scheduleOpen(forDrag: dragging)
            } else {
                openWork?.cancel(); openWork = nil
            }
        case .open:
            LiveActivityService.shared.hold("message", by: self, false)
            // A janela é maior que o notch: na margem transparente o clique é do app de baixo.
            let over = model.openContains(point, margin: CGSize(width: 12, height: 14))
            panel.ignoresMouseEvents = !over && !DurationRulerView.isDragging && !model.isEditingNook
            if over || areaGrace?.contains(point) != true { areaGrace = nil }
            if over {
                closeWork?.cancel(); closeWork = nil
                heldByKeyboard = false
            } else if areaGrace != nil {
                closeWork?.cancel(); closeWork = nil
            } else if !DurationRulerView.isDragging && !isTyping && !isRecording && !heldByKeyboard && !model.isEditingNook && !model.isLocked && !model.isPreviewing {
                scheduleClose()
            }
        }
    }

    private func scheduleOpen(forDrag: Bool) {
        guard openWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.openWork = nil
            // Arrastando arquivos até o notch: abre direto no Tray.
            // Arquivo arrastado vai sempre para o Tray: abrir a conversa o transformaria em anexo para quem escreveu.
            if forDrag, AppModule.tray.isOn(), UserDefaults.standard.bool(forKey: Pref.trayOpenOnDrag), PocketController.dragHasContent {
                self.model.open(showing: .tray)
            } else {
                self.model.openFromClosed(onBubble: self.model.bubbleRect?.contains(NSEvent.mouseLocation) == true)
            }
        }
        openWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Preferences.openDelay, execute: work)
    }

    /// Gravando uma nota de voz aqui: o mouse fora não fecha o notch.
    private var isRecording: Bool {
        model.workspace == .messages && (VoiceRecorder.shared.holdsNotch || MessagesStore.shared.choosingFile)
    }

    private func scheduleClose() {
        guard closeWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.closeWork = nil
            if !DurationRulerView.isDragging && !self.isTyping && !self.isRecording && !self.model.isEditingNook && !self.model.isLocked && !self.model.isPreviewing { self.close() }
        }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Preferences.closeDelay, execute: work)
    }
}

/// Cria e recria os notches quando telas entram ou saem, e repassa o mouse para eles.
@MainActor
final class NotchManager {
    private(set) var controllers: [NotchWindowController] = []
    private var monitors: [Any] = []

    init() {
        WorkspaceHotKeys.shared.onPress = { [weak self] ws in self?.toggle(ws) }
        WorkspaceHotKeys.shared.start()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildIfDisplaysChanged() }
        }
        // Um só abre: o da tela do mouse, ou o primeiro quando ela não tem notch.
        NotificationCenter.default.addObserver(forName: .beiralShowTray, object: nil, queue: .main) { [weak self] note in
            let held = note.userInfo?["held"] as? Bool == true
            MainActor.assumeIsolated { self?.controllerAtMouse?.showTray(held: held) }
        }
        FullscreenMonitor.shared.onChange = { [weak self] in self?.applyFullscreen() }
        FullscreenMonitor.shared.start()
        // Ponto de partida do Pocket: sem isto, o primeiro arrasto depois de abrir o app passaria por "velho".
        PocketController.dragEnded()
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp, .leftMouseDown, .rightMouseDown, .scrollWheel]
        func handle(_ e: NSEvent, inApp: Bool) {
            if e.type == .scrollWheel { scrolled(e); return }
            if e.type == .leftMouseDown || e.type == .rightMouseDown {
                // Um clique daqui sempre começa um arrasto novo (um arrasto do próprio app pode não avisar o fim).
                if inApp { PocketController.dragEnded() }
                PocketController.draggingFromPocket = false
                TrayShortcut.isDragging = false
                DragRules.mouseDown()
                TrayStore.isDraggingOut = false
                // Na edição a janela inteira é do notch: quem trata o clique no fundo é a galeria.
                for c in controllers where !inApp || e.window !== c.panel
                    || (!c.isOverOpenNotch(NSEvent.mouseLocation) && !c.model.isEditingNook) { c.endTyping() }
                return
            }
            // Soltar o botão encerra o arrasto: o que sobra na pasteboard de arrasto passa a ser "velho".
            if e.type == .leftMouseUp {
                let afterDrag = PocketController.dragHasContent
                PocketController.dragEnded()
                TrayShortcut.isDragging = false
                PocketController.shared.mouseReleased(afterDrag: afterDrag)
                return
            }
            mouseMoved(dragging: e.type == .leftMouseDragged)
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { e in
            MainActor.assumeIsolated { handle(e, inApp: false) }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { e in
            MainActor.assumeIsolated { handle(e, inApp: true) }
            return e
        }) { monitors.append(l) }
    }

    private var lastConfig = ""
    private var swipes = SwipeRecognizer()

    private func scrolled(_ e: NSEvent) {
        // Só trackpad e Magic Mouse; a roda comum não faz gesto.
        guard e.hasPreciseScrollingDeltas else { return }
        let p = NSEvent.mouseLocation
        // Fora do notch nem acumula: este monitor vê toda rolagem do Mac.
        guard let c = controllers.first(where: { $0.takesSwipe(at: p) }) else { return }
        if let s = swipes.feed(dx: e.scrollingDeltaX, dy: e.scrollingDeltaY, inverted: e.isDirectionInvertedFromDevice,
                               began: e.phase.contains(.began), ended: e.phase.contains(.ended) || e.phase.contains(.cancelled),
                               momentum: !e.momentumPhase.isEmpty, at: e.timestamp) {
            c.swipe(s, at: p)
        }
    }

    /// O notch da tela do mouse ou, se ela não tem um, o primeiro fora de tela cheia.
    private var controllerAtMouse: NotchWindowController? {
        let screens = NSScreen.screens.map(\.frame)
        let here = ScreenPick.index(of: NSEvent.mouseLocation, in: screens)
        return controllers.first { ScreenPick.index(of: CGPoint(x: $0.panel.frame.midX, y: $0.panel.frame.midY), in: screens) == here }
            ?? controllers.first { !$0.model.isFullscreen }
    }

    func demo() { controllerAtMouse?.demo() }

    /// O notch que mostra um ajuste enquanto ele muda. Num arrasto é sempre o mesmo, mesmo que o mouse troque de tela.
    func preview(_ target: NotchPreview, held: Bool = false) {
        let c = controllers.first { $0.model.isPreviewing || $0.model.closedSample } ?? controllers.first { $0.model.isOpen } ?? controllerAtMouse
        c?.preview(target, held: held)
    }

    /// Até onde o notch aberto pode crescer na tela em que ele está.
    var maxOpenWidth: CGFloat? { controllers.map(\.model.geometry.maxOpenWidth).max() }
    /// A largura do Nook agora, com ou sem escolha.
    var nookWidth: CGFloat? { controllers.first?.model.openWidth(for: .nook) }

    /// ⌃⌘6 com "abrir no notch": o widget na fileira do Nook ou na área Widgets, ligando-o se preciso.
    /// `false` quando não há onde abrir (tela cheia): aí vale a prateleira.
    func showClipboard() -> Bool {
        guard let c = controllers.first(where: { $0.model.isOpen }) ?? controllerAtMouse, c.shown, !c.model.isFullscreen else { return false }
        let d = UserDefaults.standard
        if !d.bool(forKey: WidgetKind.clipboard.prefKey) { d.set(true, forKey: WidgetKind.clipboard.prefKey) }
        if NookStore.shared.visible.contains(.clipboard) { c.toggle(.nook); return true }
        // Só fecha se o histórico já está na tela; com outro widget aberto, troca para ele.
        let other = d.string(forKey: Pref.widgetSelected) != WidgetKind.clipboard.rawValue
        d.set(WidgetKind.clipboard.rawValue, forKey: Pref.widgetSelected)
        if !(other && c.model.isOpen && c.model.workspace == .widgets) { c.toggle(.widgets) }
        return true
    }

    /// O teclado vai para o notch clicado, sem prender o notch aberto (atalhos da Bandeja).
    func takeKeyboard() {
        let p = NSEvent.mouseLocation
        controllers.first { $0.model.isOpen && $0.isOverOpenNotch(p) }?.takeKeyboard()
    }

    func endTyping() { controllers.forEach { $0.endTyping() } }

    /// No notch aberto sob o mouse, ou no primeiro aberto.
    func beginTyping() {
        let p = NSEvent.mouseLocation
        (controllers.first { $0.model.isOpen && $0.isOverOpenNotch(p) } ?? controllers.first { $0.model.isOpen })?.beginTyping()
    }

    var isAnyOpen: Bool { controllers.contains { $0.model.isOpen } }

    /// Fecha os notches abertos: antes de capturar, para ele não ficar na frente do que se quer pegar.
    func closeAll() {
        for c in controllers where c.model.isOpen { c.toggle(c.model.workspace) }
    }

    private func toggle(_ ws: Workspace) {
        // Um notch já aberto recebe o atalho, mesmo que o mouse tenha ido para outra tela.
        (controllers.first { $0.model.isOpen } ?? controllerAtMouse)?.toggle(ws)
    }

    /// Tudo o que, ao mudar, pede para recriar as janelas.
    private var config: String {
        "\(Preferences.displays.rawValue)|\(Preferences.chosenDisplays.sorted())|\(Preferences.islandMode.rawValue)"
    }

    private func rebuildIfDisplaysChanged() {
        if lastConfig != config { rebuild() }
        // Tamanho do notch mudado nos Ajustes: a mesma janela com as medidas novas.
        for c in controllers {
            let geometry = NotchGeometry(screen: c.model.geometry.screen)
            if !c.model.geometry.sameShape(as: geometry) { c.move(to: geometry) }
        }
        // Estilo do notch fechado e itens liberados em tela cheia mudam o que o notch mostra agora.
        for c in controllers { c.model.objectWillChange.send() }
        applyFullscreen()
    }

    /// Acerta os notches com as telas: o que continua igual fica como está (área aberta e tudo), o que só mudou
    /// de lugar é reposicionado e o resto é criado ou desfeito.
    func rebuild() {
        lastConfig = config
        var old = controllers
        var next: [NotchWindowController] = []
        var created: [(NotchWindowController, NotchWindowController?)] = []
        for screen in targetScreens() {
            let geometry = NotchGeometry(screen: screen)
            let index = old.firstIndex { $0.model.geometry.screen.displayID == screen.displayID }
            let previous = index.map { old.remove(at: $0) }
            if let previous, previous.model.geometry.sameShape(as: geometry) {
                previous.move(to: geometry)
                next.append(previous)
            } else {
                if let previous { old.append(previous) }
                let fresh = NotchWindowController(screen: screen)
                next.append(fresh)
                created.append((fresh, previous))
            }
        }
        // Tirar a janela nem sempre avisa a tela: câmera, medições e microfone são soltos aqui. Só quando sai o
        // quando algum notch sai e nenhum dos que ficam está aberto, para não desligar o que está na tela em outro.
        if !old.isEmpty && !next.contains(where: { $0.model.isOpen }) { WidgetResources.releaseAll() }
        for c in old { c.tearDown() }
        for (fresh, previous) in created { if let previous { fresh.model.workspace = previous.model.workspace } }
        controllers = next
        applyFullscreen()
    }

    static weak var current: NotchManager?
    /// Algum notch pode mostrar isto agora (nas telas que têm notch, não em todas as telas do Mac).
    func canShow(_ item: FullscreenItem) -> Bool { controllers.contains { $0.model.allows(item) } }

    /// Há um notch fora de tela cheia, que abre quando você quiser.
    var hasWindowedNotch: Bool { controllers.contains { !$0.model.isFullscreen } }

    /// Esconde ou mostra cada notch conforme a tela dele esteja ou não com um app em tela cheia.
    func applyFullscreen() {
        for c in controllers { c.setFullscreen(FullscreenMonitor.shared.isFullscreen(c.model.geometry.screen)) }
        NowPlayingService.shared.updateSpectrum()
        // Tela cheia que começa depois do pedido: sem onde mostrar o cartão, as aprovações pendentes caem no prompt do terminal.
        if !canShow(.approvals) { AgentStore.shared.dropApprovalsWithoutNotch() }
        if !hasWindowedNotch { AgentStore.shared.closeAllReplies() }
    }

    private func targetScreens() -> [NSScreen] {
        let screens = NSScreen.screens
        // Sem nenhuma tela (desktop com o monitor desligado) não há onde pôr o notch.
        guard !screens.isEmpty else { return [] }
        switch Preferences.displays {
        case .allScreens: return screens
        case .mainScreen: return [NSScreen.main ?? screens[0]]
        case .chosen:
            let ids = Preferences.chosenDisplays
            let picked = screens.filter { $0.stableID.map(ids.contains) ?? false }
            return picked.isEmpty ? [NSScreen.main ?? screens[0]] : picked
        case .notchScreen:
            if let s = screens.first(where: { $0.safeAreaInsets.top > 0 }) { return [s] }
            return [NSScreen.main ?? screens[0]]
        }
    }

    private func mouseMoved(dragging: Bool) {
        let p = NSEvent.mouseLocation
        if dragging { PocketController.shared.track(p) }
        for c in controllers { c.handleMouse(at: p, dragging: dragging) }
    }
}
