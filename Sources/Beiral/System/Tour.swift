import SwiftUI

/// As páginas do tour de boas-vindas. Textos e demonstrações são daqui.
enum TourPage: Int, CaseIterable, Identifiable {
    case welcome, modules, music, agents, clipboard, videos, pocket, nook, prompter, devices, displays, appearance, hud, permissions, ready
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .welcome: String(localized: "This is Beiral")
        case .modules: String(localized: "Use what you want")
        case .music: String(localized: "Music without leaving what you’re doing")
        case .agents: String(localized: "Follow your agents")
        case .clipboard: String(localized: "What you copied stays at hand")
        case .videos: String(localized: "Video from a copied link")
        case .pocket: String(localized: "Shake to open a Basket")
        case .nook: String(localized: "Build your Home")
        case .prompter: String(localized: "Script close to the camera")
        case .devices: String(localized: "Headphones and battery at a glance")
        case .displays: String(localized: "Also on displays without a notch")
        case .appearance: String(localized: "Black or glass")
        case .hud: String(localized: "Volume and brightness in the notch")
        case .permissions: String(localized: "Permissions, only if you want")
        case .ready: String(localized: "All set")
        }
    }

    var text: String {
        switch self {
        case .welcome:
            String(localized: "Music, files, widgets and notices at the top of the screen. Move the pointer to the middle of the top edge to open. The app lives in the menu bar.")
        case .modules:
            String(localized: "Shelf, clipboard and capture came from Ledge, Prancheta and Printou. Turn off what you won’t use; you can change it later in Settings > Modules.")
        case .music:
            String(localized: "Artwork, controls and progress bar in Home, with whatever is playing on the Mac. Synced lyrics are optional: turned on in Settings > Music, they send title, artist, album and duration to LRCLIB.")
        case .agents:
            String(localized: "Claude Code, Codex and others appear while they work. Where the agent allows, you approve or deny from the notch. First, install the hooks in Settings > Agents; nothing is changed without your click.")
        case .clipboard:
            String(localized: "A shortcut raises the history’s Clipboard panel, with search and filters. Click a card to paste into the app you were in. Items marked as hidden, like password manager passwords, aren’t kept.")
        case .videos:
            String(localized: "Copy a video link and the Shelf offers to download it. The file goes to the Downloads folder, or the one you choose, ready to drag.")
        case .pocket:
            String(localized: "While dragging a file, shake the mouse: a Basket appears near the pointer. Keep it there, send it by AirDrop or convert it, and drag it to its destination whenever you like.")
        case .nook:
            String(localized: "Right-click the notch and choose Edit Workspace. Drag widgets in, change their order or drag them out to remove.")
        case .prompter:
            String(localized: "Prompter shows the script just below the camera, scrolling at the speed you choose or following your voice, recognized on your Mac.")
        case .devices:
            String(localized: "When you connect the charger, the closed notch shows the battery. The headphones notice comes off by default: when you turn it on, macOS asks for Bluetooth, and their battery appears when it is reported.")
        case .displays:
            String(localized: "External monitors and Macs without a notch get one at the top of the screen. Choose which displays show it in Settings > Displays.")
        case .appearance:
            String(localized: "Classic is black, like the camera. Glass lets the wallpaper show through. The switch applies right away and can be undone in Settings > Appearance.")
        case .hud:
            String(localized: "Classic opens a bar below the notch; Inline uses the sides, at camera height. To hide the macOS notice itself, turn on the option in Settings > HUD.")
        case .permissions:
            String(localized: "Each one only unlocks the feature described, and macOS only asks when you click. You can skip and decide later in Settings > Permissions.")
        case .ready:
            String(localized: "Beiral collects no usage data and has no account or server. To see this tour again: Settings > Permissions.")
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
        .accessibilityLabel("Page \(page.rawValue + 1) of \(TourPage.allCases.count)")
    }

    private var buttons: some View {
        HStack {
            Button("Back") { go(to: page.moved(by: -1)) }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .opacity(page.isFirst ? 0 : 1)
                .disabled(page.isFirst)
                .frame(width: 130, alignment: .leading)
            Spacer()
            Button {
                if page.isLast { close() } else { go(to: page.moved(by: 1)) }
            } label: {
                Text(page.isLast ? "Get Started" : "Continue").frame(minWidth: 150)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            Spacer()
            Button("Skip Tour") { close() }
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
            Button("Open Agent Settings") { SettingsWindowController.shared.show(page: .agents) }
        case .clipboard:
            if clipboard {
                Button("Open Clipboard (\(ShortcutAction.clipboard.label))") { ClipShelfController.shared.show() }
            } else {
                Text("The history is off in Settings > Clipboard.").font(.callout).foregroundStyle(.orange)
            }
        case .devices:
            if activities && headphones {
                Text("The headphones notice is on.").font(.callout).foregroundStyle(.secondary)
            } else {
                Button("Turn On Headphones Notice") { AppPermission.bluetooth.request() }
            }
        case .hud:
            if !hud {
                Text("The HUD in the notch is off in Settings > HUD.").font(.callout).foregroundStyle(.orange)
            }
        case .videos:
            if VideoDownloader.ytdlp == nil {
                Text("Requires yt-dlp, which isn’t installed on this Mac.").font(.callout).foregroundStyle(.orange)
            }
        case .prompter:
            if prompter {
                Button("Open Scripts") { AppWindowController.showScripts() }
            } else {
                Button("Turn On Prompter") { prompter = true; revision += 1 }
            }
        case .ready:
            VStack(alignment: .leading, spacing: 8) {
                LoginItemRows()
                Toggle("Notify me when there is a new version (checks GitHub)", isOn: $updates)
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
