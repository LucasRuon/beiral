import SwiftUI

/// Fundo colorido tirado da capa. Fica transparente no topo (relógio) e no pé (senha) e não recebe cliques.
struct LockBackdrop: View {
    @EnvironmentObject private var media: NowPlayingService
    @AppStorage(Pref.lockBackground) private var animated = true
    @State private var tiny: NSImage?

    var body: some View {
        ZStack {
            if media.track != nil, let tiny {
                TimelineView(.animation(minimumInterval: 1 / 20, paused: !animated || !media.isPlaying)) { ctx in
                    let angle = animated ? ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60) * 6 : 0
                    GeometryReader { geo in
                        let side = max(geo.size.width, geo.size.height) * 1.2
                        ZStack {
                            layer(tiny, side: side, angle: angle)
                            layer(tiny, side: side * 0.7, angle: -angle * 2).opacity(0.5)
                                .offset(x: geo.size.width * 0.18)
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
                .overlay(.black.opacity(0.35))
                .mask(LinearGradient(stops: Self.mask, startPoint: .top, endPoint: .bottom))
            }
        }
        .onAppear { tiny = media.artwork.flatMap(Self.shrink) }
        .onChange(of: media.artwork) { _, a in tiny = a.flatMap(Self.shrink) }
    }

    /// Opacidade de cima para baixo: nada onde o macOS escreve a hora e onde fica a senha.
    static let mask: [Gradient.Stop] = [
        .init(color: .clear, location: 0), .init(color: .clear, location: 0.2), .init(color: .black, location: 0.42),
        .init(color: .black, location: 0.68), .init(color: .clear, location: 0.86), .init(color: .clear, location: 1),
    ]

    private func layer(_ image: NSImage, side: CGFloat, angle: Double) -> some View {
        Image(nsImage: image).resizable().interpolation(.high)
            .frame(width: side, height: side)
            .blur(radius: 60)
            .rotationEffect(.degrees(angle))
    }

    /// Reduzida a poucos pontos, a capa ampliada já vira manchas de cor, sem um desfoque caro.
    static func shrink(_ image: NSImage) -> NSImage? {
        let side = 12
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage().map { NSImage(cgImage: $0, size: CGSize(width: side, height: side)) }
    }
}

/// A letra em tela grande: a linha cantada no meio, uma antes e duas depois.
struct LockLyrics: View {
    let lines: [LyricLine]
    @EnvironmentObject private var media: NowPlayingService
    @AppStorage(Pref.lockLyricsSize) private var sizeRaw = LockLyricsSize.medium.rawValue

    /// As linhas à vista; `nil` mantém o lugar antes da primeira e depois da última.
    static func window(_ lines: [LyricLine], current: Int?) -> [(index: Int, text: String?)] {
        let c = current ?? -1
        return (c - 1...c + 2).map { i in (i, lines.indices.contains(i) ? (lines[i].text.isEmpty ? "♪" : lines[i].text) : nil) }
    }

    var body: some View {
        let size = (LockLyricsSize(rawValue: sizeRaw) ?? .medium).points
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let current = LRC.index(at: media.estimatedPosition, in: lines)
            VStack(spacing: 6) {
                ForEach(Self.window(lines, current: current), id: \.index) { line in
                    Text(line.text ?? " ")
                        .font(.system(size: size, weight: line.index == current ? .bold : .medium))
                        .foregroundStyle(.white.opacity(line.index == current ? 1 : 0.38))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .shadow(color: .black.opacity(0.5), radius: 4)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// Volume e brilho enquanto os controles estão na tela. Lê 5 vezes por segundo, só durante o bloqueio.
@MainActor
final class LockLevels: ObservableObject {
    enum Kind { case volume, brightness }

    let volumeControl, volumeIndicator, brightnessControl, brightnessIndicator: Bool
    @Published private(set) var volume: Double = 0
    @Published private(set) var brightness: Double = 0
    /// Até quando o indicador fica à vista depois de uma mudança.
    @Published private(set) var flashing: Set<Kind> = []
    private var until: [Kind: Date] = [:]
    private var timer: Timer?
    static let flash: TimeInterval = 1.5

    init(volumeControl: Bool, volumeIndicator: Bool, brightnessControl: Bool, brightnessIndicator: Bool) {
        self.volumeControl = volumeControl
        self.volumeIndicator = volumeIndicator
        self.brightnessControl = brightnessControl
        self.brightnessIndicator = brightnessIndicator
    }

    func start() {
        guard timer == nil, volumeControl || volumeIndicator || brightnessControl || brightnessIndicator else { return }
        volume = Self.readVolume() ?? 0
        brightness = DisplayBrightness.current().map(Double.init) ?? 0
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll(now: Date()) }
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    func isVisible(_ kind: Kind) -> Bool {
        switch kind {
        case .volume: volumeControl || (volumeIndicator && flashing.contains(.volume))
        case .brightness: brightnessControl || (brightnessIndicator && flashing.contains(.brightness))
        }
    }

    func value(_ kind: Kind) -> Double { kind == .volume ? volume : brightness }

    func set(_ kind: Kind, to value: Double) {
        let v = min(max(value, 0), 1)
        switch kind {
        case .volume:
            if v > 0, SystemAudio.isMuted() == true { SystemAudio.setMuted(false) }
            SystemAudio.setVolume(Float(v))
            volume = v
        case .brightness:
            DisplayBrightness.set(Float(v))
            brightness = v
        }
    }

    private static func readVolume() -> Double? {
        SystemAudio.isMuted() == true ? 0 : SystemAudio.volume().map(Double.init)
    }

    /// Mudança que vale um indicador (o brilho automático anda em passos menores que isto).
    static func changed(_ old: Double, _ new: Double) -> Bool { abs(new - old) > 0.02 }

    private func poll(now: Date) {
        if volumeControl || volumeIndicator, let v = Self.readVolume(), Self.changed(volume, v) {
            volume = v
            until[.volume] = now.addingTimeInterval(Self.flash)
        }
        if brightnessControl || brightnessIndicator, let b = DisplayBrightness.current().map(Double.init), Self.changed(brightness, b) {
            brightness = b
            until[.brightness] = now.addingTimeInterval(Self.flash)
        }
        let shown = Set(until.filter { $0.value > now }.keys)
        if shown != flashing { flashing = shown }
    }
}

/// Barra vertical na borda: arrastar muda o valor quando o controle está ligado.
struct LockEdgeSlider: View {
    @ObservedObject var levels: LockLevels
    let kind: LockLevels.Kind

    private var interactive: Bool { kind == .volume ? levels.volumeControl : levels.brightnessControl }
    private var symbol: String { kind == .volume ? (levels.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill") : "sun.max.fill" }

    var body: some View {
        ZStack {
            if levels.isVisible(kind) {
                VStack(spacing: 8) {
                    GeometryReader { geo in
                        ZStack(alignment: .bottom) {
                            Capsule().fill(.white.opacity(0.18))
                            Rectangle().fill(.white).frame(height: geo.size.height * levels.value(kind))
                        }
                        .clipShape(Capsule())
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                            if interactive { levels.set(kind, to: 1 - v.location.y / geo.size.height) }
                        })
                    }
                    .frame(width: 16)
                    Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).frame(height: 16)
                }
                .padding(.vertical, 12).padding(.horizontal, 12)
                .modifier(LockCardBackground(radius: 20))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(kind == .volume ? "Volume" : "Brightness")
                .accessibilityValue("\(Int((levels.value(kind) * 100).rounded()))%")
                .accessibilityAdjustableAction { direction in
                    if interactive { levels.set(kind, to: levels.value(kind) + (direction == .increment ? 0.0625 : -0.0625)) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .animation(.easeOut(duration: 0.2), value: levels.isVisible(kind))
    }
}

/// O cadeado na altura do notch, ao lado do recorte: aparece aberto e se fecha.
struct LockNotch: View {
    static let wing: CGFloat = 38
    @State private var closed = false

    var body: some View {
        UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10, style: .continuous)
            .fill(.black)
            .overlay(alignment: .leading) {
                Image(systemName: closed ? "lock.fill" : "lock.open.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: Self.wing)
                    .task {
                        try? await Task.sleep(for: .seconds(0.35))
                        withAnimation { closed = true }
                    }
                    .accessibilityLabel("Locked")
            }
    }
}
