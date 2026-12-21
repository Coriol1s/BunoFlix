#if os(iOS)
import QuartzCore
import SwiftUI
import UIKit

// parity: platform.splash
/// The launch handoff. The launch screen shows the still mark (`LaunchMark`);
/// this view starts in that exact state. While the session restores, the
/// needle settles like a compass and the play button holds still. Once the app
/// has content, the needle eases to rest as the mark draws back, and the play
/// cutout opens into the app. The settle only fills real waiting, so it never
/// adds time. The view never takes touches. Android runs the same reveal in
/// `SplashReveal.kt`; keep the values in step.
struct SplashReveal: View {
    /// True once the app has real content to open onto.
    let ready: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The in-app appearance: the app sets its preferred scheme above this view.
    @Environment(\.colorScheme) private var colorScheme
    @State private var clock = SplashClock()
    @State private var finished = false
    @State private var faded = false
    /// With Reduce Motion, how far the still mark has faded to the app's palette.
    @State private var stillMix = 0.0
    // the launch screen follows the system appearance, not the in-app one, so match it.
    private let dark = UIScreen.main.traitCollection.userInterfaceStyle == .dark

    private var launchPalette: SplashPalette { dark ? Self.darkPalette : Self.lightPalette }
    private var appPalette: SplashPalette { colorScheme == .dark ? Self.darkPalette : Self.lightPalette }
    /// True when the app's appearance setting overrides the system's.
    private var crossfades: Bool { dark != (colorScheme == .dark) }

    var body: some View {
        if !finished {
            Canvas { [crossfades, launchPalette, appPalette] context, size in
                let frame = reduceMotion ? .rest : clock.frame
                // the first frames match the launch screen, which ios draws in the system
                // appearance. when the app's own appearance differs, fade to it while the
                // mark draws back, so the cutout opens onto the app's background, not a cut.
                let mix = !crossfades ? 1 : reduceMotion ? 0 : Self.paletteMix(at: frame.elapsed)
                if mix < 1 { draw(in: &context, size: size, frame: frame, palette: launchPalette) }
                if mix > 0 {
                    var top = context
                    top.opacity = mix
                    draw(in: &top, size: size, frame: frame, palette: appPalette)
                }
            }
            .overlay {
                if reduceMotion && crossfades {
                    // no movement: the still mark only crossfades to the app's palette.
                    Canvas { [appPalette] context, size in
                        draw(in: &context, size: size, frame: .rest, palette: appPalette)
                    }
                    .opacity(stillMix)
                }
            }
            .opacity(faded ? 0 : 1)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                if !reduceMotion { clock.start { finished = true } }
                if reduceMotion && crossfades {
                    // after ios has faded the launch screen out, as the moving reveal waits too.
                    withAnimation(.easeOut(duration: 0.2).delay(SplashClock.hold / 1000)) { stillMix = 1 }
                }
            }
            .onChange(of: ready, initial: true) { _, ready in
                guard ready else { return }
                clock.ready = true
                if reduceMotion {
                    // no movement: the mark just fades out.
                    withAnimation(.easeOut(duration: 0.2)) { faded = true } completion: { finished = true }
                }
            }
            .task {
                // never hold the app behind the mark if the session restore hangs.
                try? await Task.sleep(for: .seconds(2))
                clock.ready = true
                if reduceMotion && !faded { finished = true }
            }
        }
    }

    /// How far the colors have moved from the launch palette to the app's,
    /// [ms] after the reveal's clock started: from the end of the launch
    /// screen's own fade to the end of the shortest draw-back, before the
    /// cutout can open.
    private static func paletteMix(at ms: Double) -> Double {
        standard.value(at: min(max((ms - SplashClock.hold) / drawBack, 0), 1))
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, frame: SplashFrame, palette: SplashPalette) {
        let unit = Self.markWidth / Self.pathWidth
        // the cutout must cover the far corners at the end, on a phone or an ipad.
        let halfDiagonal = hypot(size.width, size.height) / 2
        let openScale = max(60, halfDiagonal / (Self.cutoutInradius * unit) * 1.15)

        var scale = 1.0
        var bodyOpacity = 1.0
        var opening = false
        var angle = frame.settle.map(Self.needleAngle(at:)) ?? 0
        if let reveal = frame.reveal {
            if reveal <= Self.drawBack {
                let drawBack = Self.standard.value(at: reveal / Self.drawBack)
                scale = 1 - (1 - Self.drawBackScale) * drawBack
                // a settle cut short by the app being ready eases to rest as the mark draws back.
                angle *= 1 - drawBack
            } else {
                let open = min((reveal - Self.drawBack) / Self.open, 1)
                // grow on a log scale so the zoom reads as even speed, then accelerate out.
                scale = Self.drawBackScale * exp(log(openScale / Self.drawBackScale) * Self.grow.value(at: open))
                // fade the body as it covers the corners, so the screen never flashes solid teal.
                bodyOpacity = 1 - min(max((open - 0.7) / 0.3, 0), 1)
                angle = 0
                opening = true
            }
        }

        // the zoom is fixed on the play cutout's center (49, 50); at rest the mark's own
        // center (50, 50) sits on the screen center, where the launch screen draws it.
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let transform = CGAffineTransform(translationX: -Self.origin.x, y: -Self.origin.y)
            .concatenating(CGAffineTransform(scaleX: unit * scale, y: unit * scale))
            .concatenating(CGAffineTransform(
                translationX: center.x + (Self.origin.x - 50) * unit,
                y: center.y + (Self.origin.y - 50) * unit
            ))
        let cutout = SplashMark.play.applying(transform)

        if !opening {
            // until the cutout opens, the play button stays the background color, as on the
            // launch screen, and the needle turns behind it.
            let turned = CGAffineTransform(translationX: -50, y: -50)
                .concatenating(CGAffineTransform(rotationAngle: angle * .pi / 180))
                .concatenating(CGAffineTransform(translationX: 50, y: 50))
                .concatenating(transform)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(palette.background))
            context.fill(SplashMark.needle.applying(turned), with: palette.shading(turned))
            context.fill(cutout, with: .color(palette.background))
            return
        }

        var backdrop = Path(CGRect(origin: .zero, size: size))
        backdrop.addPath(cutout)
        context.fill(backdrop, with: .color(palette.background), style: FillStyle(eoFill: true))
        var mark = SplashMark.needle.applying(transform)
        mark.addPath(cutout)
        context.opacity = bodyOpacity
        context.fill(mark, with: palette.shading(transform), style: FillStyle(eoFill: true))
    }

    /// The needle's angle in degrees, [ms] into the settle: a damped swing back to rest.
    private static func needleAngle(at ms: Double) -> Double {
        var from = 0.0
        var start = 0.0
        for (to, length, curve) in swings {
            if ms < start + length { return from + (to - from) * curve.value(at: (ms - start) / length) }
            start += length
            from = to
        }
        return 0
    }

    // timing, in milliseconds.
    static let drawBack = 180.0
    static let open = 380.0
    private static let drawBackScale = 0.86
    private static let standard = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.4, y: 0), endControlPoint: UnitPoint(x: 0.2, y: 1))
    private static let grow = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.55, y: 0), endControlPoint: UnitPoint(x: 0.85, y: 1))
    // a kick that leaves fast, then swings that ease in and out.
    private static let kick = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0, y: 0), endControlPoint: UnitPoint(x: 0.2, y: 1))
    private static let swing = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.45, y: 0), endControlPoint: UnitPoint(x: 0.55, y: 1))
    private static let swings: [(Double, Double, UnitCurve)] = [(-12, 110, kick), (7, 140, swing), (-3, 110, swing), (0, 100, swing)]

    // geometry, in the mark's 100-unit path space. the mark spans 96pt, as in LaunchMark.
    private static let markWidth = 96.0
    private static let pathWidth = 84.0
    private static let origin = CGPoint(x: 49, y: 50)
    private static let cutoutInradius = 8.2

    private static let lightPalette = SplashPalette(background: Color(hex: 0xFFFFFF), top: Color(hex: 0x17AB9C), bottom: Color(hex: 0x006B66))
    private static let darkPalette = SplashPalette(background: Color(hex: 0x0A0A0A), top: Color(hex: 0x74F6E5), bottom: Color(hex: 0x0CC3B3))
}

private struct SplashPalette {
    let background: Color
    let top: Color
    let bottom: Color

    /// The vertical gradient in path space (y 8 to 92), carried by the same transform as the mark.
    func shading(_ transform: CGAffineTransform) -> GraphicsContext.Shading {
        .linearGradient(
            Gradient(colors: [top, bottom]),
            startPoint: CGPoint(x: 50, y: 8).applying(transform),
            endPoint: CGPoint(x: 50, y: 92).applying(transform)
        )
    }
}

/// Where the motion is, in milliseconds since each phase started.
private struct SplashFrame {
    var settle: Double?
    var reveal: Double?
    /// Since the clock started.
    var elapsed = 0.0
    static let rest = SplashFrame()
}

/// Advances the reveal one display frame at a time. Each step is capped, so a
/// stalled frame (the first screens building) pauses the motion instead of
/// skipping part of it.
@MainActor @Observable
private final class SplashClock {
    private(set) var frame = SplashFrame()
    /// Set once the app has content; the reveal starts at the next frame after the hold.
    @ObservationIgnored var ready = false
    @ObservationIgnored private var elapsed = 0.0
    @ObservationIgnored private var settleStart: Double?
    @ObservationIgnored private var revealStart: Double?
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var last: CFTimeInterval = 0
    @ObservationIgnored private var onEnd: (() -> Void)?
    // ios crossfades the launch screen out over the app's first frames (about 250ms); any
    // motion before then shows the fading launch mark as a ghost.
    static let hold = 260.0

    func start(onEnd: @escaping () -> Void) {
        guard link == nil else { return }
        self.onEnd = onEnd
        let link = CADisplayLink(target: Ticker(self), selector: #selector(Ticker.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    fileprivate func tick(_ link: CADisplayLink) {
        if last != 0 { elapsed += min((link.timestamp - last) * 1000, 24) }
        last = link.timestamp
        if revealStart == nil && elapsed >= Self.hold {
            if ready {
                revealStart = elapsed
            } else if settleStart == nil {
                // still waiting for content: fill the wait with the needle settle.
                settleStart = elapsed
            }
        }
        frame = SplashFrame(
            settle: settleStart.map { elapsed - $0 },
            reveal: revealStart.map { elapsed - $0 },
            elapsed: elapsed
        )
        if let revealStart, elapsed - revealStart >= SplashReveal.drawBack + SplashReveal.open {
            link.invalidate()
            self.link = nil
            onEnd?()
        }
    }

    // display links hold their target strongly, so a small proxy keeps the clock free. the
    // link runs on the main run loop, so the proxy is main-actor isolated.
    @MainActor
    private final class Ticker: NSObject {
        weak var clock: SplashClock?
        init(_ clock: SplashClock) { self.clock = clock }
        @objc func tick(_ link: CADisplayLink) { clock?.tick(link) }
    }
}

/// The Navigator mark as two shapes in its 100-unit path space: the needle
/// (the outline, with no hole) and the play button inside it. The arcs of the
/// source SVG are converted to cubic curves.
private enum SplashMark {
    private static func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

    static let needle: Path = {
        var path = Path()
        path.move(to: p(87.060, 8.520))
        path.addCurve(to: p(91.047, 8.953), control1: p(88.326, 7.710), control2: p(89.985, 7.890))
        path.addCurve(to: p(91.480, 12.940), control1: p(92.110, 10.015), control2: p(92.290, 11.674))
        path.addCurve(to: p(67.000, 72.000), control1: p(77.870, 33.910), control2: p(86.500, 56.400))
        path.addCurve(to: p(12.940, 91.480), control1: p(51.850, 84.120), control2: p(33.070, 78.410))
        path.addCurve(to: p(8.953, 91.047), control1: p(11.674, 92.290), control2: p(10.015, 92.110))
        path.addCurve(to: p(8.520, 87.060), control1: p(7.890, 89.985), control2: p(7.710, 88.326))
        path.addCurve(to: p(33.000, 28.000), control1: p(22.130, 66.090), control2: p(13.500, 43.600))
        path.addCurve(to: p(87.060, 8.520), control1: p(48.150, 15.880), control2: p(66.930, 21.590))
        path.closeSubpath()
        return path
    }()

    static let play: Path = {
        var path = Path()
        path.move(to: p(45.660, 35.580))
        path.addCurve(to: p(42.433, 35.526), control1: p(44.673, 34.981), control2: p(43.440, 34.960))
        path.addCurve(to: p(40.800, 38.310), control1: p(41.426, 36.091), control2: p(40.802, 37.155))
        path.addLine(to: p(40.800, 61.690))
        path.addCurve(to: p(42.433, 64.474), control1: p(40.802, 62.845), control2: p(41.426, 63.909))
        path.addCurve(to: p(45.660, 64.420), control1: p(43.440, 65.040), control2: p(44.673, 65.019))
        path.addLine(to: p(64.900, 52.740))
        path.addCurve(to: p(66.447, 50.000), control1: p(65.860, 52.161), control2: p(66.447, 51.121))
        path.addCurve(to: p(64.900, 47.260), control1: p(66.447, 48.879), control2: p(65.860, 47.839))
        path.closeSubpath()
        return path
    }()
}
#endif

