import SwiftUI

/// Notch aberto: cabeçalho na altura do notch (menu de áreas à esquerda, ações à direita) e o conteúdo da área.
struct OpenNotchView: View {
    @EnvironmentObject var model: NotchModel
    @AppStorage(Pref.roundButtons) private var round = false
    @AppStorage(Tunable.contentMargin.key) private var margin = Tunable.contentMargin.standard
    @AppStorage(Pref.menuStyle) private var menuStyle = MenuStyle.notch.rawValue
    @AppStorage(Pref.showWorkspaceMenu) private var showMenu = true

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: max(model.geometry.notchSize.height, 30))
            content
                .padding(.horizontal, margin + 10)
                .padding(.bottom, margin + 4)
                .padding(.top, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(.white)
        // Soltar arquivos (inclusive prometidos) em qualquer ponto do notch aberto leva para o Tray.
        .onDrop(of: TrayDrop.notchTypes, isTargeted: nil) { providers in
            guard AppModule.tray.isOn() else { return false }
            TrayStore.shared.add(providers: providers)
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.open(showing: .tray) }
            return true
        }
    }

    private var header: some View {
        HStack {
            if showMenu && menuStyle == MenuStyle.notch.rawValue {
                // No tamanho próprio e medido: o notch não estreita além do que o menu pede.
                WorkspaceMenu()
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { model.headerMenuWidth = $0 }
            }
            Spacer(minLength: model.geometry.notchSize.width + 20)
            if model.showsHeaderHUD, let event = HUDService.shared.event {
                HeaderHUD(event: event).transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .trailing)))
            }
            if model.isLocked { lockButton }
            if !model.isEditingNook { settingsButton }
        }
        .padding(.horizontal, 24)
        .padding(.top, 2)
    }

    private var lockButton: some View {
        Button { model.onToggleLock?() } label: {
            Image(systemName: "lock.fill")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: round ? 24 : 28, height: 24)
                .background(Color.accentColor, in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Notch bloqueado aberto. Clique ou ⌘L para soltar.")
    }

    private var settingsButton: some View {
        Button { SettingsWindowController.shared.show() } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: round ? 24 : 28, height: 24)
                .background(.white.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Ajustes")
    }

    @ViewBuilder private var content: some View {
        switch model.workspace {
        case .nook: NookView()
        case .music: MediaTile(compact: false, swipeToSkip: true)
        case .calendar: CalendarWidget { model.calendarContentHeight = $0 }
        case .tray: TrayView()
        case .capture: CaptureView()
        case .widgets: WidgetsView()
        case .messages: MessagesView()
        case .agents: AgentsView()
        case .terminal: TerminalWidget()
        }
    }
}

/// O menu fora do notch, numa cápsula preta.
private struct FloatingMenuBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(3)
            .background(.black, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
            .foregroundStyle(.white)
    }
}

struct FloatingMenu: View {
    @AppStorage(Pref.menuStyle) private var style = MenuStyle.compact.rawValue

    var body: some View {
        WorkspaceMenu(style: MenuStyle(rawValue: style) ?? .compact)
            .modifier(FloatingMenuBackground())
            .fixedSize()
    }
}

/// Ícones (ou pontos) das áreas, nos quatro estilos.
struct WorkspaceMenu: View {
    var style = MenuStyle.notch
    @EnvironmentObject var model: NotchModel
    @AppStorage(Pref.showWorkspaceNames) private var showNames = false
    @Namespace private var ns
    @ObservedObject private var tray = TrayStore.shared
    @ObservedObject private var messages = MessagesStore.shared
    @ObservedObject private var nook = NookStore.shared
    @AppStorage(Pref.widgetsRevision) private var revision = 0
    // Ligar ou desligar uma área nos Ajustes redesenha o menu na hora.
    @AppStorage(Pref.musicArea) private var musicArea = true
    @AppStorage(Pref.calendarArea) private var calendarArea = true
    @AppStorage(Pref.captureArea) private var captureArea = true
    @AppStorage(Pref.trayModule) private var trayModule = true
    @AppStorage(Pref.captureModule) private var captureModule = true
    @AppStorage(Pref.messages) private var messagesModule = true
    @AppStorage(Pref.agents) private var agentsModule = true

    /// A área Widgets só aparece quando há widget ligado fora da fileira do Nook.
    private var areas: [Workspace] {
        _ = (revision, musicArea, calendarArea, captureArea, trayModule, captureModule, messagesModule, agentsModule)
        return Workspace.allCases.filter {
            if $0 == .widgets { return model.workspace == .widgets || !nook.outside.isEmpty }
            return $0.isAvailable || model.workspace == $0
        }
    }

    var body: some View {
        HStack(spacing: style == .dots ? 0 : 2) {
            ForEach(areas) { ws in
                Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.workspace = ws } } label: {
                    label(ws).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(ws.title)
                .accessibilityLabel(ws.title)
            }
        }
        .padding(style == .dots ? 0 : 2)
        .padding(.horizontal, style == .dots ? 6 : 0)
        .background(.white.opacity(style == .notch ? 0.08 : 0), in: Capsule())
    }

    @ViewBuilder private func label(_ ws: Workspace) -> some View {
        let selected = model.workspace == ws
        switch style {
        case .dots:
            Capsule().fill(.white.opacity(selected ? 1 : 0.4))
                .frame(width: selected ? 18 : 6, height: 6)
                .frame(width: selected ? 28 : 18, height: 20)
        case .icons:
            VStack(spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: ws.symbol)
                    badge(ws)
                }
                .opacity(selected ? 1 : 0.5)
                Circle().fill(.white.opacity(selected ? 1 : 0)).frame(width: 4, height: 4)
            }
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 9).frame(height: 26)
        case .notch, .compact:
            HStack(spacing: 4) {
                Image(systemName: ws.symbol)
                if showNames { Text(ws.title) }
                badge(ws)
            }
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, style == .compact ? 11 : 9).frame(height: style == .compact ? 24 : 22)
            .background {
                if selected {
                    Capsule().fill(.white.opacity(0.18)).matchedGeometryEffect(id: "sel", in: ns)
                }
            }
        }
    }

    @ViewBuilder private func badge(_ ws: Workspace) -> some View {
        let count = ws == .messages ? messages.unreadTotal : ws == .tray ? tray.items.count : 0
        if count > 0 {
            Text("\(count)").font(.system(size: 9, weight: .bold))
                .padding(.horizontal, 5).frame(minWidth: 15, minHeight: 15)
                .background(Color.blue, in: Capsule())
        }
    }
}
