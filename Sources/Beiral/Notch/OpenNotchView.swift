import SwiftUI

/// Open notch: header at notch height (area menu on the left, actions on the right) and area content.
struct OpenNotchView: View {
    @EnvironmentObject var model: NotchModel
    @AppStorage(Pref.roundButtons) private var round = false
    @AppStorage(Tunable.contentMargin.key) private var margin = Tunable.contentMargin.standard
    @AppStorage(Pref.menuStyle) private var menuStyle = MenuStyle.notch.rawValue
    @AppStorage(Pref.showWorkspaceMenu) private var showMenu = true

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: headerHeight)
            areas
        }
        .foregroundStyle(.white)
        // Dropping files (including promised files) anywhere on the open notch leads to the Shelf.
        .onDrop(of: TrayDrop.notchTypes, isTargeted: nil) { providers in
            guard AppModule.tray.isOn() else { return false }
            TrayStore.shared.add(providers: providers)
            withAnimation(NotchModel.areaAnimation) { model.open(showing: .tray) }
            return true
        }
    }

    private var header: some View {
        HStack {
            if showMenu && menuStyle == MenuStyle.notch.rawValue {
                // Use its measured intrinsic size: the notch cannot shrink below the menu's required width.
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
        .help("Notch locked open. Click or ⌘L to release.")
    }

    private var settingsButton: some View {
        Button { SettingsWindowController.shared.show() } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: round ? 24 : 28, height: 24)
                .background(.white.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Settings")
    }

    private var headerHeight: CGFloat { max(model.geometry.notchSize.height, 30) }

    /// Each area keeps its own size while the notch goes from one to the other, so nothing is laid out again on the way.
    private var areas: some View {
        ZStack(alignment: .top) {
            let ws = model.workspace
            area(ws)
                .padding(.horizontal, margin + 10)
                .padding(.bottom, margin + 4)
                .padding(.top, 6)
                .frame(width: model.openWidth(for: ws), height: model.openHeight(for: ws) - headerHeight)
                .id(ws)
                .transition(NotchMotion.areaContent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(NotchModel.areaAnimation, value: model.workspace)
    }

    @ViewBuilder private func area(_ ws: Workspace) -> some View {
        switch ws {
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

/// The menu outside the notch, in a black capsule.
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

/// Area icons (or dots), in all four styles.
struct WorkspaceMenu: View {
    var style = MenuStyle.notch
    @EnvironmentObject var model: NotchModel
    @AppStorage(Pref.showWorkspaceNames) private var showNames = false
    @Namespace private var ns
    @ObservedObject private var tray = TrayStore.shared
    @ObservedObject private var messages = MessagesStore.shared
    @ObservedObject private var nook = NookStore.shared
    @AppStorage(Pref.widgetsRevision) private var revision = 0
    // Enabling or disabling an area in Settings redraws the menu immediately.
    @AppStorage(Pref.musicArea) private var musicArea = true
    @AppStorage(Pref.calendarArea) private var calendarArea = true
    @AppStorage(Pref.captureArea) private var captureArea = true
    @AppStorage(Pref.trayModule) private var trayModule = true
    @AppStorage(Pref.captureModule) private var captureModule = true
    @AppStorage(Pref.messages) private var messagesModule = true
    @AppStorage(Pref.agents) private var agentsModule = true

    /// Widgets appears only when an enabled widget is outside the Home row.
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
                Button { withAnimation(NotchModel.areaAnimation) { model.workspace = ws } } label: {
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
