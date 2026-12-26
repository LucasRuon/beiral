import SwiftUI

/// As páginas do tour de boas-vindas. Textos e demonstrações são daqui.
enum TourPage: Int, CaseIterable, Identifiable {
    case welcome, modules, music, agents, clipboard, videos, pocket, nook, prompter, devices, displays, appearance, hud, permissions, ready
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .welcome: "Este é o Beiral"
        case .modules: "Use o que quiser"
        case .music: "A música sem sair do que você faz"
        case .agents: "Acompanhe seus agentes"
        case .clipboard: "O que você copiou continua à mão"
        case .videos: "Vídeo de link copiado"
        case .pocket: "Sacuda para abrir um Pocket"
        case .nook: "Monte o seu Nook"
        case .prompter: "Roteiro perto da câmera"
        case .devices: "Fones e bateria de relance"
        case .displays: "Também em tela sem notch"
        case .appearance: "Preto ou vidro"
        case .hud: "Volume e brilho no notch"
        case .permissions: "Permissões, só se você quiser"
        case .ready: "Tudo pronto"
        }
    }

    var text: String {
        switch self {
        case .welcome:
            "Música, arquivos, widgets e avisos no alto da tela. Leve o mouse até o meio da borda de cima para abrir. O app fica na barra de menus."
        case .modules:
            "Bandeja, área de transferência e captura vieram do Ledge, da Prancheta e do Printou. Desligue o que não for usar; dá para mudar depois em Ajustes > Módulos."
        case .music:
            "Capa, controles e barra de progresso no Nook, com o que estiver tocando no Mac. A letra sincronizada é opcional: ligada em Ajustes > Música, ela envia título, artista, álbum e duração ao LRCLIB."
        case .agents:
            "Claude Code, Codex e outros aparecem enquanto trabalham. Onde o agente permite, você aprova ou nega pelo notch. Antes, instale os hooks em Ajustes > Agentes; nada é alterado sem o seu clique."
        case .clipboard:
            "Um atalho sobe a prateleira do histórico, com busca e filtros. Clique num cartão para colar no app em que você estava. Itens marcados como ocultos, como senhas de gerenciadores, não são guardados."
        case .videos:
            "Copie o link de um vídeo e o Tray oferece baixar. O arquivo vai para a pasta Downloads, ou para a que você escolher, pronto para arrastar."
        case .pocket:
            "Enquanto arrasta um arquivo, sacuda o mouse: um Pocket aparece perto do ponteiro. Guarde ali, envie por AirDrop ou converta, e arraste para o destino quando quiser."
        case .nook:
            "Clique com o botão direito no notch e escolha Editar espaço de trabalho. Arraste widgets para dentro, mude a ordem ou arraste para fora para tirar."
        case .prompter:
            "O Prompter mostra o roteiro logo abaixo da câmera, rolando na velocidade que você escolher ou acompanhando a sua voz, reconhecida no próprio Mac."
        case .devices:
            "Ao ligar o carregador, o notch fechado mostra a bateria. O aviso de fones vem desligado de fábrica: ao ligar, o macOS pede o Bluetooth, e a bateria deles aparece quando ele a informa."
        case .displays:
            "Monitores externos e Macs sem notch ganham um no alto da tela. Escolha em quais telas ele aparece em Ajustes > Telas."
        case .appearance:
            "Classic é preto, como a câmera. Glass deixa o papel de parede aparecer. A troca vale na hora e pode ser desfeita em Ajustes > Aparência."
        case .hud:
            "Classic abre uma barra abaixo do notch; Inline usa as laterais, na altura da câmera. Para esconder o aviso do próprio macOS, ligue a opção em Ajustes > HUD."
        case .permissions:
            "Cada uma libera só o recurso descrito, e o macOS só pergunta quando você clica. Dá para pular e decidir depois em Ajustes > Permissões."
        case .ready:
            "O Beiral não coleta dados de uso, não tem conta nem servidor. Para rever este tour: Ajustes > Permissões."
        }
    }

    /// Quanto dura o laço da demonstração, em segundos.
    var loop: Double {
        switch self {
        case .welcome, .videos, .pocket, .nook: 6
        case .clipboard, .devices: 5
        default: 4
        }
    }

    /// Páginas com demonstração animada; as outras mostram escolhas ou listas.
    var isAnimated: Bool { self != .modules && self != .appearance && self != .hud && self != .permissions }

    var isFirst: Bool { self == Self.allCases.first }
    var isLast: Bool { self == Self.allCases.last }

    /// Sem passar das pontas.
    func moved(by delta: Int) -> TourPage {
        TourPage(rawValue: min(max(rawValue + delta, 0), Self.allCases.count - 1)) ?? self
    }
}

/// Contas das animações: tudo sai do tempo, sem estado.
enum TourTime {
    /// 0 antes de `start`, 1 depois de `end`, com aceleração e freio no meio.
    static func ease(_ t: Double, from start: Double, to end: Double) -> Double {
        guard end > start else { return t >= end ? 1 : 0 }
        let x = min(max((t - start) / (end - start), 0), 1)
        return x * x * (3 - 2 * x)
    }

    /// O instante dentro do laço. Com "Reduzir movimento", um quadro parado onde a demonstração já aconteceu.
    static func instant(elapsed: Double, loop: Double, still: Bool) -> Double {
        guard loop > 0 else { return 0 }
        return still ? loop * 0.7 : max(elapsed, 0).truncatingRemainder(dividingBy: loop)
    }
}

struct TourView: View {
    var close: () -> Void = { AppWindowController.tour.close() }
    @State private var page: TourPage = .welcome

    static let size = CGSize(width: 720, height: 640)

    var body: some View {
        VStack(spacing: 0) {
            stage
                .frame(height: page == .permissions || page == .modules ? 400 : 330)
                .frame(maxWidth: .infinity)
            dots.padding(.vertical, 12)
            VStack(spacing: 10) {
                Text(page.title).font(.system(size: 24, weight: .bold))
                Text(page.text)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TourExtra(page: page)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 70)
            Spacer(minLength: 8)
            buttons.padding(.bottom, 18)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(LinearGradient(colors: [Color(red: 0.07, green: 0.10, blue: 0.16), Color(red: 0.03, green: 0.04, blue: 0.07)],
                                   startPoint: .top, endPoint: .bottom))
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }

    private var stage: some View {
        ZStack {
            switch page {
            case .modules:
                Form { ModuleRows(compact: true) }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                    .padding(.top, 28)
                    .padding(.horizontal, 40)
            case .appearance: TourStyleChoice()
            case .hud: TourHUDChoice()
            case .permissions:
                Form { PermissionRows() }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                    .padding(.top, 28)
                    .padding(.horizontal, 40)
            default: TourDemo(page: page)
            }
        }
        .id(page)
        .transition(.opacity)
    }

    private var dots: some View {
        HStack(spacing: 6) {
            ForEach(TourPage.allCases) { p in
                Capsule()
                    .fill(p == page ? Color.accentColor : .white.opacity(0.22))
                    .frame(width: p == page ? 16 : 6, height: 6)
                    .contentShape(Rectangle().inset(by: -4))
                    .onTapGesture { go(to: p) }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Página \(page.rawValue + 1) de \(TourPage.allCases.count)")
    }

    private var buttons: some View {
        HStack {
            Button("Voltar") { go(to: page.moved(by: -1)) }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .opacity(page.isFirst ? 0 : 1)
                .disabled(page.isFirst)
                .frame(width: 130, alignment: .leading)
            Spacer()
            Button {
                if page.isLast { close() } else { go(to: page.moved(by: 1)) }
            } label: {
                Text(page.isLast ? "Começar a usar" : "Continuar").frame(minWidth: 150)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            Spacer()
            Button("Pular o tour") { close() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.link)
                // Some na última página sem ser desabilitado: botão desabilitado não responde ao Esc.
                .opacity(page.isLast ? 0 : 1)
                .allowsHitTesting(!page.isLast)
                .accessibilityHidden(page.isLast)
                .frame(width: 130, alignment: .trailing)
        }
        .controlSize(.large)
        .padding(.horizontal, 24)
    }

    private func go(to target: TourPage) {
        withAnimation(.easeInOut(duration: 0.25)) { page = target }
    }
}

/// O que a página deixa fazer, além de ler.
private struct TourExtra: View {
    let page: TourPage
    @AppStorage(Pref.clipboardHistory) private var clipboard = true
    @AppStorage(WidgetKind.prompter.prefKey) private var prompter = true
    @AppStorage(Pref.widgetsRevision) private var revision = 0
    @AppStorage(Pref.updateCheck) private var updates = true
    @AppStorage(Pref.liveActivities) private var activities = true
    @AppStorage(Pref.laBluetooth) private var headphones = false
    @AppStorage(Pref.hudEnabled) private var hud = true

    var body: some View {
        switch page {
        case .agents:
            Button("Abrir os Ajustes dos agentes") { SettingsWindowController.shared.show(page: .agents) }
        case .clipboard:
            if clipboard {
                Button("Abrir a área de transferência (\(ShortcutAction.clipboard.label))") { ClipShelfController.shared.show() }
            } else {
                Text("O histórico está desligado em Ajustes > Área de transferência.").font(.callout).foregroundStyle(.orange)
            }
        case .devices:
            if activities && headphones {
                Text("O aviso de fones está ligado.").font(.callout).foregroundStyle(.secondary)
            } else {
                Button("Ligar o aviso de fones") { AppPermission.bluetooth.request() }
            }
        case .hud:
            if !hud {
                Text("O HUD no notch está desligado em Ajustes > HUD.").font(.callout).foregroundStyle(.orange)
            }
        case .videos:
            if VideoDownloader.ytdlp == nil {
                Text("Precisa do yt-dlp, que não está instalado neste Mac.").font(.callout).foregroundStyle(.orange)
            }
        case .prompter:
            if prompter {
                Button("Abrir os roteiros") { AppWindowController.showScripts() }
            } else {
                Button("Ligar o Prompter") { prompter = true; revision += 1 }
            }
        case .ready:
            VStack(alignment: .leading, spacing: 8) {
                LoginItemRows()
                Toggle("Avisar quando houver versão nova (consulta o GitHub)", isOn: $updates)
                    .onChange(of: updates) { _, _ in UpdateChecker.shared.preferenceChanged() }
            }
            .toggleStyle(.switch)
            .fixedSize()
            .padding(.top, 8)
        default:
            EmptyView()
        }
    }
}

private struct TourStyleChoice: View {
    @AppStorage(Pref.style) private var style = NotchStyle.classic.rawValue

    var body: some View {
        HStack(spacing: 20) {
            ForEach(NotchStyle.allCases) { s in
                TourChoiceCard(title: s.title, selected: style == s.rawValue, action: { style = s.rawValue }) {
                    TourScreen {
                        let shape = NotchShape(topRadius: 8, bottomRadius: 20)
                        TourMiniPlayer()
                            .padding(.horizontal, 22)
                            .frame(width: 230, height: 92)
                            .background {
                                if s == .glass { shape.fill(.ultraThinMaterial) } else { shape.fill(.black) }
                            }
                    }
                    .frame(width: 280, height: 170)
                }
            }
        }
    }
}

private struct TourHUDChoice: View {
    @AppStorage(Pref.hudStyle) private var style = HUDStyle.classic.rawValue

    var body: some View {
        HStack(spacing: 20) {
            ForEach(HUDStyle.allCases) { s in
                TourChoiceCard(title: s.title, selected: style == s.rawValue, action: { style = s.rawValue }) {
                    TourScreen {
                        if s == .classic {
                            VStack(spacing: 10) {
                                Color.clear.frame(height: 18)
                                HStack(spacing: 8) {
                                    Image(systemName: "speaker.wave.2.fill").font(.system(size: 12))
                                    TourBar(value: 0.6, width: 140)
                                }
                            }
                            .frame(width: 200, height: 56, alignment: .top)
                            .background(.black, in: NotchShape(topRadius: 6, bottomRadius: 16))
                        } else {
                            HStack {
                                Image(systemName: "speaker.wave.2.fill").font(.system(size: 11))
                                Spacer()
                                TourBar(value: 0.6, width: 52)
                            }
                            .padding(.horizontal, 16)
                            .frame(width: 250, height: 28)
                            .background(.black, in: NotchShape(topRadius: 6, bottomRadius: 10))
                        }
                    }
                    .frame(width: 280, height: 130)
                }
            }
        }
    }
}

private struct TourChoiceCard<Content: View>: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                content.allowsHitTesting(false)
                Label(title, systemImage: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(selected ? Color.accentColor : .primary)
            }
            .padding(12)
            .background(.white.opacity(selected ? 0.10 : 0.04), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : .white.opacity(0.12), lineWidth: selected ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
