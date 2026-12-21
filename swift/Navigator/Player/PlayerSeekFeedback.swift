import NavigatorPlayer
import SwiftUI

// parity: player.double-tap-seek
/// Double-tap seek feedback: a glass circle with the transport's own seek
/// glyph on the side that was tapped, level with the transport, and the
/// running total under it.
///
/// The view stays mounted while the player is live, so the glass can
/// materialize and dissolve. Liquid Glass ignores an opacity applied around
/// it, so the circle switches between clear glass and `.identity`, and only
/// the glyph and the total fade. Each tap winds the glyph in its direction
/// and rolls the total.
struct PlayerSeekFeedback: View {
    let feedback: PlayerModel.SeekFeedback?
    let layout: PlayerLayoutMetrics
    let size: CGSize

    /// The last feedback, kept so the circle can fade out where it was.
    @State private var last: PlayerModel.SeekFeedback?
    /// Counts taps, so the first tap winds the glyph as well.
    @State private var taps = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let visible = feedback != nil
        ZStack {
            if let current = feedback ?? last {
                bubble(current, visible: visible)
                    // A tap on the other side starts a new circle there
                    // instead of sliding this one across the picture.
                    .id(current.forward)
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
        .onChange(of: feedback) { _, new in
            guard let new else { return }
            last = new
            taps += 1
        }
    }

    private func bubble(_ current: PlayerModel.SeekFeedback, visible: Bool) -> some View {
        let diameter = layout.seekButtonSize
        let direction: Double = current.forward ? 1 : -1
        // Centered in the tapped third of the window, clear of the safe area.
        let edgeCenter = max(layout.horizontalInset + diameter / 2, size.width * 0.16)
        let x = current.forward ? size.width - edgeCenter : edgeCenter

        return PlayerIconView(icon: current.forward ? .seekForward : .seekBack, size: (diameter * 0.5).rounded())
            .keyframeAnimator(initialValue: 0.0, trigger: taps) { content, angle in
                content.rotationEffect(.degrees(reduceMotion ? 0 : angle))
            } keyframes: { _ in
                KeyframeTrack {
                    CubicKeyframe(24 * direction, duration: 0.12)
                    SpringKeyframe(0, duration: 0.3, spring: .init(duration: 0.3, bounce: 0))
                }
            }
            .opacity(visible ? 1 : 0)
            .frame(width: diameter, height: diameter)
            .modifier(SeekFeedbackGlass(visible: visible, reduceTransparency: reduceTransparency))
            // The circle sits on the transport's row; the total hangs 10
            // points below it without moving the circle.
            .overlay(alignment: .top) {
                Text("\(current.amount) seconds")
                    .playerFont(.status)
                    .foregroundStyle(.white)
                    .contentTransition(.numericText(value: Double(current.amount)))
                    // No surface behind the total: a soft shadow keeps it
                    // readable over a bright picture, as on subtitles.
                    .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
                    .fixedSize()
                    .opacity(visible ? 1 : 0)
                    .offset(y: diameter + 10)
            }
            .scaleEffect(visible || reduceMotion ? 1 : 0.96)
            .animation(PlayerStyle.ease(visible ? 0.2 : 0.15), value: visible)
            .animation(PlayerStyle.ease(0.2), value: current.amount)
            .position(x: x, y: size.height / 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(current.forward ? "Forward \(current.amount) seconds" : "Back \(current.amount) seconds")
            .accessibilityHidden(!visible)
            .accessibilityIdentifier("player-seek-feedback")
    }
}

private struct SeekFeedbackGlass: ViewModifier {
    let visible: Bool
    let reduceTransparency: Bool

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26, *), !reduceTransparency {
            content.glassEffect(visible ? .clear : .identity, in: Circle())
        } else {
            content.background(Circle().fill(PlayerStyle.fallbackFill).opacity(visible ? 1 : 0))
        }
        #else
        content.background(Circle().fill(PlayerStyle.fallbackFill).opacity(visible ? 1 : 0))
        #endif
    }
}
