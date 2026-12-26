import SwiftUI

/// Geometry of the droplet emerging to the right of the notch. Origin at the notch’s top center.
struct LiquidMetrics: Equatable {
    var halfWidth: CGFloat
    var notchHeight: CGFloat
    var diameter: CGFloat
    /// Gap between the shape’s edge and the detached bubble.
    var gap: CGFloat
    /// Inset of the notch body from the shape’s edge (the top curve).
    var inset: CGFloat

    var edge: CGFloat { halfWidth - inset }
    var centerY: CGFloat { 2 + diameter / 2 }

    /// 0 = entirely inside the notch, 1 = detached (the spring can overshoot slightly).
    func circle(at progress: CGFloat) -> (center: CGPoint, radius: CGFloat) {
        let p = min(max(progress, 0), 1.3)
        let r = diameter / 2 * (0.6 + 0.4 * min(p, 1))
        let from = edge - diameter / 2, to = halfWidth + gap + diameter / 2
        return (CGPoint(x: from + (to - from) * p, y: centerY), r)
    }
}

/// Droplet and its neck: the neck narrows as the droplet moves away and breaks before the end.
struct LiquidBubbleShape: Shape {
    let metrics: LiquidMetrics
    let progress: CGFloat

    /// Fraction of the final distance at which the neck breaks.
    private static let snap: CGFloat = 0.8

    /// The rectangle describes the detached bubble; drawing uses the notch center as its origin.
    func path(in rect: CGRect) -> Path {
        let (c, r) = metrics.circle(at: progress)
        let drop = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        let shape = neck(center: c, radius: r).map { drop.union($0) } ?? drop
        return shape.offsetBy(dx: rect.midX, dy: rect.minY)
    }

    /// `nil` once the droplet detaches (or while still entirely inside the notch).
    func neck(center c: CGPoint, radius r: CGFloat) -> Path? {
        let edge = metrics.edge
        let distance = c.x - r - edge                       // gap between the notch edge and the droplet
        let limit = (metrics.gap + metrics.inset) * Self.snap
        guard distance < limit, c.x + r > edge else { return nil }
        let hold = min(1 - max(distance, 0) / limit, 1)     // 1 = attached, 0 = snapping off
        let root = r * (0.35 + 0.35 * hold)                 // height of the attachment to the notch
        let angle = 0.25 + 0.85 * hold                      // extent of the curve around the droplet
        let waist = r * 0.55 * pow(hold, 1.4)               // waist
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

/// Droplet at a point along its path, including content. Animatable: redraw the outline every frame.
private struct LiquidDrop<Content: View>: View, Animatable {
    var metrics: LiquidMetrics
    var progress: CGFloat
    let content: Content
    let onTap: () -> Void

    /// Animate width so the droplet follows notch size changes.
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
                    .onTapGesture(perform: onTap)   // after the shape: the entire droplet responds, not just the icon
                    .scaleEffect(2 * r / metrics.diameter)
                    .opacity(Double(min(max((progress - 0.35) / 0.4, 0), 1)))
                    .offset(x: c.x, y: c.y - metrics.diameter / 2)
            }
            .frame(height: metrics.diameter + 4)
    }
}

/// Second bubble: flows out of the notch when content appears and melts back when it disappears.
struct LiquidBubble: View {
    let content: SecondBubble.Content?
    /// Content identity (empty = none).
    let key: String
    let metrics: LiquidMetrics
    let onTap: () -> Void
    /// Content still drawn while the droplet returns.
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
                    if progress == 0 { last = nil }   // The droplet may have come out again in the meantime.
                }
            } else {
                last = content
                withAnimation(.spring(response: 0.62, dampingFraction: 0.7)) { progress = 1 }
            }
        }
    }
}
