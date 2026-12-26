import SwiftUI

/// What replaces the player.
enum PlayerPanel { case upcoming, output, lyrics }

struct MediaPlayerView: View {
    @EnvironmentObject var media: NowPlayingService
    @ObservedObject private var lyrics = LyricsService.shared
    @AppStorage(Pref.lyrics) private var lyricsOn = false
    @AppStorage(Pref.playerAction) private var actionRaw = PlayerAction.shuffle.rawValue
    @AppStorage(Pref.playerLayout) private var layout = PlayerLayout.expanded.rawValue
    @Binding var panel: PlayerPanel?
    /// In the Home row: smaller artwork and controls.
    var compact = false
    var swipeToSkip = true
    /// Brief shift of the artwork and title when a gesture changes tracks.
    @State private var nudge: CGFloat = 0

    var body: some View {
        Group {
            if media.track == nil { OpenPlayerInvite { show(.output) } } else { player }
        }
        .padding(compact ? 10 : 12)
        .frame(maxHeight: .infinity)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .background(SwipeCatcher(onSwipe: swipe))
        .gesture(DragGesture(minimumDistance: 24).onEnded { v in
            // Mouse dragging also changes tracks (only gestures that are more horizontal than vertical).
            guard swipeToSkip, abs(v.translation.width) > 60, abs(v.translation.width) > abs(v.translation.height) * 1.5 else { return }
            swipe(v.translation.width < 0 ? .next : .previous)
        })
        // Query only while visible: fetching lyrics sends data off the Mac, and the extra button state uses Apple Events.
        .onAppear { lyrics.load(lyricsOn ? media.track : nil, from: media.source) }
        .onChange(of: media.track) { _, t in lyrics.load(lyricsOn ? t : nil, from: media.source) }
        .onChange(of: lyricsOn) { _, on in lyrics.load(on ? media.track : nil, from: media.source) }
        .task(id: ActionKey(source: media.source, track: media.track, action: actionRaw)) { media.refreshAction() }
    }

    private var player: some View {
        HStack(spacing: compact ? 10 : 14) {
            ArtworkView(image: media.artwork, cornerRadius: 14)
                .frame(width: compact ? 92 : 112, height: compact ? 92 : 112)
                .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
                .overlay(alignment: .bottomTrailing) {
                    if layout != PlayerLayout.standard.rawValue, let icon = media.source?.icon {
                        Image(nsImage: icon).resizable().frame(width: 26, height: 26).offset(x: 6, y: 6)
                    }
                }
                .offset(x: nudge)
                .onTapGesture { media.openSourceApp() }

            VStack(alignment: .leading, spacing: 6) {
                if let track = media.track {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 1) {
                            MarqueeText(text: track.title, font: .system(size: 15, weight: .semibold))
                            MarqueeText(text: track.artist, font: .system(size: 13), color: .secondary)
                        }
                        .offset(x: nudge)
                        Spacer(minLength: 4)
                        if lyricsOn, lyrics.state.lines != nil {
                            SmallButton(label: "L", help: String(localized: "Lyrics")) { show(.lyrics) }.padding(.top, 1)
                        }
                        if media.source?.isAppleMusic == true {
                            SmallButton(symbol: "list.bullet", help: String(localized: "Up Next")) { show(.upcoming) }.padding(.top, 1)
                        }
                        MusicBars(isPlaying: media.isPlaying).frame(width: 18, height: 16).padding(.top, 3)
                    }
                    if layout != PlayerLayout.standard.rawValue { ProgressRow(duration: track.duration) }
                }
                PlaybackControls(spacing: compact ? 2 : 16, compact: compact) { show(.output) }
            }
        }
    }

    /// Everything that makes `NowPlayingService` forget the button state (including artist and album, which some
    /// players publish after the title).
    private struct ActionKey: Equatable {
        var source: NowPlayingService.Source?
        var track: NowPlayingService.Track?
        var action: String
    }

    private func show(_ p: PlayerPanel) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { panel = p }
    }

    private func swipe(_ dir: SwipeDirection) {
        guard swipeToSkip, Preferences.gesturesHorizontal, media.track != nil else { return }
        // `dir` arrives without inversion applied: fingers moving left = next.
        let dir: SwipeDirection = Preferences.gesturesInvert ? (dir == .next ? .previous : .next) : dir
        if dir == .next { media.next() } else { media.previous() }
        let push: CGFloat = dir == .next ? -14 : 14
        withAnimation(.easeOut(duration: 0.1)) { nudge = push }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.6).delay(0.1)) { nudge = 0 }
    }
}

enum SwipeDirection { case next, previous }

/// When nothing is playing, the player becomes an invitation to open one.
struct OpenPlayerInvite: View {
    @AppStorage(Pref.mediaSource) private var sourceRaw = MediaSource.system.rawValue

    private var source: MediaSource { MediaSource(rawValue: sourceRaw) ?? .system }
    /// Audio output switching remains available before playback starts.
    let onOutput: () -> Void

    var body: some View {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.inviteApp.rawValue)
        VStack(spacing: 8) {
            VStack(spacing: 2) {
                Text("Nothing playing").font(.system(size: 12)).foregroundStyle(.secondary)
                // Source pinned to an app not installed on the Mac: nothing to offer.
                Text(url != nil || source.invitesYouTube ? "Want to open one?" : "\(source.inviteApp.appName) isn’t installed")
                    .font(.system(size: 15, weight: .semibold)).multilineTextAlignment(.center)
            }
            HStack(spacing: 14) {
                if let url {
                    InviteButton(help: String(localized: "Open \(source.inviteApp.appName)")) {
                        NSWorkspace.shared.openApplication(at: url, configuration: .init())
                    } label: {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 40, height: 40)
                    }
                }
                if source.invitesYouTube {
                    InviteButton(help: String(localized: "Open YouTube in the browser")) {
                        NSWorkspace.shared.open(URL(string: "https://www.youtube.com")!)
                    } label: {
                        Image(systemName: "play.rectangle.fill").symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .red).font(.system(size: 30))
                            .frame(width: 44, height: 40)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomTrailing) {
            Button(action: onOutput) {
                Image(systemName: "airplayaudio").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Audio output")
            .padding(4)
        }
    }
}

private struct InviteButton<Label: View>: View {
    let help: String
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            label.padding(4)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(hover ? 0.14 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Detect two-finger trackpad swipes over the view (without stealing clicks).
private struct SwipeCatcher: NSViewRepresentable {
    let onSwipe: (SwipeDirection) -> Void
    func makeNSView(context: Context) -> CatcherView { CatcherView() }
    func updateNSView(_ v: CatcherView, context: Context) { v.onSwipe = onSwipe }

    final class CatcherView: NSView {
        var onSwipe: ((SwipeDirection) -> Void)?
        private var monitor: Any?
        private var swipes = SwipeRecognizer()

        override func viewDidMoveToWindow() {
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                self?.handle(e)
                return e
            }
        }

        deinit { if let m = monitor { NSEvent.removeMonitor(m) } }

        private func handle(_ e: NSEvent) {
            guard let w = window, e.window === w, e.hasPreciseScrollingDeltas else { return }
            let p = convert(e.locationInWindow, from: nil)
            guard bounds.contains(p) else { return }
            let swipe = swipes.feed(dx: e.scrollingDeltaX, dy: e.scrollingDeltaY, inverted: e.isDirectionInvertedFromDevice,
                                    began: e.phase.contains(.began), ended: e.phase.contains(.ended) || e.phase.contains(.cancelled),
                                    momentum: !e.momentumPhase.isEmpty, at: e.timestamp)
            if swipe == .left { onSwipe?(.next) } else if swipe == .right { onSwipe?(.previous) }
        }
    }
}

/// Single-line text that scrolls slowly when it does not fit, with faded edges.
struct MarqueeText: View {
    let text: String
    let font: Font
    var color: Color = .primary
    /// Text alignment when it fits in full.
    var alignment: Alignment = .leading
    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var start = Date()

    private let speed: Double = 32   // points per second
    private let pause: Double = 1.6

    var body: some View {
        let overflow = max(textWidth - containerWidth, 0)
        let scrolls = overflow > 1
        ZStack(alignment: .leading) {
            // Invisible measurement: provides single-line height and text width.
            Text(text).font(font).lineLimit(1).fixedSize().hidden()
                .background(GeometryReader { g in Color.clear.onAppear { textWidth = g.size.width }
                    .onChange(of: g.size.width) { _, w in textWidth = w } })
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !scrolls)) { ctx in
                Text(text).font(font).foregroundStyle(color).lineLimit(1).fixedSize()
                    .offset(x: scrolls ? -Self.offset(ctx.date.timeIntervalSince(start), overflow: overflow, speed: speed, pause: pause) : 0)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: scrolls ? .leading : alignment)   // minWidth 0: long titles scroll instead of overflowing the card
        .background(GeometryReader { g in Color.clear.onAppear { containerWidth = g.size.width }
            .onChange(of: g.size.width) { _, w in containerWidth = w } })
        .clipped()
        .mask(
            HStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: scrolls ? 8 : 0)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: scrolls ? 12 : 0)
            }
        )
        .onChange(of: text) { _, _ in start = Date() }
    }

    /// Back and forth: pause, scroll to the end, pause, return.
    static func offset(_ t: Double, overflow: CGFloat, speed: Double, pause: Double) -> CGFloat {
        let travel = Double(overflow) / speed
        let cycle = 2 * (pause + travel)
        let x = t.truncatingRemainder(dividingBy: cycle)
        if x < pause { return 0 }
        if x < pause + travel { return CGFloat((x - pause) * speed) }
        if x < 2 * pause + travel { return overflow }
        return overflow - CGFloat((x - 2 * pause - travel) * speed)
    }
}

private struct SmallButton: View {
    var symbol: String?
    var label: String?
    let help: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Group {
                if let symbol { Image(systemName: symbol) } else { Text(label ?? "") }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 22, height: 22)
            .background(Circle().fill(.white.opacity(hover ? 0.14 : 0)))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}

/// Synchronized lyrics with the currently sung line highlighted.
struct LyricsView: View {
    @EnvironmentObject var media: NowPlayingService
    @ObservedObject private var lyrics = LyricsService.shared

    var body: some View {
        Group {
            if let lines = lyrics.state.lines {
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    LyricLines(lines: lines, current: LRC.index(at: media.estimatedPosition, in: lines)) {
                        media.seek(to: $0)
                    }
                }
            } else {
                Text(lyrics.state == .loading ? "Looking for lyrics…"
                     : lyrics.state == .failed ? "Couldn’t load the lyrics" : "No synced lyrics for this song")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onChange(of: media.track) { _, t in lyrics.load(Preferences.lyrics ? t : nil, from: media.source) }
    }
}

private struct LyricLines: View {
    let lines: [LyricLine]
    let current: Int?
    let onSeek: (Double) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(spacing: 6) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                        Text(line.text.isEmpty ? "♪" : line.text)
                            .font(.system(size: 13, weight: i == current ? .bold : .medium))
                            .foregroundStyle(i == current ? Color.white : Color.white.opacity(0.35))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                            .onTapGesture { onSeek(line.time) }
                            .id(i)
                    }
                }
                .padding(.vertical, 50)
            }
            .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
            .onChange(of: current) { _, i in
                withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(i ?? 0, anchor: .center) }
            }
        }
    }
}

/// Upcoming track list (Apple Music).
struct UpcomingView: View {
    @EnvironmentObject var media: NowPlayingService
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Up Next").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            if media.upcoming.isEmpty {
                Text(media.upcomingShuffled ? "On shuffle, Music doesn’t report the queue" : "No tracks in the queue").font(.system(size: 11)).foregroundStyle(.tertiary)
                Spacer(minLength: 0)
            } else {
                ForEach(media.upcoming.prefix(4)) { u in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(u.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        Text(u.artist).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onAppear { media.refreshUpcoming() }
        .onChange(of: media.track) { _, _ in media.refreshUpcoming() }
    }
}

struct ProgressRow: View {
    @EnvironmentObject var media: NowPlayingService
    let duration: Double
    @State private var dragValue: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let pos = dragValue ?? media.estimatedPosition
            VStack(spacing: 3) {
                GeometryReader { geo in
                    let frac = duration > 0 ? min(max(pos / duration, 0), 1) : 0
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.18))
                        Capsule().fill(.white).frame(width: geo.size.width * frac)
                    }
                    .frame(height: dragValue == nil ? 5 : 8)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in dragValue = max(0, min(1, v.location.x / geo.size.width)) * duration }
                        .onEnded { _ in if let d = dragValue { media.seek(to: d) }; dragValue = nil })
                }
                .frame(height: 10)
                .animation(.easeOut(duration: 0.15), value: dragValue == nil)
                HStack {
                    Text(Self.fmt(pos)); Spacer(); Text("-" + Self.fmt(max(duration - pos, 0)))
                }
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }

    static func fmt(_ s: Double) -> String {
        let t = Int(s.rounded(.down)); return String(format: "%d:%02d", t / 60, t % 60)
    }
}

struct PlaybackControls: View {
    @EnvironmentObject var media: NowPlayingService
    @AppStorage(Pref.playerAction) private var actionRaw = PlayerAction.shuffle.rawValue
    var spacing: CGFloat = 16
    var compact = false
    /// `nil` (lock screen): only the three controls.
    var onOutput: (() -> Void)?

    private var side: CGFloat { compact ? 22 : 28 }

    var body: some View {
        HStack(spacing: spacing) {
            Spacer(minLength: 0)
            // Reserve the extra button's space so the play button does not move when it disappears.
            if onOutput != nil {
                let action = PlayerAction(rawValue: actionRaw) ?? .shuffle
                if let state = media.actionState, action != .none {
                    Button { media.performAction() } label: {
                        Image(systemName: action.symbol(for: state))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(state == .on || state == .one ? Color.accentColor : .secondary)
                            .frame(width: side, height: side).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(action.title)
                } else {
                    Color.clear.frame(width: side, height: side)
                }
            }
            Group {
                ControlButton(symbol: "backward.fill", size: compact ? 14 : 16) { media.previous() }
                ControlButton(symbol: media.isPlaying ? "pause.fill" : "play.fill", size: compact ? 19 : 22) { media.playPause() }
                ControlButton(symbol: "forward.fill", size: compact ? 14 : 16) { media.next() }
            }
            .disabled(media.source == nil)
            if let onOutput {
                Button(action: onOutput) {
                    Image(systemName: "airplayaudio")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(width: side, height: side).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Audio output")
            }
            Spacer(minLength: 0)
        }
    }
}

private struct ControlButton: View {
    let symbol: String; let size: CGFloat; let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size + 18, height: size + 14)
                .background(Circle().fill(.white.opacity(hover ? 0.14 : 0)))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct ArtworkView: View {
    let image: NSImage?
    let cornerRadius: CGFloat
    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(.white.opacity(0.1))
                Image(systemName: "music.note").foregroundStyle(.secondary)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}
