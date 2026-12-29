import SwiftUI

enum NotchGlass {
    /// How much black to add to the glass. Never zero: white text needs a background over light pages.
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
            // Island: round all four corners (a capsule when closed).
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
                    // Final size from the first frame: the shape reveals the content instead of squeezing it.
                    OpenNotchView()
                        .frame(width: model.openSize.width, height: model.openSize.height)
                        .transition(NotchMotion.openContent)
                        // Without its own level, a view on its way out is drawn behind the background and just vanishes.
                        .zIndex(1)
                } else {
                    ClosedNotchView()
                        .environment(\.notchModel, model)
                        .transition(NotchMotion.closedContent)
                        .zIndex(1)
                }
            }
            .frame(width: model.currentSize.width, height: model.currentSize.height, alignment: .top)
            .clipShape(shape)
            // Glass lets the light through, so its shadow comes from the drawing itself. The black notch casts it from
            // the shape alone: blurring the whole content on every frame is expensive.
            .shadow(color: .black.opacity(model.isOpen && style == .glass ? 0.45 : 0), radius: 18, y: 8)
            .background {
                if style != .glass {
                    shape.fill(.black)
                        .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
                        .opacity(model.isOpen ? 1 : 0)
                }
            }
            .scaleEffect(model.hoveringClosed && !model.isOpen ? 1.04 : 1, anchor: .top)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: model.hoveringClosed)
            .animation(.spring(response: 0.34, dampingFraction: 0.82), value: model.peek != nil)
            // Width changes with the area, regardless of the trigger (menu, shortcut, drag), and with the lock or HUD. Height
            // does too: Calendar grows with events.
            .animation(model.isPreviewing && model.isOpen ? .smooth(duration: 0.15) : NotchModel.areaAnimation, value: model.openSize)
            .contentShape(shape)
            .modifier(NookFrame(id: .notch))
            .onTapGesture { if !model.isOpen { model.openFromClosed() } }
            .contextMenu {
                if !model.isFullscreen {
                    Button("Edit Workspace…") { model.editNook() }
                    Button(model.isLocked ? "Unlock the Notch (⌘L)" : "Keep the Notch Open (⌘L)") { model.onToggleLock?() }
                }
                if case .available(let version) = UpdateChecker.shared.state {
                    Button("Version \(version) Available…") { SettingsWindowController.shared.show(page: .about) }
                }
                Button("Settings…") { SettingsWindowController.shared.show() }
                Divider()
                Button("Quit Beiral") { NSApp.terminate(nil) }
            }
            if model.showsFloatingMenu {
                FloatingMenu()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { model.floatingMenuWidth = $0 }
                    .padding(.top, 8)
                    .transition(NotchMotion.menu)
            }
            if model.isEditingNook {
                NookGallery()
                    .transition(.opacity.animation(.easeOut(duration: 0.2 * speed)))
            }
            Spacer(minLength: 0)
        }
        .padding(.top, model.geometry.topGap)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Behind the notch: the droplet emerges from inside it and returns inside.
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

    /// Handle opacity (1 for the regular notch).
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

    /// The black never leaves: with glass, it only clears to reveal it. Swapping one for the other would leave the black
    /// at its old size in the middle of the animation.
    private var background: some View {
        let showsGlass = model.isOpen && style == .glass
        return ZStack {
            if showsGlass {
                Rectangle().fill(.clear)
                    .glassEffect(.regular.tint(.black.opacity(NotchGlass.tint(level: glassLevel))), in: shape)
            }
            Rectangle().fill(.black.opacity(showsGlass ? 0 : fill))
        }
    }
}
