import NavigatorKit
import SwiftUI

// The web's Ask Navigator beam: border-beam's `md` preset with the teal
// recolor from lib/navigator-beam.ts, drawn in one Canvas. BorderBeamKit
// renders the same effect, but only in its four fixed palettes, and the web
// replaces those colors with the app's teal. So the layers are rebuilt here
// from the web package's CSS, as the Android app does (NavigatorBeam.kt):
//  - `::before`: a teal wash and an inset shadow, kept to the outer 28
//    points, through the window
//  - `::after`: the teal ring, through the same window
//  - `[data-beam-bloom]`: a white (black in light mode) highlight on that
//    ring, ahead of the window
// The window is a conic mask that turns clockwise from 12 o'clock once
// every `duration` seconds. The numbers, and why they are stronger than the
// web's, live in NavigatorKit's `NavigatorBeamGeometry`.

extension View {
    /// Runs the web's teal border beam around `shape` while `active`. It
    /// fades in over 0.6 s and out over 0.5 s, as on the web, and stays off
    /// under Reduce Motion.
    func navigatorBeam(active: Bool, in shape: some InsettableShape, duration: Double = 4) -> some View {
        modifier(NavigatorBeamModifier(active: active, shape: shape, duration: duration))
    }
}

private typealias Beam = NavigatorBeamGeometry

// the inset shadow never changes with the card, so its bands are worked out once
private let shadowBands = Beam.insetShadowBands()

private struct NavigatorBeamModifier<S: InsettableShape>: ViewModifier {
    let active: Bool
    let shape: S
    let duration: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var opacity: Double = 0
    // keeps the layers on screen while they fade out
    @State private var mounted = false
    // the turn starts from 12 o'clock each time the beam starts, as the
    // web's css animation does
    @State private var start = Date.now
    // the card's size in 8-point steps. the bloom's blur depends on it,
    // and steps keep a card that grows with the reply from redoing the
    // blur on every frame
    @State private var size: CGSize = .zero

    private var running: Bool { active && !reduceMotion }

    func body(content: Content) -> some View {
        content
            .overlay {
                if mounted {
                    let dark = colorScheme == .dark
                    // the blur is worked out once per size and theme, not per frame
                    let bloom = Beam.blurredConicStops(dark ? Beam.bloomDark : Beam.bloomLight,
                                                       sigma: Beam.bloomSigma(width: size.width, height: size.height))
                    TimelineView(.animation) { context in
                        // the web's linear `beam-spin`: one turn per duration
                        let turn = context.date.timeIntervalSince(start)
                            .truncatingRemainder(dividingBy: duration) / duration
                        BeamCanvas(shape: shape, angle: turn * 360, dark: dark, bloom: bloom)
                    }
                    .opacity(opacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .onGeometryChange(for: CGSize.self) { proxy in
                CGSize(width: (proxy.size.width / 8).rounded() * 8, height: (proxy.size.height / 8).rounded() * 8)
            } action: { size = $0 }
            .onChange(of: running, initial: true) { _, on in
                // css `ease` timing, as the web's fade keyframes
                if on {
                    // an answer that starts while the last one fades out keeps turning
                    if !mounted { start = .now }
                    mounted = true
                    withAnimation(.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.6)) { opacity = 1 }
                } else if mounted {
                    withAnimation(.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.5)) {
                        opacity = 0
                    } completion: {
                        if !running { mounted = false }
                    }
                }
            }
    }
}

// the web's --color-1, --color-2 and --color-4. they are the same in both
// themes; --primary is Palette.primary
private enum BeamColor {
    static let color1 = Color(light: 0x54E9D2, dark: 0x54E9D2)
    static let color2 = Color(light: 0x31D2BE, dark: 0x31D2BE)
    static let color4 = Color(light: 0x1B9388, dark: 0x1B9388)
}

/// One frame of the beam. Each frame changes only the conic shadings'
/// start angle.
private struct BeamCanvas<S: InsettableShape>: View {
    let shape: S
    /// The web's `--beam-angle`: degrees clockwise from 12 o'clock.
    let angle: Double
    let dark: Bool
    /// The bloom's highlight, already blurred around the circle.
    let bloom: [Beam.Stop]

    var body: some View {
        Canvas { context, size in
            draw(in: &context, size: size)
        }
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        // a zero-size pass has no edge to light
        guard size.width > 0, size.height > 0 else { return }
        let bounds = Path(CGRect(origin: .zero, size: size))
        let rect = CGRect(origin: .zero, size: size)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        // css conic gradients start at 12 o'clock and SwiftUI's at 3
        // o'clock, so turn back a quarter. turning the shading, not the
        // canvas, keeps the shape still
        let start = Angle.degrees(angle - 90)
        let window = conic(Beam.window, tone: .white, center: center, start: start)
        // css 135deg: the line keeps its angle on a card that is not
        // square, where a corner-to-corner line would turn it
        let line = Beam.gradientLine(width: size.width, height: size.height)
        let ring = shape.inset(by: Beam.ringWidth / 2).path(in: rect)

        // `::before`, in its own layer so its masks stay local
        var glow = context
        glow.opacity = Beam.innerOpacity(dark: dark)
        glow.drawLayer { layer in
            layer.clipToLayer { $0.fill(bounds, with: window) }
            // the wash and shadow fade out within 28 points of the edge.
            // css `mask-composite: add` of the top-and-bottom and the
            // left-and-right fades is a plain union
            layer.clipToLayer { mask in
                mask.fill(bounds, with: edgeFade(length: size.height, vertical: true))
                mask.fill(bounds, with: edgeFade(length: size.width, vertical: false))
            }
            layer.fill(shape.path(in: rect), with: .linearGradient(
                Gradient(colors: [Palette.primary.opacity(Beam.washPrimaryAlpha), BeamColor.color2.opacity(Beam.washColor2Alpha)]),
                startPoint: line.start, endPoint: line.end
            ))
            // the inset shadow's gaussian falloff as 1-point bands; a
            // blurred stroke lost most of its light past the clip
            for (index, coverage) in shadowBands.enumerated() {
                layer.stroke(shape.inset(by: Double(index) + 0.5).path(in: rect),
                             with: .color(Palette.primary.opacity(Beam.shadowAlpha * coverage)), lineWidth: 1)
            }
        }

        // `::after`
        var ringLayer = context
        ringLayer.opacity = Beam.ringOpacity(dark: dark)
        ringLayer.drawLayer { layer in
            layer.clipToLayer { $0.fill(bounds, with: window) }
            layer.stroke(ring, with: .linearGradient(
                Gradient(colors: [BeamColor.color1, BeamColor.color4, BeamColor.color2]),
                startPoint: line.start, endPoint: line.end
            ), lineWidth: Beam.ringWidth)
        }

        // `[data-beam-bloom]`: one stroke, so its opacity needs no layer.
        // the web blurs the highlight before its ring mask; blurring the
        // hairline itself spread its light across 16 points and left
        // almost none on the edge
        var highlight = context
        highlight.opacity = Beam.bloomOpacity(dark: dark) * Beam.bloomEdge
        highlight.stroke(ring, with: conic(bloom, tone: dark ? .white : .black, center: center, start: start),
                         lineWidth: Beam.ringWidth)
    }

    /// A conic shading of `tone` whose alpha follows `stops`.
    private func conic(_ stops: [Beam.Stop], tone: Color, center: CGPoint, start: Angle) -> GraphicsContext.Shading {
        // every stop keeps the same color, so the blend stays on the tone
        let gradient = Gradient(stops: stops.map { .init(color: tone.opacity($0.alpha), location: $0.turn) })
        return .conicGradient(gradient, center: center, angle: start)
    }

    /// `linear-gradient(white, transparent 28px, transparent calc(100% - 28px), white)`
    /// along one axis.
    private func edgeFade(length: Double, vertical: Bool) -> GraphicsContext.Shading {
        let fade = Beam.edgeFadeStops(length: length)
        let colors: [Color] = [.white, .white.opacity(0), .white.opacity(0), .white]
        let gradient = Gradient(stops: zip(colors, fade.locations).map { .init(color: $0, location: $1) })
        let end = vertical ? CGPoint(x: 0, y: fade.end) : CGPoint(x: fade.end, y: 0)
        return .linearGradient(gradient, startPoint: .zero, endPoint: end)
    }
}
