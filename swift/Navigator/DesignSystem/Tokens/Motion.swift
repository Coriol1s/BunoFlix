import SwiftUI

/// Shared curves and durations from the mobile app. Views that move check
/// `accessibilityReduceMotion` and skip movement, not the whole change.
enum Motion {
    /// The ease-out curve used across the app: cubic-bezier(0.23, 1, 0.32, 1).
    static func easeOut(_ duration: Double) -> Animation {
        .timingCurve(0.23, 1, 0.32, 1, duration: duration)
    }

    /// Cold artwork, wordmarks and backdrop composites fade in over 300 ms.
    static let reveal = easeOut(0.3)
    /// Episode composites and late detail backdrops use a gentler 500 ms.
    static let revealGentle = Animation.timingCurve(0.4, 0, 0.2, 1, duration: 0.5)
    /// Late blur planes and glass dissolve over 180 ms.
    static let layerDissolve = Animation.timingCurve(0.4, 0, 0.2, 1, duration: 0.18)
    /// Direct dot taps and other small selection moves.
    static let select = easeOut(0.22)
    /// Media card press: a 120 ms critically damped spring.
    static let pressIn = Animation.spring(duration: 0.12, bounce: 0)
    /// Media card release: a 300 ms critically damped spring.
    static let pressOut = Animation.spring(duration: 0.3, bounce: 0)
    /// Button press on solid fallbacks: 110 ms in.
    static let buttonPressIn = Animation.timingCurve(0.33, 1, 0.68, 1, duration: 0.11)
    /// Button release on solid fallbacks: 150 ms out.
    static let buttonPressOut = Animation.timingCurve(0.33, 1, 0.68, 1, duration: 0.15)
    /// Segmented selection glide (Search filter, tab indicator): 240 ms.
    static let segment = Animation.spring(duration: 0.24, bounce: 0)
    /// Synopsis expand and collapse.
    static let expand = easeOut(0.3)
    /// A card leaving a list while its neighbors close the gap: one
    /// critically damped spring, so the move reads as a single motion.
    static let removal = Animation.spring(duration: 0.35, bounce: 0)

    /// Something new arriving in a conversation (a question, an answer
    /// card, a title): a spring with a small overshoot, as iOS uses when
    /// Messages and Siri add content. The rest of the app stays critically
    /// damped; this is for content that should feel alive as it lands.
    static let arrive = Animation.spring(duration: 0.5, bounce: 0.22)
    /// A container growing around arriving content: the same length,
    /// without the overshoot, so its edge never wobbles.
    static let arriveFrame = Animation.spring(duration: 0.5, bounce: 0)

    /// A removed card fades and shrinks a little in place. Reduce Motion
    /// keeps only the fade.
    static func exit(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9))
    }

    /// Poster press scale.
    static let cardPressScale: CGFloat = 0.97
    /// Episode and stream card press scale.
    static let episodePressScale: CGFloat = 0.985

    /// How far a hero backdrop lags behind the page as it scrolls up: at
    /// 0.3 the image moves at 70 percent of the scroll speed, so it reads
    /// as a layer behind the content. The image slides inside its clip,
    /// under fades that stay fixed to the hero. A pull past the top
    /// stretches it instead.
    static let backdropParallax: CGFloat = 0.3

    /// The backdrop's downward offset for a scroll position. Zero at rest
    /// and during a pull past the top.
    static func backdropParallaxOffset(scrolled: CGFloat) -> CGFloat {
        max(0, scrolled) * backdropParallax
    }
}
