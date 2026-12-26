import SwiftUI

struct ParticleCurve: Equatable {
    var points: [CGPoint]
    var tint: Color
}

/// Um enxame de pontos que sai espalhado e assenta nas curvas do gráfico.
struct ParticleSwarm: View {
    let curves: [ParticleCurve]
    let size: CGSize
    let done: () -> Void
    @State private var start = Date()

    static let duration: TimeInterval = 1.1
    static let perCurve = 160

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
            Canvas { canvas, _ in
                let t = context.date.timeIntervalSince(start) / Self.duration
                for (c, curve) in curves.enumerated() {
                    for (i, target) in Self.sample(curve.points, count: Self.perCurve).enumerated() {
                        let p = Self.position(i + c * Self.perCurve, target: target, progress: t, in: size)
                        canvas.fill(Path(ellipseIn: CGRect(x: p.x - 1, y: p.y - 1, width: 2, height: 2)), with: .color(curve.tint))
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .task {
            try? await Task.sleep(for: .seconds(Self.duration))
            if !Task.isCancelled { done() }
        }
    }

    /// `count` pontos espalhados por igual ao longo da curva.
    static func sample(_ points: [CGPoint], count: Int) -> [CGPoint] {
        guard count > 1, points.count > 1 else { return points }
        var lengths: [CGFloat] = [0]
        for (a, b) in zip(points, points.dropFirst()) { lengths.append(lengths.last! + hypot(b.x - a.x, b.y - a.y)) }
        let total = lengths.last!
        var segment = 1
        return (0..<count).map { i in
            let at = total * CGFloat(i) / CGFloat(count - 1)
            while segment < points.count - 1, lengths[segment] < at { segment += 1 }
            let span = lengths[segment] - lengths[segment - 1]
            let f = span > 0 ? (at - lengths[segment - 1]) / span : 0
            let a = points[segment - 1], b = points[segment]
            return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
        }
    }

    /// Começo espalhado (sempre o mesmo para o mesmo índice) e chegada suave; cada ponto sai num instante.
    static func position(_ index: Int, target: CGPoint, progress: Double, in size: CGSize) -> CGPoint {
        func noise(_ seed: Double) -> Double {
            let v = sin(Double(index) * seed) * 43758.5453
            return v - v.rounded(.down)
        }
        let delay = noise(12.9898) * 0.35
        let t = min(max((progress - delay) / (1 - delay), 0), 1)
        let eased = 1 - pow(1 - t, 3)
        let from = CGPoint(x: noise(78.233) * size.width, y: noise(39.425) * size.height)
        return CGPoint(x: from.x + (target.x - from.x) * eased, y: from.y + (target.y - from.y) * eased)
    }
}
