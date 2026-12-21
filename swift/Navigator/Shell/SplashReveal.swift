#if os(iOS)
import SwiftUI

/// The BunoFlix launch handoff. The launch screen shows the still pug
/// (`LaunchMark` on `LaunchBackground`); this view starts in that exact state.
/// While the session restores, Buno tilts his head and bobs, with a soft
/// accent glow breathing behind him. Once the app has content he ducks, then
/// leaps toward the viewer and fades as the dark backdrop opens onto the app.
/// The idle motion only fills real waiting, so it never adds time, and the
/// view never takes touches.
struct SplashReveal: View {
    /// True once the app has real content to open onto.
    let ready: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    @State private var revealAt: Date?
    @State private var finished = false

    // timing, in seconds.
    /// iOS crossfades the launch screen out over the first ~250ms; motion before then ghosts.
    private static let hold = 0.26
    private static let duck = 0.16
    private static let leap = 0.46
    private static let maxWait = 2.0
    private static let markSize = CGSize(width: 120, height: 120)

    var body: some View {
        if !finished {
            TimelineView(.animation(paused: reduceMotion)) { context in
                let pose = currentPose(at: context.date)
                ZStack {
                    Color(hex: 0x0A0A0A).opacity(pose.backdrop)
                    // the accent glow, breathing while Buno waits.
                    Circle()
                        .fill(.tint)
                        .frame(width: 150, height: 150)
                        .blur(radius: 46)
                        .opacity(pose.glow)
                        .scaleEffect(pose.scale)
                    Image("LaunchMark")
                        .resizable()
                        .frame(width: Self.markSize.width, height: Self.markSize.height)
                        .rotationEffect(.degrees(pose.tilt), anchor: UnitPoint(x: 0.5, y: 0.75))
                        .offset(y: pose.bob)
                        .scaleEffect(pose.scale)
                        .opacity(pose.mark)
                        .shadow(color: .white.opacity(0.18 * pose.mark), radius: 10)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: ready, initial: true) { _, ready in
                if ready { beginReveal() }
            }
            .task {
                // never hold the app behind the pug if the session restore hangs.
                try? await Task.sleep(for: .seconds(Self.maxWait))
                beginReveal()
            }
        }
    }

    private func beginReveal() {
        guard revealAt == nil else { return }
        let at = max(Date(), start.addingTimeInterval(Self.hold))
        revealAt = at
        let total = reduceMotion ? 0.25 : Self.duck + Self.leap
        if reduceMotion {
            withAnimation(.easeOut(duration: 0.25)) { finished = true }
            return
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(at.timeIntervalSinceNow + total + 0.02))
            finished = true
        }
    }

    private struct Pose {
        var tilt = 0.0
        var bob = 0.0
        var scale = 1.0
        var mark = 1.0
        var backdrop = 1.0
        var glow = 0.0
    }

    private func currentPose(at date: Date) -> Pose {
        var pose = Pose()
        guard !reduceMotion else { return pose }
        let t = date.timeIntervalSince(start)
        // idle: a curious head tilt and a small bob, easing in after the hold.
        let idle = max(0, t - Self.hold)
        let fadeIn = min(idle / 0.3, 1)
        let tiltWave = sin(idle * 2 * .pi / 1.4)
        pose.tilt = 9 * tiltWave * fadeIn
        pose.bob = -5 * abs(sin(idle * 2 * .pi / 1.4)) * fadeIn
        pose.glow = (0.35 + 0.2 * sin(idle * 2 * .pi / 1.2)) * fadeIn

        guard let revealAt else { return pose }
        let r = date.timeIntervalSince(revealAt)
        guard r > 0 else { return pose }
        // the idle pose settles as he ducks.
        let settle = 1 - ease(min(r / Self.duck, 1))
        pose.tilt *= settle
        pose.bob *= settle
        if r <= Self.duck {
            pose.scale = 1 - 0.1 * ease(r / Self.duck)
            pose.glow = pose.glow + (0.7 - pose.glow) * ease(r / Self.duck)
            return pose
        }
        let p = min((r - Self.duck) / Self.leap, 1)
        // grows on a log scale so the leap reads as even speed, then accelerates out.
        let grow = p * p * (3 - 2 * p) * 0.4 + p * p * p * 0.6
        pose.scale = 0.9 * exp(log(9 / 0.9) * grow)
        pose.mark = 1 - min(max((p - 0.25) / 0.55, 0), 1)
        pose.backdrop = 1 - ease(min(max((p - 0.1) / 0.7, 0), 1))
        pose.glow = 0.7 * (1 - p)
        return pose
    }

    private func ease(_ x: Double) -> Double { x * x * (3 - 2 * x) }
}
#endif
