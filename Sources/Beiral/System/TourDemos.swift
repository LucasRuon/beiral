import SwiftUI

/// Animated page demo: SwiftUI drawings with mock data. Does not read real music, files,
/// clipboard contents, or agents.
struct TourDemo: View {
    let page: TourPage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Pause animation when the tour is behind another app.
    @Environment(\.controlActiveState) private var activeState
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || activeState == .inactive)) { context in
            art(TourTime.instant(elapsed: context.date.timeIntervalSince(start), loop: page.loop, still: reduceMotion))
        }
        .frame(width: 560, height: 280)
        .padding(.top, 30)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func art(_ t: Double) -> some View {
        switch page {
        case .welcome: welcome(t)
        case .music: music(t)
        case .agents: agents(t)
        case .clipboard: clipboard(t)
        case .videos: videos(t)
        case .pocket: pocket(t)
        case .nook: nook(t)
        case .prompter: prompter(t)
        case .devices: devices(t)
        case .displays: displays(t)
        case .ready: ready(t)
        case .modules, .appearance, .hud, .permissions: EmptyView()
        }
    }

    /// The pointer moves up to the notch, which opens, then moves away.
    private func welcome(_ t: Double) -> some View {
        let open = TourTime.ease(t, from: 1.4, to: 1.9) - TourTime.ease(t, from: 4.6, to: 5.1)
        let go = TourTime.ease(t, from: 0.2, to: 1.4) - TourTime.ease(t, from: 4.0, to: 4.8)
        return TourScreen {
            TourNotch(open: open, size: CGSize(width: 390, height: 120)) {
                HStack(spacing: 22) {
                    TourMiniPlayer()
                    Divider().frame(height: 56)
                    VStack(spacing: 4) {
                        Text("13").font(.system(size: 30, weight: .bold))
                        Text("June").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .overlay(alignment: .topLeading) {
            TourPointer().offset(x: 420 - 140 * go, y: 230 - 190 * go)
        }
    }

    private func music(_ t: Double) -> some View {
        TourScreen {
            TourNotch(open: 1, size: CGSize(width: 390, height: 170)) {
                VStack(spacing: 14) {
                    HStack(spacing: 14) {
                        TourArtwork(size: 64)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Rain on the roof").font(.system(size: 15, weight: .semibold))
                            Text("Quiet Radio").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        TourEqualizer(t: t)
                    }
                    TourBar(value: 0.2 + 0.6 * t / page.loop, width: 330)
                    HStack(spacing: 34) {
                        Image(systemName: "backward.fill"); Image(systemName: "pause.fill"); Image(systemName: "forward.fill")
                    }
                    .font(.system(size: 19))
                }
                .padding(.horizontal, 30)
            }
        }
    }

    private func agents(_ t: Double) -> some View {
        let asking = t > 1.8
        return TourScreen {
            TourNotch(open: 1, size: CGSize(width: 400, height: asking ? 156 : 112)) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Circle().fill(asking ? Color.orange : .green).frame(width: 8, height: 8)
                        Text("sample-shop").font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Text(asking ? "asks for permission" : "working").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Text(asking ? "$ swift test" : "Reading Cart.swift")
                        .font(.system(size: 12, design: .monospaced))
                    if asking {
                        HStack(spacing: 10) {
                            pill(String(localized: "Allow"), .green.opacity(t > 3.2 ? 0.9 : 0.45))
                            pill(String(localized: "Deny"), .white.opacity(0.16))
                        }
                    } else {
                        TourBar(value: t / 1.8, width: 350)
                    }
                }
                .padding(.horizontal, 26)
            }
        }
    }

    private func pill(_ title: String, _ color: Color) -> some View {
        Text(title).font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 16).padding(.vertical, 5)
            .background(color, in: Capsule())
    }

    /// The Clipboard panel rises from the bottom edge and the second card is selected.
    private func clipboard(_ t: Double) -> some View {
        let up = TourTime.ease(t, from: 0.4, to: 1.0) - TourTime.ease(t, from: 4.2, to: 4.8)
        let cards = [("link", String(localized: "example.com/page")), ("text.alignleft", String(localized: "Monday agenda")), ("paintpalette", "#2F6FED"), ("photo", String(localized: "Image 800 × 600"))]
        return TourScreen {
            VStack {
                Spacer()
                HStack(spacing: 10) {
                    ForEach(Array(cards.enumerated()), id: \.offset) { i, card in
                        VStack(alignment: .leading, spacing: 8) {
                            Image(systemName: card.0).font(.system(size: 14)).foregroundStyle(.tint)
                            Text(card.1).font(.system(size: 11)).lineLimit(2)
                            Spacer(minLength: 0)
                        }
                        .padding(9)
                        .frame(width: 104, height: 96, alignment: .topLeading)
                        .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: i == 1 && t > 2.4 ? 2 : 0))
                    }
                }
                .padding(12)
                .background(.black, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.bottom, 8)
                .offset(y: 140 * (1 - up))
            }
        }
    }

    private func videos(_ t: Double) -> some View {
        let done = TourTime.ease(t, from: 1.6, to: 4.6)
        return TourScreen {
            TourNotch(open: 1, size: CGSize(width: 400, height: 120)) {
                HStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.1))
                        .overlay(Image(systemName: done >= 1 ? "checkmark" : "play.fill").font(.system(size: 18)))
                        .frame(width: 84, height: 54)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Guitar lesson, part 1").font(.system(size: 13, weight: .semibold))
                        if t < 1.4 {
                            HStack(spacing: 10) {
                                Text("Video link").font(.system(size: 11)).foregroundStyle(.secondary)
                                pill(String(localized: "Download"), Color.accentColor.opacity(t > 1.0 ? 1 : 0.6))
                            }
                        } else {
                            TourBar(value: done, width: 220)
                            Text(done >= 1 ? "In Downloads" : "Downloading \(Int(done * 100))%")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, 26)
            }
        }
    }

    /// Drag, shake, and drop into the Basket.
    private func pocket(_ t: Double) -> some View {
        let carry = TourTime.ease(t, from: 0.3, to: 1.4)
        let shaking = t > 1.4 && t < 2.6
        let shake = shaking ? sin((t - 1.4) * 2 * .pi * 3) * 34 : 0
        let shown = TourTime.ease(t, from: 2.3, to: 2.7) - TourTime.ease(t, from: 5.4, to: 5.8)
        let drop = TourTime.ease(t, from: 3.0, to: 3.8)
        let x = 90 + 170 * carry + shake + 90 * drop
        let y = 190 - 70 * carry + 20 * drop
        return TourScreen {
            Color.clear
        }
        .overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                VStack(spacing: 6) {
                    Image(systemName: drop >= 1 ? "doc.richtext.fill" : "tray.and.arrow.down").font(.system(size: 24))
                    Text(drop >= 1 ? "1 file" : "Drop here").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .frame(width: 112, height: 112)
                .background(.black, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 1.5))
                .scaleEffect(0.8 + 0.2 * shown)
                .opacity(shown)
                .offset(x: 328, y: 92)
                Image(systemName: "doc.richtext.fill").font(.system(size: 40)).foregroundStyle(.white)
                    .opacity(drop >= 1 ? 0 : 1)
                    .offset(x: x, y: y)
                TourPointer().offset(x: x + 24, y: y + 28)
            }
        }
    }

    /// Drag a widget from the gallery into the row, which expands.
    private func nook(_ t: Double) -> some View {
        let drag = TourTime.ease(t, from: 1.0, to: 2.6)
        let inside = TourTime.ease(t, from: 2.6, to: 3.0) - TourTime.ease(t, from: 5.4, to: 5.9)
        let x = 250 + 100 * drag
        let y = 190 - 155 * drag
        return TourScreen {
            TourNotch(open: 1, size: CGSize(width: 250 + 90 * inside, height: 96)) {
                HStack(spacing: 14) {
                    tile("music.note")
                    tile("checklist")
                    tile("timer").opacity(inside).frame(width: 66 * inside)
                }
            }
        }
        .overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                HStack(spacing: 14) {
                    tile("calendar")
                    tile("timer").opacity(t < 1.0 ? 1 : 0.25)
                    tile("note.text")
                }
                .offset(x: 171, y: 172)
                if t >= 1.0 && t < 2.8 { tile("timer").offset(x: x - 10, y: y) }
                TourPointer().offset(x: x + 30, y: y + 30)
            }
        }
    }

    private func tile(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 20))
            .frame(width: 66, height: 56)
            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func prompter(_ t: Double) -> some View {
        let lines = [String(localized: "Hi! Today I’ll show the project."), String(localized: "First, the problem."), String(localized: "Then, how we solved it."),
                     String(localized: "Next, an example."), String(localized: "Finally, what comes now."), String(localized: "Thanks for watching.")]
        return TourScreen {
            TourNotch(open: 1, size: CGSize(width: 390, height: 150)) {
                VStack(spacing: 10) {
                    ForEach(lines, id: \.self) { Text($0).font(.system(size: 17, weight: .medium)) }
                }
                .offset(y: 66 - 120 * t / page.loop)
                .frame(width: 340, height: 100)
                .clipped()
                .mask(LinearGradient(colors: [.clear, .black, .black, .clear], startPoint: .top, endPoint: .bottom))
            }
        }
    }

    private func devices(_ t: Double) -> some View {
        let wide = TourTime.ease(t, from: 0.6, to: 1.1) - TourTime.ease(t, from: 4.2, to: 4.7)
        let level = 0.82 * TourTime.ease(t, from: 1.0, to: 2.2)
        return TourScreen {
            HStack {
                Image(systemName: "airpodspro").font(.system(size: 17))
                Spacer()
                ZStack {
                    Circle().stroke(.white.opacity(0.18), lineWidth: 3)
                    Circle().trim(from: 0, to: level).stroke(.green, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 18, height: 18)
            }
            .opacity(wide)
            .padding(.horizontal, 18)
            .frame(width: 130 + 110 * wide, height: 34)
            .background(.black, in: NotchShape(topRadius: 6, bottomRadius: 13))
        }
    }

    /// The same notch on a laptop and a monitor without a cutout.
    private func displays(_ t: Double) -> some View {
        let open = TourTime.ease(t, from: 0.8, to: 1.3) - TourTime.ease(t, from: 3.2, to: 3.7)
        return HStack(alignment: .bottom, spacing: 40) {
            VStack(spacing: 0) {
                TourScreen {
                    TourNotch(open: open, size: CGSize(width: 180, height: 70), closed: CGSize(width: 56, height: 12)) { TourArtwork(size: 34) }
                }
                .frame(width: 240, height: 150)
                Capsule().fill(.white.opacity(0.3)).frame(width: 280, height: 8)
            }
            VStack(spacing: 0) {
                TourScreen {
                    TourNotch(open: open, size: CGSize(width: 180, height: 70), closed: CGSize(width: 56, height: 8)) { TourArtwork(size: 34) }
                }
                .frame(width: 230, height: 150)
                Rectangle().fill(.white.opacity(0.2)).frame(width: 26, height: 26)
                Capsule().fill(.white.opacity(0.3)).frame(width: 90, height: 7)
            }
        }
    }

    private func ready(_ t: Double) -> some View {
        let beat = sin(t / page.loop * 2 * .pi)
        return TourScreen {
            TourNotch(open: 1, size: CGSize(width: 260 + 14 * beat, height: 96 + 6 * beat)) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 34)).foregroundStyle(.green)
            }
        }
    }
}

/// The top of a display, with its own wallpaper and content aligned to the top edge.
struct TourScreen<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.16, green: 0.42, blue: 0.55), Color(red: 0.34, green: 0.30, blue: 0.62),
                                    Color(red: 0.80, green: 0.42, blue: 0.46)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            content
        }
        .foregroundStyle(.white)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// A notch transitioning from closed (`open` 0) to open (1).
private struct TourNotch<Content: View>: View {
    let open: Double
    let size: CGSize
    var closed = CGSize(width: 130, height: 28)
    @ViewBuilder var content: Content

    var body: some View {
        let o = min(max(open, 0), 1)
        content
            .opacity(TourTime.ease(o, from: 0.4, to: 1))
            .frame(width: size.width, height: size.height)
            .frame(width: closed.width + (size.width - closed.width) * o,
                   height: closed.height + (size.height - closed.height) * o)
            .background(.black)
            .clipShape(NotchShape(topRadius: 6 + 4 * o, bottomRadius: 10 + 16 * o))
    }
}

private struct TourArtwork: View {
    var size: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: size / 5, style: .continuous)
            .fill(LinearGradient(colors: [.mint, .blue], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay { Image(systemName: "music.note").font(.system(size: size * 0.45)) }
    }
}

struct TourMiniPlayer: View {
    var body: some View {
        HStack(spacing: 12) {
            TourArtwork(size: 52)
            VStack(alignment: .leading, spacing: 5) {
                Text("Rain on the roof").font(.system(size: 12, weight: .semibold))
                HStack(spacing: 14) {
                    Image(systemName: "backward.fill"); Image(systemName: "pause.fill"); Image(systemName: "forward.fill")
                }
                .font(.system(size: 13))
            }
        }
        .foregroundStyle(.white)
    }
}

struct TourBar: View {
    let value: Double
    let width: CGFloat
    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.2))
            Capsule().fill(.white).frame(width: width * min(max(value, 0), 1))
        }
        .frame(width: width, height: 5)
    }
}

private struct TourEqualizer: View {
    let t: Double
    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<5, id: \.self) { i in
                // Integer multiples of the 4 s loop: no jump when it repeats.
                Capsule().frame(width: 3, height: 7 + 17 * abs(sin(t * .pi * Double(i % 3 + 3) / 4 + Double(i))))
            }
        }
        .frame(height: 24)
    }
}

private struct TourPointer: View {
    var body: some View {
        Image(systemName: "cursorarrow").font(.system(size: 24, weight: .semibold))
            .foregroundStyle(.white).shadow(color: .black.opacity(0.7), radius: 2)
    }
}
