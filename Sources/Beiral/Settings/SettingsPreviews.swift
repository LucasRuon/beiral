import AppKit
import SwiftUI

/// Settings previews: a slice of the screen top with the notch and sample data. HUD and activities use app views;
/// music, the open notch, and the bubble use simplified drawings. Nothing reads music, messages, or preferences
/// outside the preview itself.
struct PreviewStage<Content: View>: View {
    var height: CGFloat = 96
    @ViewBuilder var content: Content

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.20, green: 0.33, blue: 0.62), Color(red: 0.55, green: 0.33, blue: 0.62),
                                    Color(red: 0.91, green: 0.55, blue: 0.42)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            content
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .environment(\.colorScheme, .dark)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private enum PreviewNotch {
    static let size = CGSize(width: 150, height: 30)
}

/// Black background shaped like the closed notch or island.
private struct ClosedShell<Content: View>: View {
    let size: CGSize
    var island = false
    @ViewBuilder var content: Content

    private var shape: AnyShape {
        island ? AnyShape(RoundedRectangle(cornerRadius: min(size.height / 2, 20), style: .continuous))
               : AnyShape(NotchShape(topRadius: NotchShape.closedTopRadius, bottomRadius: 12))
    }

    var body: some View {
        content
            .frame(width: size.width, height: size.height)
            .background(.black)
            .clipShape(shape)
            .padding(.top, island ? 6 : 0)
    }
}

private struct SampleArtwork: View {
    var size: CGFloat
    var radius: Double? = nil
    var body: some View {
        RoundedRectangle(cornerRadius: radius ?? size / 5, style: .continuous)
            .fill(LinearGradient(colors: [.pink, .orange], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay { Image(systemName: "music.note").font(.system(size: size * 0.5)).foregroundStyle(.white) }
    }
}

private struct SampleBars: View {
    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array([0.45, 0.9, 0.6, 0.75].enumerated()), id: \.offset) { _, h in
                Capsule().fill(.white).frame(width: 2.5, height: 13 * h)
            }
        }
        .frame(width: 16, height: 13)
    }
}

/// Closed notch with music, in both styles.
struct ClosedStylePreview: View {
    let style: ClosedStyle

    var body: some View {
        let notch = PreviewNotch.size
        PreviewStage(height: 56) {
            if style == .inline {
                ClosedShell(size: CGSize(width: notch.width + 2 * 120, height: notch.height)) {
                    InlineRow(notchWidth: notch.width) {
                        SampleArtwork(size: 20)
                        Text("Watercolor").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    } trailing: {
                        Text("Pencil stub").font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        SampleBars()
                    }
                }
            } else {
                ClosedShell(size: CGSize(width: notch.width + 76, height: notch.height)) {
                    HStack {
                        SampleArtwork(size: 20)
                        Spacer()
                        SampleBars()
                    }
                    .padding(.horizontal, 13)
                }
            }
        }
    }
}

/// Miniature open notch to compare Classic and Glass.
struct OpenStylePreview: View {
    let style: NotchStyle
    var glass = Tunable.glassLevel.standard
    private let size = CGSize(width: 380, height: 124)

    var body: some View {
        let shape = NotchShape(topRadius: 10, bottomRadius: 22)
        PreviewStage(height: 148) {
            VStack(spacing: 8) {
                HStack {
                    HStack(spacing: 10) {
                        ForEach(["house.fill", "tray.fill", "square.grid.2x2.fill", "message.fill"], id: \.self) {
                            Image(systemName: $0)
                        }
                    }
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 8).frame(height: 18)
                    .background(.white.opacity(0.12), in: Capsule())
                    Spacer()
                    Image(systemName: "gearshape.fill").font(.system(size: 10))
                }
                .padding(.horizontal, 20)
                // The Home row: player, calendar, and to-dos.
                HStack(spacing: 8) {
                    card(width: 168) {
                        HStack(spacing: 8) {
                            SampleArtwork(size: 48)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Watercolor").font(.system(size: 11, weight: .semibold))
                                Text("Pencil stub").font(.system(size: 10)).foregroundStyle(.white.opacity(0.7))
                                HStack(spacing: 10) {
                                    Image(systemName: "backward.fill")
                                    Image(systemName: "pause.fill")
                                    Image(systemName: "forward.fill")
                                }
                                .font(.system(size: 10))
                            }
                        }
                    }
                    card(width: 62) {
                        VStack(spacing: 0) {
                            Text("WED").font(.system(size: 9, weight: .bold)).foregroundStyle(.red)
                            Text("23").font(.system(size: 26, weight: .light))
                        }
                    }
                    card(width: 96) {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach([String(localized: "Water"), String(localized: "Call")], id: \.self) { Label($0, systemImage: "circle") }
                        }
                        .font(.system(size: 10))
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(.top, 5)
            .frame(width: size.width, height: size.height, alignment: .top)
            .background {
                if style == .glass {
                    Rectangle().fill(.clear).glassEffect(.regular.tint(.black.opacity(NotchGlass.tint(level: glass))), in: shape)
                } else {
                    Rectangle().fill(.black)
                }
            }
            .clipShape(shape)
            .shadow(color: .black.opacity(0.4), radius: 10, y: 5)
        }
    }

    private func card<C: View>(width: CGFloat, @ViewBuilder _ content: () -> C) -> some View {
        content()
            .frame(width: width, height: 68)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// The volume HUD as it will appear.
struct HUDPreview: View {
    let style: HUDStyle
    let labels: Bool

    var body: some View {
        let notch = PreviewNotch.size
        let size = HUDLayout.size(notch: notch, style: style, labels: labels)
        // Inline with names is wider than the page: scale the whole preview down.
        let scale = min(1, 420 / size.width)
        PreviewStage(height: 84) {
            ClosedShell(size: size) {
                HUDView(event: HUDEvent(kind: .volume, value: 0.62), notchSize: notch, style: style, labels: labels)
            }
            .scaleEffect(scale, anchor: .top)
        }
    }
}

/// An activity in the closed notch, with or without the second bubble.
struct ActivityPreview: View {
    let activity: LiveActivity
    let style: ClosedStyle
    var bubble = false

    var body: some View {
        let notch = PreviewNotch.size
        let size = ActivityLayout.size(notch: notch, activity: activity, style: style)
        let scale = min(1, 390 / size.width)
        let diameter = ActivityLayout.bubbleDiameter(notch: notch)
        PreviewStage(height: max(56, size.height * scale + 10)) {
            ClosedShell(size: size) {
                ActivityView(activity: activity, notchSize: notch, style: style)
            }
            .overlay(alignment: .trailing) {
                if bubble {
                    Circle().fill(.black)
                        .frame(width: diameter, height: diameter)
                        .overlay { SampleArtwork(size: diameter - 10) }
                        .offset(x: diameter + ActivityLayout.bubbleGap)
                }
            }
            .scaleEffect(scale, anchor: .top)
        }
    }

    static var battery: LiveActivity {
        LiveActivity(id: "preview", kind: .battery, symbol: "bolt.fill", tint: .green, title: String(localized: "Charging"),
                     detail: "64%", progress: 0.64, priority: 0)
    }

    /// Uses the active download's id so the drawing follows the selected style.
    static var download: LiveActivity {
        LiveActivity(id: "download", kind: .download, symbol: "arrow.down.circle.fill", tint: .cyan, title: String(localized: "report.pdf"),
                     detail: "62%", progress: 0.62, priority: 0, eta: "12 s")
    }

    static func message(hidden: Bool, style: MessageStyle) -> LiveActivity {
        var a = MessagesStore.activity(title: String(localized: "Ana"), text: String(localized: "I’ll be there in 5 min"), hidden: hidden, style: style,
                                       notice: MessageNotice(chat: -1, handle: ""))
        a.priority = 0
        return a
    }
}

/// Closed notch with sample artwork and the selected visualization, without listening to audio.
struct VisualizationPreview: View {
    let visual: MusicVisual
    let radius: Double
    let gif: NSImage?

    var body: some View {
        let notch = PreviewNotch.size
        let shown = visual == .gif && gif == nil ? MusicVisual.bars : visual
        let size = shown.size(notchHeight: notch.height)
        PreviewStage(height: 56) {
            ClosedShell(size: CGSize(width: notch.width + 2 * (notch.height + 12), height: notch.height)) {
                HStack(spacing: 0) {
                    SampleArtwork(size: notch.height - 10, radius: radius).padding(.leading, 12)
                    Spacer(minLength: 0)
                    Group {
                        if shown == .gif, let gif {
                            GIFView(image: gif, isPlaying: true)
                        } else {
                            MusicBars(isPlaying: true, style: shown, sample: true)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .padding(.trailing, 14)
                }
            }
        }
    }
}

/// A cutout attached to the edge or a floating island.
struct IslandPreview: View {
    let island: Bool
    var body: some View {
        PreviewStage(height: 52) { ClosedShell(size: PreviewNotch.size, island: island) { Color.clear } }
    }
}
