import SwiftUI

/// Closed notch: empty (matching the camera cutout), or with artwork and bars when music is playing.
struct ClosedNotchView: View {
    @EnvironmentObject var model: NotchModel
    @EnvironmentObject var media: NowPlayingService
    @AppStorage(Pref.closedStyle) private var styleRaw = ClosedStyle.compact.rawValue

    @AppStorage(Pref.musicVisual) private var visualRaw = MusicVisual.bars.rawValue
    @AppStorage(Pref.visualColors) private var visualColors = true
    @AppStorage(Pref.artworkRadius) private var artworkRadius = 5.0
    @ObservedObject private var gifs = GIFStore.shared

    private var style: ClosedStyle { ClosedStyle(rawValue: styleRaw) ?? .compact }

    var body: some View {
        VStack(spacing: 0) {
            // The strip keeps its width when a card widens the notch: artwork and bars stay under the mouse.
            strip
                .frame(width: model.stripSize.width, height: model.stripSize.height)
            if let peek = model.peek {
                PeekRow(peek: peek)
                    .frame(height: ActivityLayout.peekHeight)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var strip: some View {
        if model.showsHUD, let event = HUDService.shared.event {
            HUDView(event: event, notchSize: model.geometry.notchSize, style: Preferences.hudStyle, labels: Preferences.hudLabels)
        } else if let activity = model.closedActivity {
            ActivityView(activity: activity, notchSize: model.geometry.notchSize, style: style,
                         showsControls: model.hoverZone == .trailing)
                .id(activity.id)
                .transition(.opacity)
        } else if model.showsSample {
            sample.transition(.opacity)
        } else {
            Group {
                if style == .inline { inlineMusic } else { compactMusic }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: model.showsClosedMusic)
        }
    }

    /// What appears while adjusting the sides with no music or activity.
    @ViewBuilder private var sample: some View {
        let h = model.geometry.notchSize.height
        let cover = RoundedRectangle(cornerRadius: artworkRadius, style: .continuous).fill(.white.opacity(0.25))
            .overlay { Image(systemName: "music.note").font(.system(size: h * 0.36)).foregroundStyle(.white) }
            .frame(width: h - 10, height: h - 10)
        let wave = Image(systemName: "waveform").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
        if style == .inline {
            InlineRow(notchWidth: model.geometry.notchSize.width) {
                cover
                MarqueeText(text: String(localized: "Song title"), font: .system(size: 12, weight: .semibold), color: .white)
            } trailing: {
                MarqueeText(text: String(localized: "Artist"), font: .system(size: 12), color: .white.opacity(0.7), alignment: .trailing)
                wave
            }
        } else {
            HStack(spacing: 0) {
                cover.padding(.leading, 12)
                Spacer(minLength: 0)
                wave.padding(.trailing, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var compactMusic: some View {
        HStack(spacing: 0) {
            if model.showsClosedMusic {
                artwork
                    .padding(.leading, 12)
                    .transition(.scale.combined(with: .opacity))
                Spacer(minLength: 0)
                bars
                    .padding(.trailing, 14)
                    .transition(.scale.combined(with: .opacity))
            }
        }
    }

    @ViewBuilder private var inlineMusic: some View {
        if model.showsClosedMusic, let track = media.track {
            InlineRow(notchWidth: model.geometry.notchSize.width) {
                artwork
                MarqueeText(text: track.title, font: .system(size: 12, weight: .semibold), color: .white)
            } trailing: {
                MarqueeText(text: track.artist, font: .system(size: 12), color: .white.opacity(0.7), alignment: .trailing)
                bars
            }
            .transition(.opacity)
        }
    }

    private var artwork: some View {
        let h = model.geometry.notchSize.height
        return ArtworkView(image: media.artwork, cornerRadius: artworkRadius).frame(width: h - 10, height: h - 10)
    }

    /// On hover, they become the pause or play button.
    private var bars: some View {
        // Without a selected GIF (or if deleted), show bars.
        let chosen = MusicVisual(rawValue: visualRaw) ?? .bars
        let gif = gifs.image
        let visual = chosen == .gif && gif == nil ? .bars : chosen
        let size = visual.size(notchHeight: model.geometry.notchSize.height)
        return ZStack {
            Group {
                if visual == .gif, let gif {
                    GIFView(image: gif, isPlaying: media.isPlaying)
                } else {
                    MusicBars(isPlaying: media.isPlaying, style: visual,
                              color: visualColors ? ArtworkColor.of(media.artwork) : .white)
                }
            }
            .opacity(model.hoverZone == .trailing ? 0 : 1)
            if model.hoverZone == .trailing {
                Image(systemName: media.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .frame(width: size.width, height: size.height)
        .padding(.horizontal, 8)
        .frame(height: model.geometry.notchSize.height)
        .contentShape(Rectangle())
        .onTapGesture { media.playPause() }
        .padding(.horizontal, -8)
    }
}

/// Line below the closed notch: the changed track, or a summary of what is under the mouse.
private struct PeekRow: View {
    let peek: NotchModel.Peek

    var body: some View {
        HStack(spacing: 6) {
            switch peek {
            case .song(let title, let artist): line(title, artist)
            case .activity(let a): line(a.title, a.inlineDetail ?? a.detail)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 6)
    }

    @ViewBuilder private func line(_ title: String, _ detail: String) -> some View {
        MarqueeText(text: detail.isEmpty ? title : "\(title)  ·  \(detail)",
                    font: .system(size: 12.5, weight: .semibold), color: .white, alignment: .center)
    }
}
