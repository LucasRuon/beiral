import SwiftUI
import UniformTypeIdentifiers

/// Ícone da atividade, com anel de progresso quando há.
struct ActivityIcon: View {
    let activity: LiveActivity
    var size: CGFloat = 16

    var body: some View {
        ZStack {
            if let p = activity.progress {
                Circle().stroke(activity.tint.opacity(0.25), lineWidth: 2)
                Circle().trim(from: 0, to: max(p, 0.02))
                    .stroke(activity.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.5), value: p)
            }
            Image(systemName: activity.symbol)
                .font(.system(size: activity.progress == nil ? size : size * 0.6, weight: .semibold))
                .foregroundStyle(activity.tint)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: size + 4, height: size + 4)
    }
}

/// Notch fechado com uma atividade: ícone à esquerda e texto curto à direita (ou o cartão do fim do timer).
struct ActivityView: View {
    let activity: LiveActivity
    let notchSize: CGSize
    var style: ClosedStyle = .compact
    /// O mouse está na aba da direita: os timers mostram pausar e cancelar no lugar do tempo.
    var showsControls = false
    @AppStorage(Pref.downloadStyle) private var downloadStyle = DownloadStyle.ring.rawValue
    @AppStorage(Pref.trayBesideStyle) private var trayStyle = TrayBesideStyle.count
    /// Lido aqui para as abas acompanharem o ajuste na hora.
    @AppStorage(Tunable.closedCompactExtra.key) private var compactExtra = Tunable.closedCompactExtra.standard
    private var wing: CGFloat { _ = compactExtra; return ActivityLayout.wing }
    /// Fora do notch (prévia dos Ajustes) não há modelo: os botões só não fazem nada.
    @Environment(\.notchModel) private var notchModel

    /// Download em andamento (o concluído e o de vídeo têm o desenho de sempre).
    private var downloading: DownloadStyle? {
        activity.id == "download" ? DownloadStyle(rawValue: downloadStyle) ?? .ring : nil
    }

    var body: some View {
        if let card = activity.card, ActivityLayout.isCard(activity, style: style) {
            cardBody(card)
        } else if case .download(let url, let reveal) = activity.card {
            downloadInline(url, reveal: reveal)
        } else {
            plain
        }
    }

    @ViewBuilder private var plain: some View {
        switch activity.kind {
        case .timerDone: if style == .inline { doneInline } else { doneCard }
        case .eventNow: if style == .inline { joinInline } else { joinCard }
        case .agentApproval: AgentApprovalCard(activity: activity, notchSize: notchSize)
        case .trayFiles: trayFiles
        case .recording: recording
        default: if style == .inline { inline } else { wings }
        }
    }

    /// Ícone de um lado; do outro, quantos arquivos há ou as miniaturas arrastáveis.
    @ViewBuilder private var trayFiles: some View {
        let counting = trayStyle == .count
        let side = Group {
            if counting {
                Text(activity.inlineDetail ?? activity.detail)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white).contentTransition(.numericText()).fixedSize()
                    .modifier(OpensTray(enabled: true, label: String(localized: "Shelf, \(activity.detail)")))
            } else {
                TrayShortcutStrip(height: notchSize.height * 0.6)
            }
        }
        // Só o ícone e o número levam ao Tray: o resto do notch abre a área de sempre.
        let mark = icon.modifier(OpensTray(enabled: counting, label: String(localized: "Open the Shelf")))
        if style == .inline {
            InlineRow(notchWidth: notchSize.width) {
                mark
                Text(activity.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
            } trailing: { side }
        } else {
            HStack(spacing: 0) {
                mark.padding(.leading, 14)
                Spacer(minLength: 0)
                side.padding(.trailing, counting ? 14 : 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Clique que abre a área Tray; desligado, o clique segue para o notch.
    private struct OpensTray: ViewModifier {
        let enabled: Bool
        let label: String
        @Environment(\.notchModel) private var notchModel

        func body(content: Content) -> some View {
            if enabled {
                content.padding(4).contentShape(Rectangle())
                    .onTapGesture { withAnimation(NotchModel.openAnimation) { notchModel?.open(showing: .tray) } }
                    .accessibilityLabel(label)
                    .accessibilityAddTraits(.isButton)
                    .padding(-4)
            } else {
                content
            }
        }
    }

    private func convertedCard() -> some View {
        HStack(spacing: 10) {
            Image(systemName: activity.symbol).font(.system(size: 26)).foregroundStyle(activity.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(activity.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Text(activity.detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.75)).lineLimit(2)
            }
            Spacer(minLength: 0)
            cardButton(String(localized: "Show in Shelf"), tint: .blue) {
                withAnimation(NotchModel.openAnimation) { notchModel?.open(showing: .tray) }
                LiveActivityService.shared.remove(activity.id)
            }
        }
    }

    @ViewBuilder private var icon: some View {
        if let notice = activity.notice {
            MessageAvatar(title: activity.title, notice: notice, size: notchSize.height * 0.68)
        } else if activity.kind == .agent && activity.symbol != "checkmark.circle.fill" {
            AgentWorkingIcon(activity: activity, size: notchSize.height * 0.42)
        } else if let downloading, downloading != .ring {
            FileRingIcon(name: activity.title, progress: downloading == .file ? activity.progress : nil,
                         tint: activity.tint, size: notchSize.height * 0.42)
        } else {
            ActivityIcon(activity: activity, size: notchSize.height * 0.42)
        }
    }

    /// Inline: ícone e nome à esquerda da câmera, valor à direita.
    private var inline: some View {
        InlineRow(notchWidth: notchSize.width) {
            icon
            MarqueeText(text: activity.title, font: .system(size: 12, weight: .semibold), color: .white)
        } trailing: {
            if showsControls, let running = ActivityControls.isRunning(activity) {
                timerControls(running: running)
            } else if showsControls, activity.kind == .message {
                closeButton
            } else {
            if downloading == .bar, let p = activity.progress {
                ProgressBar(value: p, tint: activity.tint).frame(width: 60, height: 4)
            }
            MarqueeText(text: downloading == .file ? activity.eta ?? activity.detail : activity.inlineDetail ?? activity.detail,
                        font: .system(size: 12, weight: .semibold, design: .rounded).monospacedDigit(),
                        color: .white.opacity(0.85), alignment: .trailing)
            }
        }
    }

    /// Tempo, pausar e parar, sempre à vista (não só com o mouse em cima).
    @ViewBuilder private var recording: some View {
        let controller = RecordingController.shared
        let time = Text(activity.detail)
            .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(.white).contentTransition(.numericText()).fixedSize()
        let buttons = HStack(spacing: 6) {
            // Salvando, não há mais o que pausar.
            if activity.symbol != "hourglass" {
                let paused = activity.symbol == "pause.circle.fill"
                roundControl(paused ? "play.fill" : "pause.fill", paused ? String(localized: "Resume the Recording") : String(localized: "Pause the Recording"),
                             .white.opacity(0.18)) { controller.togglePause() }
                roundControl("stop.fill", String(localized: "Stop the Recording"), .red) { controller.stop() }
            }
        }
        if style == .inline {
            InlineRow(notchWidth: notchSize.width) {
                icon
                Text(activity.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                time
            } trailing: { buttons }
        } else {
            HStack(spacing: 0) {
                HStack(spacing: 6) { icon; time }.padding(.leading, 12)
                Spacer(minLength: 0)
                buttons.padding(.trailing, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(activity.title)
        }
    }

    private func timerControls(running: Bool) -> some View {
        HStack(spacing: 6) {
            roundControl(running ? "pause.fill" : "play.fill", running ? String(localized: "Pause") : String(localized: "Resume"), activity.tint) {
                ActivityControls.toggle(activity)
            }
            roundControl("xmark", String(localized: "Cancel"), .white.opacity(0.18)) { ActivityControls.cancel(activity) }
        }
    }

    private func roundControl(_ symbol: String, _ label: String, _ tint: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                .frame(width: 22, height: 22).background(tint, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private var closeButton: some View {
        roundControl("xmark", String(localized: "Close"), .white.opacity(0.18)) { LiveActivityService.shared.remove(activity.id) }
    }

    private func messageCard(_ notice: MessageNotice) -> some View {
        HStack(spacing: 10) {
            MessageAvatar(title: activity.title, notice: notice, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(activity.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    if notice.more > 0 {
                        Text("+\(notice.more)").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 1).background(.white.opacity(0.2), in: Capsule())
                    }
                    Spacer(minLength: 0)
                    Text(notice.date.timeIntervalSinceNow > -60 ? String(localized: "now") : notice.date.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.5)).fixedSize()
                }
                Text(activity.detail).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.8))
                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            }
            Button { notchModel?.reply(to: notice.chat) } label: {
                Text("Reply").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white).fixedSize()
                    .padding(.horizontal, 10).padding(.vertical, 5).background(Color.blue, in: Capsule())
            }
            .buttonStyle(.plain)
            closeButton
        }
    }

    private var doneInline: some View {
        InlineRow(notchWidth: notchSize.width) {
            ActivityIcon(activity: activity, size: notchSize.height * 0.42)
            MarqueeText(text: String(localized: "\(activity.title) is done"), font: .system(size: 12, weight: .semibold), color: .white)
        } trailing: {
            cardButton(String(localized: "Stop"), tint: .white.opacity(0.16), compact: true) { ActivityControls.stop(activity) }
            cardButton(String(localized: "Repeat"), tint: .orange, compact: true) { ActivityControls.restart(activity) }
        }
    }

    private var joinInline: some View {
        InlineRow(notchWidth: notchSize.width) {
            icon
            MarqueeText(text: activity.title, font: .system(size: 12, weight: .semibold), color: .white)
        } trailing: {
            cardButton(String(localized: "Dismiss"), tint: .white.opacity(0.16), compact: true) { EventCountdownService.shared.dismiss() }
            cardButton(String(localized: "Join"), tint: .accentColor, compact: true) { EventCountdownService.shared.join() }
        }
    }

    private var joinCard: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: notchSize.height - 6)
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: activity.symbol).foregroundStyle(activity.tint)
                    Text(activity.title)
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                        .lineLimit(1)
                    Text("now").font(.system(size: 13)).foregroundStyle(.white.opacity(0.6)).fixedSize()
                }
                HStack(spacing: 10) {
                    cardButton(String(localized: "Dismiss"), tint: .white.opacity(0.16)) { EventCountdownService.shared.dismiss() }
                    cardButton(String(localized: "Join"), tint: .accentColor) { EventCountdownService.shared.join() }
                }
            }
            .padding(.horizontal, 18)
            .frame(maxHeight: .infinity)
        }
    }

    private var wings: some View {
        HStack(spacing: 0) {
            icon
            .frame(width: wing - 18, alignment: .leading)
                .padding(.leading, 14)
            Spacer(minLength: 0)
            Group {
                if showsControls, let running = ActivityControls.isRunning(activity) {
                    timerControls(running: running)
                } else if showsControls, activity.kind == .message {
                    closeButton
                } else if downloading == .bar, let p = activity.progress {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(activity.detail).font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                        ProgressBar(value: p, tint: activity.tint).frame(height: 3)
                    }
                    .foregroundStyle(.white)
                } else if downloading == .file, let eta = activity.eta {
                    Text(eta).font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white).lineLimit(1)
                } else if activity.kind == .bluetooth || activity.kind == .agent || activity.kind == .message || (activity.kind == .download || activity.kind == .videoDownload) && activity.progress == nil && activity.detail.count > 8 {
                    MarqueeText(text: activity.detail, font: .system(size: 12, weight: .semibold), color: .white)
                } else {
                    Text(activity.detail)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                        .lineLimit(1)
                }
            }
            .frame(width: wing - 18, alignment: .trailing)
            .padding(.trailing, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Cartões

    @ViewBuilder private func cardBody(_ card: LiveActivity.Card) -> some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: notchSize.height - 6)
            Group {
                switch card {
                case .download(let url, let reveal): downloadCard(url, reveal: reveal)
                case .video(let url): VideoDoneCard(url: url, title: activity.title) { reveal(url) }
                case .headset(let battery): headsetCard(battery)
                case .update(let version): updateCard(version)
                case .message: if let notice = activity.notice { messageCard(notice) }
                case .converted: convertedCard()
                }
            }
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
        LiveActivityService.shared.remove(activity.id)
    }

    private func downloadCard(_ url: URL, reveal shows: Bool) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                FileRingIcon(name: activity.title, progress: nil, tint: activity.tint, size: 18)
                Text(activity.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    .lineLimit(1).truncationMode(.middle)
                Image(systemName: activity.symbol).foregroundStyle(activity.tint)
            }
            if shows {
                cardButton(String(localized: "Show in Finder"), tint: .white.opacity(0.16)) { reveal(url) }
            } else {
                Text("Download complete").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if shows { reveal(url) } }
    }

    private func downloadInline(_ url: URL, reveal shows: Bool) -> some View {
        InlineRow(notchWidth: notchSize.width) {
            icon
            MarqueeText(text: activity.title, font: .system(size: 12, weight: .semibold), color: .white)
        } trailing: {
            if shows {
                cardButton(String(localized: "Show in Finder"), tint: .white.opacity(0.16), compact: true) { reveal(url) }
            } else {
                Text(activity.detail).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
            }
        }
    }

    private func headsetCard(_ battery: AccessoryBattery.Headset?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: activity.symbol).font(.system(size: 30)).foregroundStyle(.white)
                .frame(width: 40)
                .symbolEffect(.bounce, options: .nonRepeating)
            VStack(alignment: .leading, spacing: 2) {
                Text(activity.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Text("Connected").font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            }
            Spacer(minLength: 0)
            ForEach(HeadsetLevel.of(battery)) { part in
                VStack(spacing: 2) {
                    ZStack {
                        Circle().stroke(BluetoothMonitor.tint(part.level).opacity(0.25), lineWidth: 3)
                        Circle().trim(from: 0, to: CGFloat(part.level) / 100)
                            .stroke(BluetoothMonitor.tint(part.level), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text("\(part.level)").font(.system(size: 9.5, weight: .bold, design: .rounded)).foregroundStyle(.white)
                    }
                    .frame(width: 26, height: 26)
                    Text(part.name).font(.system(size: 9)).foregroundStyle(.white.opacity(0.6))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(part.name): \(part.level)%")
            }
        }
    }

    private func updateCard(_ version: String) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: activity.symbol).foregroundStyle(activity.tint)
                Text("Beiral \(version) available").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
            }
            HStack(spacing: 10) {
                cardButton(String(localized: "Skip"), tint: .white.opacity(0.16)) { UpdateChecker.shared.skip(version) }
                cardButton(String(localized: "Remind Me"), tint: .white.opacity(0.16)) { UpdateChecker.shared.remindLater() }
                cardButton(String(localized: "Update"), tint: .accentColor) { UpdateChecker.shared.updateNow() }
            }
        }
    }

    private var doneCard: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: notchSize.height - 6)
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "timer").foregroundStyle(.orange)
                    Text(activity.title)
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                        .lineLimit(1)
                    Text("done").font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
                }
                HStack(spacing: 10) {
                    cardButton(String(localized: "Stop"), tint: .white.opacity(0.16)) { ActivityControls.stop(activity) }
                    cardButton(String(localized: "Repeat"), tint: .orange) { ActivityControls.restart(activity) }
                }
            }
            .padding(.horizontal, 18)
            .frame(maxHeight: .infinity)
        }
    }

    private func cardButton(_ title: String, tint: Color, compact: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: compact ? 11 : 12, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, compact ? 3 : 5)
                .background(tint, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Conteúdo da segunda bolha. A gota preta e o movimento são do `LiquidBubble`.
struct SecondBubble: View {
    enum Content { case activity(LiveActivity), music(NSImage?) }
    let content: Content
    let key: String
    let diameter: CGFloat

    var body: some View {
        ZStack {
            Group {
                switch content {
                case .activity(let a): ActivityIcon(activity: a, size: diameter * 0.46)
                case .music(let image): ArtworkView(image: image, cornerRadius: diameter / 2).padding(3)
                }
            }
            .id(key)   // trocou o assunto: só o conteúdo muda, a gota fica
            .transition(.opacity)
        }
        .animation(.easeInOut(duration: 0.2), value: key)
    }
}

/// Ícone do agente trabalhando no estilo escolhido e, se ligado, o anel do limite restante.
struct AgentWorkingIcon: View {
    let activity: LiveActivity
    var size: CGFloat = 16
    @AppStorage(Pref.agentLimitRing) private var ring = false
    @AppStorage(Pref.agentThinkingIcon) private var thinking = ThinkingIcon.orbits.rawValue
    @ObservedObject private var usage = AgentUsage.shared

    /// Só o agente trabalhando tem anel (o aviso de atenção usa a mão).
    private var kind: AgentKind? { AgentKind.withUsage.first { $0.symbol == activity.symbol } }
    /// Só o trabalho usa o estilo escolhido: o pedido de atenção precisa continuar mostrando a mão.
    private var style: ThinkingIcon { activity.id == "agent-working" ? ThinkingIcon(rawValue: thinking) ?? .orbits : .ring }
    private var remaining: Double? { ring ? kind.flatMap { UsageLimit.remaining(usage.limits($0)) } : nil }

    var body: some View {
        let left = remaining
        ZStack {
            if let left {
                Circle().stroke(.white.opacity(0.18), lineWidth: 2)
                Circle().trim(from: 0, to: left)
                    .stroke(left <= 0.1 ? .red : left <= 0.25 ? .orange : .green, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            ThinkingIndicator(color: activity.tint, size: left == nil ? size + 4 : size + 1, lineWidth: left == nil ? 2 : 1.5, style: style)
            // Órbitas e globo ocupam o meio: o símbolo do agente só cabe dentro do arco (a cor é a dele).
            if style == .ring {
                Image(systemName: activity.symbol)
                    .font(.system(size: size * (left == nil ? 0.55 : 0.5), weight: .bold))
                    .foregroundStyle(activity.tint)
            }
        }
        .frame(width: size + (left == nil ? 4 : 8), height: size + (left == nil ? 4 : 8))
        .accessibilityLabel(left.map { "Limit left: \(Int(($0 * 100).rounded()))%" } ?? "Working")
        // A atividade mantém a identidade ao trocar de agente: a tarefa recomeça pelo símbolo.
        .task(id: "\(ring) \(activity.symbol)") {
            while ring, let kind, !Task.isCancelled {
                // O do Claude é um arquivo pequeno; o do Codex só sai relendo os registros.
                if kind == .claude { usage.refreshClaudeLimits() } else { usage.refreshIfOld(60) }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
}

/// Cartão sob o notch fechado: o agente pede permissão, com Negar e Permitir.
struct AgentApprovalCard: View {
    let activity: LiveActivity
    let notchSize: CGSize
    @ObservedObject private var store = AgentStore.shared
    @EnvironmentObject private var model: NotchModel
    /// O pedido cujos botões já valem (ver `AgentApproval.armDelay`).
    @State private var armed: UUID?

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: notchSize.height - 6)
            if let a = store.approvals.first {
                VStack(spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: a.kind.symbol).foregroundStyle(a.kind.tint)
                        Text(a.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                        Spacer(minLength: 0)
                        if store.approvals.count > 1 {
                            Text("+\(store.approvals.count - 1)").font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 6).padding(.vertical, 1).background(.white.opacity(0.2), in: Capsule())
                        }
                    }
                    Text(Preferences.agentPrivacy ? String(localized: "Hidden by privacy mode.") : a.summary)
                        .font(.system(size: 11, design: a.isQuestion || a.isPlan ? .default : .monospaced))
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    if !a.isQuestion, !a.isPlan, !a.cardAllows {
                        Text(a.unreadable ? "This request can’t be checked here: approve it in the terminal." : "Open to read the whole request before allowing it.")
                            .font(.system(size: 10)).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack(spacing: 10) {
                        if a.isQuestion {
                            button(String(localized: "In Terminal"), .white.opacity(0.16)) { store.leaveToTerminal(a) }
                            button(String(localized: "Reply"), .blue.opacity(0.85)) { model.openFromClosed() }
                        } else {
                            button(String(localized: "Deny"), .white.opacity(0.16)) { store.deny(a) }
                            if a.cardAllows {
                                button(String(localized: "Allow"), .green.opacity(0.85)) { store.allow(a) }
                            } else {
                                button(a.isPlan ? String(localized: "View Plan") : String(localized: "View Request"), .blue.opacity(0.85)) { model.openFromClosed() }
                            }
                        }
                    }
                    .disabled(armed != a.id)
                }
                .padding(.horizontal, 18)
                .frame(maxHeight: .infinity)
                .id(a.id)
                .task(id: a.id) {
                    try? await Task.sleep(for: AgentApproval.armDelay)
                    if !Task.isCancelled { armed = a.id }
                }
            }
        }
    }

    private func button(_ title: String, _ tint: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 5).background(tint, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Linha do estilo Inline: dois lados iguais com o recorte da câmera livre no meio.
struct InlineRow<Leading: View, Trailing: View>: View {
    let notchWidth: CGFloat
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 7) { leading }
                .padding(.leading, 14).padding(.trailing, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: notchWidth)
            HStack(spacing: 7) { trailing }
                .padding(.leading, 8).padding(.trailing, 14)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// As cargas que o cartão dos fones desenha.
struct HeadsetLevel: Identifiable, Equatable {
    let name: String
    let level: Int
    var id: String { name }

    static func of(_ h: AccessoryBattery.Headset?) -> [HeadsetLevel] {
        guard let h else { return [] }
        var parts: [HeadsetLevel] = []
        if h.left != nil || h.right != nil {
            if let l = h.left { parts.append(.init(name: "E", level: l)) }
            if let r = h.right { parts.append(.init(name: "D", level: r)) }
        } else if let v = h.single {
            parts.append(.init(name: String(localized: "Charge"), level: v))
        }
        if let c = h.caseLevel { parts.append(.init(name: String(localized: "Case"), level: c)) }
        return parts
    }
}

/// Ícone do tipo do arquivo, com anel de progresso quando há.
struct FileRingIcon: View {
    let name: String
    let progress: Double?
    let tint: Color
    var size: CGFloat = 16

    var body: some View {
        ZStack {
            if let progress {
                Circle().stroke(tint.opacity(0.25), lineWidth: 2)
                Circle().trim(from: 0, to: max(progress, 0.02))
                    .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            // Ícone do próprio macOS para o tipo (o arquivo ainda não existe com este nome).
            Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: (name as NSString).pathExtension) ?? .data))
                .resizable().aspectRatio(contentMode: .fit)
                .padding(progress == nil ? 0 : 3)
        }
        .frame(width: size + 4, height: size + 4)
    }
}

struct ProgressBar: View {
    let value: Double
    let tint: Color

    var body: some View {
        Capsule().fill(tint.opacity(0.25))
            .overlay(alignment: .leading) {
                GeometryReader { g in Capsule().fill(tint).frame(width: g.size.width * min(max(value, 0), 1)) }
            }
            .animation(.linear(duration: 0.5), value: value)
    }
}

/// Foto de quem enviou, com o selo das Mensagens.
struct MessageAvatar: View {
    let title: String
    let notice: MessageNotice
    var size: CGFloat
    @ObservedObject private var contacts = ContactNames.shared

    var body: some View {
        // No grupo, o desenho é o do grupo; a foto vale para conversas de uma pessoa.
        Avatar(name: title, group: notice.group, size: size, image: notice.group ? nil : contacts.photo(for: notice.handle))
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "message.fill")
                    .font(.system(size: size * 0.2)).foregroundStyle(.white)
                    .frame(width: size * 0.38, height: size * 0.38)
                    .background(.green, in: Circle())
                    .offset(x: size * 0.08, y: size * 0.06)
            }
    }
}

/// Vídeo baixado: miniatura, nome, Copiar e Mostrar no Finder.
private struct VideoDoneCard: View {
    let url: URL
    let title: String
    let onReveal: () -> Void
    @State private var thumbnail: NSImage?
    @State private var copied = false

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let thumbnail { Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fill) }
                else { Image(systemName: "film").foregroundStyle(.white.opacity(0.6)) }
            }
            .frame(width: 64, height: 40)
            .background(.white.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            // Um quadro preto (começo de muitos vídeos) não pode sumir no preto do notch.
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.white.opacity(0.22)))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                    .lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    pill(copied ? String(localized: "Copied") : String(localized: "Copy")) { if VideoClipboard.copy(url) { copied = true } }
                    pill(String(localized: "Show in Finder"), action: onReveal)
                }
            }
            Spacer(minLength: 0)
        }
        .task(id: url) { thumbnail = await Thumbnail.load(at: url) }
    }

    private func pill(_ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(Capsule().fill(.white.opacity(0.16)))
        }
        .buttonStyle(.plain)
    }
}
