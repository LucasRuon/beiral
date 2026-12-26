import SwiftUI

/// Medidas da gota que sai do notch para a direita. Origem no centro do notch, no topo dele.
struct LiquidMetrics: Equatable {
    var halfWidth: CGFloat
    var notchHeight: CGFloat
    var diameter: CGFloat
    /// Espaço entre a borda da forma e a bolha já solta.
    var gap: CGFloat
    /// Quanto o corpo do notch fica para dentro da borda da forma (a curva de cima).
    var inset: CGFloat

    var edge: CGFloat { halfWidth - inset }
    var centerY: CGFloat { 2 + diameter / 2 }

    /// 0 = inteira dentro do notch, 1 = solta (a mola pode passar um pouco disso).
    func circle(at progress: CGFloat) -> (center: CGPoint, radius: CGFloat) {
        let p = min(max(progress, 0), 1.3)
        let r = diameter / 2 * (0.6 + 0.4 * min(p, 1))
        let from = edge - diameter / 2, to = halfWidth + gap + diameter / 2
        return (CGPoint(x: from + (to - from) * p, y: centerY), r)
    }
}

/// A gota e o pescoço que a prende ao notch: ele afina conforme ela se afasta e arrebenta antes do fim.
struct LiquidBubbleShape: Shape {
    let metrics: LiquidMetrics
    let progress: CGFloat

    /// Fração da distância final em que o pescoço arrebenta.
    private static let snap: CGFloat = 0.8

    /// O retângulo é o da bolha solta; o desenho usa o centro do notch como origem.
    func path(in rect: CGRect) -> Path {
        let (c, r) = metrics.circle(at: progress)
        let drop = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        let shape = neck(center: c, radius: r).map { drop.union($0) } ?? drop
        return shape.offsetBy(dx: rect.midX, dy: rect.minY)
    }

    /// `nil` quando a gota já se soltou (ou ainda está toda dentro do notch).
    func neck(center c: CGPoint, radius r: CGFloat) -> Path? {
        let edge = metrics.edge
        let distance = c.x - r - edge                       // vão entre a borda do notch e a gota
        let limit = (metrics.gap + metrics.inset) * Self.snap
        guard distance < limit, c.x + r > edge else { return nil }
        let hold = min(1 - max(distance, 0) / limit, 1)     // 1 = colada, 0 = arrebentando
        let root = r * (0.35 + 0.35 * hold)                 // altura em que nasce no notch
        let angle = 0.25 + 0.85 * hold                      // até onde abraça a gota
        let waist = r * 0.55 * pow(hold, 1.4)               // cintura
        let tip = CGPoint(x: c.x - r * cos(angle), y: r * sin(angle))
        let start = edge - 3, middle = (start + max(tip.x, start)) / 2
        var p = Path()
        p.move(to: CGPoint(x: start, y: c.y - root))
        p.addQuadCurve(to: CGPoint(x: tip.x, y: c.y - tip.y), control: CGPoint(x: middle, y: c.y - waist))
        p.addLine(to: CGPoint(x: tip.x, y: c.y + tip.y))
        p.addQuadCurve(to: CGPoint(x: start, y: c.y + root), control: CGPoint(x: middle, y: c.y + waist))
        p.closeSubpath()
        return p
    }
}

/// A gota num ponto do caminho, com o conteúdo junto. Animável: a cada quadro o contorno é refeito.
private struct LiquidDrop<Content: View>: View, Animatable {
    var metrics: LiquidMetrics
    var progress: CGFloat
    let content: Content
    let onTap: () -> Void

    /// A largura entra na animação para a gota acompanhar o notch quando ele muda de tamanho.
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(progress, metrics.halfWidth) }
        set { progress = newValue.first; metrics.halfWidth = newValue.second }
    }

    var body: some View {
        let (c, r) = metrics.circle(at: progress)
        LiquidBubbleShape(metrics: metrics, progress: progress).fill(.black)
            .allowsHitTesting(false)
            .overlay(alignment: .top) {
                content
                    .frame(width: metrics.diameter, height: metrics.diameter)
                    .contentShape(Circle())
                    .onTapGesture(perform: onTap)   // depois da forma: a gota inteira responde, não só o ícone
                    .scaleEffect(2 * r / metrics.diameter)
                    .opacity(Double(min(max((progress - 0.35) / 0.4, 0), 1)))
                    .offset(x: c.x, y: c.y - metrics.diameter / 2)
            }
            .frame(height: metrics.diameter + 4)
    }
}

/// Segunda bolha: sai do notch como um líquido quando há conteúdo e derrete de volta quando não há mais.
struct LiquidBubble: View {
    let content: SecondBubble.Content?
    /// Identifica o conteúdo (vazio = nenhum).
    let key: String
    let metrics: LiquidMetrics
    let onTap: () -> Void
    /// O que ainda está desenhado enquanto a gota volta.
    @State private var last: SecondBubble.Content?
    @State private var progress: CGFloat = 0

    var body: some View {
        ZStack {
            if let shown = content ?? last {
                LiquidDrop(metrics: metrics, progress: progress,
                           content: SecondBubble(content: shown, key: key, diameter: metrics.diameter), onTap: onTap)
            }
        }
        .onChange(of: key, initial: true) { _, new in
            if new.isEmpty {
                withAnimation(.smooth(duration: 0.34)) { progress = 0 } completion: {
                    if progress == 0 { last = nil }   // pode ter voltado a sair nesse meio-tempo
                }
            } else {
                last = content
                withAnimation(.spring(response: 0.62, dampingFraction: 0.7)) { progress = 1 }
            }
        }
    }
}
