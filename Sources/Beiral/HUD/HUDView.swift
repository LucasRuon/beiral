import SwiftUI

/// Tamanhos do notch fechado enquanto o HUD aparece.
enum HUDLayout {
    static let wing: CGFloat = 104
    static let labeledWing: CGFloat = 148
    static let classicExtraHeight: CGFloat = 38

    static func size(notch: CGSize, style: HUDStyle, labels: Bool) -> CGSize {
        switch style {
        case .inline: CGSize(width: notch.width + 2 * (labels ? labeledWing : wing), height: notch.height)
        case .classic: CGSize(width: max(notch.width + 40, 260), height: notch.height + classicExtraHeight)
        }
    }
}

struct HUDView: View {
    let event: HUDEvent
    let notchSize: CGSize
    let style: HUDStyle
    var labels = true

    var body: some View {
        switch style {
        case .inline: inline
        case .classic: classic
        }
    }

    private var inline: some View {
        InlineRow(notchWidth: notchSize.width) {
            HUDIcon(event: event).frame(width: 22)
            if labels {
                Text(event.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1).fixedSize()
            }
        } trailing: {
            trailing(segments: 8)
            if event.kind != .capsLock { HUDPercent(value: event.value) }
        }
    }

    private var classic: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: notchSize.height - 4)
            HStack(spacing: 12) {
                HUDIcon(event: event).frame(width: 26)
                trailing(segments: 16)
            }
            .padding(.horizontal, 22)
            .frame(maxHeight: .infinity)
        }
    }

    @ViewBuilder private func trailing(segments: Int) -> some View {
        if event.kind == .capsLock {
            Text(event.capsOn ? "Ligado" : "Desligado")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .frame(maxWidth: .infinity, alignment: style == .inline ? .trailing : .leading)
        } else {
            VolumeBar(event: event, segments: segments)
                .frame(height: 8)
        }
    }
}

private struct HUDIcon: View {
    let event: HUDEvent
    var size: CGFloat = 15
    var body: some View {
        Image(systemName: event.symbol)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(.white)
            .contentTransition(.symbolEffect(.replace))
            .frame(height: 20)
    }
}

private struct HUDPercent: View {
    let value: Double
    var body: some View {
        Text("\(Int((value * 100).rounded()))%")
            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(.white.opacity(0.85))
            .lineLimit(1).fixedSize()
            .frame(width: 34, alignment: .trailing)
    }
}

/// HUD com o notch aberto: uma cápsula no cabeçalho, sem cobrir o que você está usando.
struct HeaderHUD: View {
    let event: HUDEvent
    static let width: CGFloat = 132

    var body: some View {
        HStack(spacing: 5) {
            HUDIcon(event: event, size: 11).frame(width: 18)
            if event.kind == .capsLock {
                Text(event.capsOn ? "Caps Lock ligado" : "Caps Lock desl.")
                    .font(.system(size: 10.5, weight: .semibold)).lineLimit(1).fixedSize()
                Spacer(minLength: 0)
            } else {
                VolumeBar(event: event, segments: 8).frame(height: 6)
                HUDPercent(value: event.value)
            }
        }
        .padding(.horizontal, 8)
        .frame(width: Self.width, height: 24)
        .background(.white.opacity(0.1), in: Capsule())
    }
}

/// A barra do HUD; no volume, colorida pelo nível (dá para desligar nos Ajustes).
private struct VolumeBar: View {
    let event: HUDEvent
    let segments: Int
    @AppStorage(Pref.hudColors) private var colors = true

    var body: some View {
        SegmentedBar(value: event.value, segments: segments,
                     color: colors && event.kind == .volume ? HUDColor.volume(event.value) : .white)
    }
}

/// Verde até onde é confortável, amarelo alto, vermelho no máximo.
enum HUDColor {
    static func volume(_ value: Double) -> Color { value <= 0.7 ? .green : value <= 0.9 ? .yellow : .red }
}

/// Barra dividida em pedaços, como o HUD clássico do macOS.
struct SegmentedBar: View {
    let value: Double
    let segments: Int
    var color: Color = .white

    var body: some View {
        // A parte acesa termina exatamente no valor, mesmo no meio de um pedaço.
        ZStack {
            pieces(.white.opacity(0.22))
            pieces(color).mask(alignment: .leading) {
                GeometryReader { g in Rectangle().frame(width: g.size.width * min(max(value, 0), 1)) }
            }
        }
        .animation(.easeOut(duration: 0.12), value: value)
    }

    private func pieces(_ color: Color) -> some View {
        HStack(spacing: 2.5) {
            ForEach(0..<segments, id: \.self) { _ in RoundedRectangle(cornerRadius: 1.5).fill(color) }
        }
    }
}
