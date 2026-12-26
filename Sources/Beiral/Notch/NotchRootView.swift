import SwiftUI

enum NotchGlass {
    /// Quanto de preto vai no vidro. Nunca zero: o texto branco precisa de fundo sobre páginas claras.
    static func tint(level: Double) -> Double { max(1 - level, 0.08) }
}

struct NotchRootView: View {
    @EnvironmentObject var model: NotchModel
    @AppStorage(Pref.style) private var styleRaw = NotchStyle.classic.rawValue

    private var style: NotchStyle { NotchStyle(rawValue: styleRaw) ?? .classic }
    @AppStorage(Tunable.glassLevel.key) private var glassLevel = Tunable.glassLevel.standard
    @AppStorage(Pref.handleTransparent) private var handleTransparent = false
    @AppStorage(Pref.handleOnHover) private var handleOnHover = false

    private var shape: AnyShape {
        if model.isIdleHandle {
            let r = model.currentSize.height
            return model.geometry.isIsland
                ? AnyShape(Capsule())
                : AnyShape(UnevenRoundedRectangle(bottomLeadingRadius: r, bottomTrailingRadius: r, style: .continuous))
        }
        if model.geometry.isIsland {
            // Ilha: cantos redondos nos quatro lados (cápsula quando fechada).
            let r = model.isOpen ? 34 : min(model.currentSize.height / 2, 22)
            return AnyShape(RoundedRectangle(cornerRadius: r, style: .continuous))
        }
        return model.isOpen
            ? AnyShape(NotchShape(topRadius: 14, bottomRadius: 32))
            : AnyShape(NotchShape(topRadius: NotchShape.closedTopRadius, bottomRadius: 12))
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                background
                if model.isOpen {
                    OpenNotchView()
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.92, anchor: .top))
                                .animation(.easeOut(duration: 0.22 * speed).delay(0.06 * speed)),
                            removal: .opacity.animation(.easeIn(duration: 0.1 * speed))))
                } else {
                    ClosedNotchView()
                        .environment(\.notchModel, model)
                        .transition(.opacity.animation(.easeInOut(duration: 0.15)))
                }
            }
            .frame(width: model.currentSize.width, height: model.currentSize.height)
            .clipShape(shape)
            .shadow(color: .black.opacity(model.isOpen ? 0.45 : 0), radius: 18, y: 8)
            .scaleEffect(model.hoveringClosed && !model.isOpen ? 1.04 : 1, anchor: .top)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: model.hoveringClosed)
            .animation(.spring(response: 0.34, dampingFraction: 0.82), value: model.peek != nil)
            // A largura muda com a área, venha a troca de onde vier (menu, atalho, arrasto), e com o cadeado ou o HUD.
            // A altura também: o Calendário cresce com os eventos.
            .animation(model.isPreviewing && model.isOpen ? .smooth(duration: 0.15) : NotchModel.openAnimation, value: model.openSize)
            .contentShape(shape)
            .modifier(NookFrame(id: .notch))
            .onTapGesture { if !model.isOpen { model.openFromClosed() } }
            .contextMenu {
                if !model.isFullscreen {
                    Button("Editar espaço de trabalho…") { model.editNook() }
                    Button(model.isLocked ? "Desbloquear o notch (⌘L)" : "Bloquear o notch aberto (⌘L)") { model.onToggleLock?() }
                }
                if case .available(let version) = UpdateChecker.shared.state {
                    Button("Versão \(version) disponível…") { SettingsWindowController.shared.show(page: .about) }
                }
                Button("Ajustes…") { SettingsWindowController.shared.show() }
                Divider()
                Button("Sair do Beiral") { NSApp.terminate(nil) }
            }
            if model.showsFloatingMenu {
                FloatingMenu()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { model.floatingMenuWidth = $0 }
                    .padding(.top, 8)
                    .transition(.opacity.combined(with: .offset(y: -8)).animation(.easeOut(duration: 0.2 * speed)))
            }
            if model.isEditingNook {
                NookGallery()
                    .transition(.opacity.animation(.easeOut(duration: 0.2 * speed)))
            }
            Spacer(minLength: 0)
        }
        .padding(.top, model.geometry.topGap)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Atrás do notch: a gota sai de dentro dele e volta para dentro.
        .background(alignment: .top) {
            LiquidBubble(content: model.bubble, key: model.bubbleKey, metrics: bubbleMetrics) {
                if case .activity(let a) = model.bubble, a.kind == .trayFiles { model.open(showing: .tray) } else { model.openFromClosed(onBubble: true) }
            }
                .padding(.top, model.geometry.topGap)
        }
        .modifier(NookEditing())
        .opacity(model.isHidden ? 0 : 1)
        .animation(.easeOut(duration: 0.25), value: model.isHidden)
        .modifier(NotchScaled(scale: model.geometry.scale))
    }

    private var speed: Double { Preferences.animationSpeed.factor }

    /// Opacidade da alça (1 para o notch de sempre).
    private var fill: Double {
        guard model.isIdleHandle else { return 1 }
        if Preferences.emptyNotch == .hidden || (handleOnHover && !model.hoveringClosed) { return 0 }
        return handleTransparent ? 0.35 : 1
    }

    private var bubbleMetrics: LiquidMetrics {
        LiquidMetrics(halfWidth: model.closedSize.width / 2, notchHeight: model.geometry.notchSize.height,
                      diameter: ActivityLayout.bubbleDiameter(notch: model.geometry.notchSize),
                      gap: ActivityLayout.bubbleGap, inset: model.geometry.isIsland ? 0 : NotchShape.closedTopRadius)
    }

    @ViewBuilder private var background: some View {
        if model.isOpen && style == .glass {
            Rectangle().fill(.clear)
                .glassEffect(.regular.tint(.black.opacity(NotchGlass.tint(level: glassLevel))), in: shape)
        } else {
            Rectangle().fill(.black.opacity(fill))
        }
    }
}
