import SwiftUI

/// How the notch moves. The shape never goes past its target, and the content sits still at its final size while the
/// shape reveals or covers it.
enum NotchMotion {
    static let open = Spring(response: 0.36, dampingRatio: 1)
    static let close = Spring(response: 0.42, dampingRatio: 1)
    /// From one area to another, or when an area grows.
    static let area = Spring(response: 0.45, dampingRatio: 0.9)

    /// The speed chosen in Settings (1 is normal; more is slower).
    private static var speed: Double { Preferences.animationSpeed.factor }

    static func animation(_ spring: Spring) -> Animation {
        .spring(Spring(response: spring.response * speed, dampingRatio: spring.dampingRatio))
    }

    private static func fade(_ duration: Double, delay: Double = 0) -> Animation {
        .easeOut(duration: duration * speed).delay(delay * speed)
    }

    /// The open content appears once there is room for it and leaves before the shape covers it.
    static var openContent: AnyTransition {
        .asymmetric(insertion: .opacity.animation(fade(0.2, delay: 0.1)), removal: .opacity.animation(fade(0.13)))
    }

    /// Artwork, bars and activities dissolve into the open notch and come back into focus at the end.
    static var closedContent: AnyTransition {
        let blur = AnyTransition(BlurFade(radius: 8))
        return .asymmetric(insertion: blur.animation(fade(0.24, delay: 0.1)), removal: blur.animation(fade(0.14)))
    }

    /// The old area is almost gone when the new one appears: two texts are never read on top of each other.
    static var areaContent: AnyTransition {
        .asymmetric(insertion: .opacity.animation(fade(0.18, delay: 0.08)), removal: .opacity.animation(fade(0.1)))
    }

    /// The floating menu waits for the shape to reach its place.
    static var menu: AnyTransition {
        .asymmetric(insertion: .opacity.animation(fade(0.14, delay: 0.26)), removal: .opacity.animation(fade(0.1)))
    }
}

/// Fades out of focus.
struct BlurFade: Transition {
    let radius: CGFloat

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .blur(radius: phase.isIdentity ? 0 : radius)
            .opacity(phase.isIdentity ? 1 : 0)
    }
}
