import CoreGraphics
import Foundation

/// The numbers behind Ask Navigator's teal border beam: border-beam's `md`
/// preset (the web's node_modules/border-beam) with the recolor from
/// lib/navigator-beam.ts, and the stronger strengths the phone apps use.
/// Kept free of SwiftUI so tests cover it; the app draws it in
/// `NavigatorBeam.swift`. Ported from the Android `NavigatorBeam.kt`.
///
/// Sizes are css px read as points. The strengths, the ring width and the
/// wash are raised above the web's: at the web's values the beam read too
/// dim on a phone, over artwork and in daylight. The web's values are noted
/// beside each.
public enum NavigatorBeamGeometry {
    /// One stop of a conic gradient: `alpha` at `turn` (0 to 1) clockwise
    /// from 12 o'clock, as css conic gradients count.
    public struct Stop: Sendable, Equatable {
        public let turn: Double
        public let alpha: Double

        public init(turn: Double, alpha: Double) {
            self.turn = turn
            self.alpha = alpha
        }
    }

    /// `linear-gradient(135deg, ...)` for both the wash and the ring.
    public static let gradientDegrees = 135.0

    /// The ring and the bloom are this wide; the `md` preset's `borderWidth` is 1px.
    public static let ringWidth = 1.5

    /// The `::before` mask keeps the wash to this far in from each edge, fading linearly.
    public static let edgeFade = 28.0

    /// `box-shadow: inset 0 0 9px 1px color-mix(in oklab, var(--primary) 20%, transparent)`, at 35% here.
    public static let shadowBlur = 9.0
    public static let shadowSpread = 1.0
    public static let shadowAlpha = 0.35

    /// The bloom's `filter: blur(8px)`; css blur lengths are a standard deviation.
    public static let bloomBlur = 8.0

    /// The wash's primary and `--color-2` alphas; the web mixes in 18% and 10%.
    public static let washPrimaryAlpha = 0.28
    public static let washColor2Alpha = 0.16

    /// The `::before` layer. The `md` preset (`sizeThemePresets.md`) has 0.42 and 0.26.
    public static func innerOpacity(dark: Bool) -> Double { dark ? 0.8 : 0.5 }

    /// The ring carries the beam, so it gains the most; the `md` preset has 0.26 and 0.12.
    public static func ringOpacity(dark: Bool) -> Double { dark ? 0.9 : 0.55 }

    /// The `md` preset has 0.24 and 0.34.
    public static func bloomOpacity(dark: Bool) -> Double { dark ? 0.6 : 0.5 }

    /// The `md` conic window shared by `::before` and `::after`: dark until
    /// 30% of the turn, full from 52% to 80%, dark again from 95%.
    public static let window: [Stop] = stops([
        (0, 0), (0.30, 0), (0.36, 0.1), (0.44, 0.35), (0.52, 1),
        (0.80, 1), (0.86, 0.35), (0.92, 0.1), (0.95, 0), (1, 0),
    ])

    /// The bloom's highlight in dark mode, drawn white.
    public static let bloomDark: [Stop] = stops([
        (0, 0), (0.58, 0), (0.62, 0.03), (0.65, 0.08), (0.67, 0.2), (0.69, 0.45), (0.70, 0.85),
        (0.705, 0.85), (0.715, 0.45), (0.73, 0.2), (0.75, 0.08), (0.78, 0.03), (0.82, 0), (1, 0),
    ])

    /// The bloom's highlight in light mode, drawn black.
    public static let bloomLight: [Stop] = stops([
        (0, 0), (0.58, 0), (0.62, 0.02), (0.65, 0.08), (0.67, 0.2), (0.69, 0.4), (0.70, 0.6),
        (0.705, 0.6), (0.715, 0.4), (0.73, 0.2), (0.75, 0.08), (0.78, 0.02), (0.82, 0), (1, 0),
    ])

    /// How much of the blurred bloom is left on the ring. The web blurs
    /// the bloom before its ring mask, so at the ring the blur pulls in
    /// the transparency from outside the box: about half remains.
    public static let bloomEdge = normalCDF(0.5 * ringWidth / bloomBlur)

    /// The start and end points of a css `linear-gradient` at `degrees`
    /// across a `width` by `height` box: the line runs through the center,
    /// and the corners it leaves and reaches sit exactly on its ends. A
    /// plain corner-to-corner line turns the angle on any box that is not
    /// square.
    public static func gradientLine(width: Double, height: Double, degrees: Double = gradientDegrees) -> (start: CGPoint, end: CGPoint) {
        let radians = degrees * .pi / 180
        let dx = sin(radians)
        let dy = -cos(radians)
        let half = (abs(width * dx) + abs(height * dy)) / 2
        let cx = width / 2
        let cy = height / 2
        return (CGPoint(x: cx - dx * half, y: cy - dy * half), CGPoint(x: cx + dx * half, y: cy + dy * half))
    }

    /// The `::before` edge fade along one side of `length`:
    /// `linear-gradient(white, transparent F, transparent calc(100% - F), white)`.
    /// Returns where the gradient line ends and its four stop locations
    /// (0 to 1 along it), after css moves a stop that falls before an
    /// earlier one up to it. The line runs past `length` only when `fade`
    /// is longer than the box.
    public static func edgeFadeStops(length: Double, fade: Double = edgeFade) -> (end: Double, locations: [Double]) {
        let second = fade
        let third = max(length - fade, second)
        let fourth = max(length, third)
        return (fourth, [0, second / fourth, third / fourth, 1])
    }

    /// How much of an inset box-shadow's color shows `depth` in from the
    /// edge, for a css `blur` radius (twice the standard deviation) and
    /// `spread`.
    public static func insetShadowCoverage(depth: Double, blur: Double = shadowBlur, spread: Double = shadowSpread) -> Double {
        1 - normalCDF((depth - spread) / (blur / 2))
    }

    /// The inset shadow as 1-point bands from the edge inward, each band's
    /// coverage at its middle. The list stops where a band would show under
    /// 1% of the color.
    public static func insetShadowBands() -> [Double] {
        var bands: [Double] = []
        while true {
            let coverage = insetShadowCoverage(depth: Double(bands.count) + 0.5)
            if coverage < 0.01 { return bands }
            bands.append(coverage)
        }
    }

    /// The bloom's blur as a fraction of a turn for a `width` by `height`
    /// card. 8 points spans fewer degrees far from the center; the mean
    /// half side stands in for the whole edge.
    public static func bloomSigma(width: Double, height: Double) -> Double {
        bloomBlur / (2 * .pi * (width + height) / 4)
    }

    /// The value of `stops` at `turn`, wrapping around the circle.
    public static func conicValue(_ stops: [Stop], at turn: Double) -> Double {
        guard let first = stops.first else { return 0 }
        let u = turn - turn.rounded(.down)
        if u <= first.turn { return first.alpha }
        for index in stops.indices.dropFirst() {
            let end = stops[index]
            guard u <= end.turn else { continue }
            let start = stops[index - 1]
            if end.turn <= start.turn { return end.alpha }
            return start.alpha + (end.alpha - start.alpha) * (u - start.turn) / (end.turn - start.turn)
        }
        return stops[stops.count - 1].alpha
    }

    /// `stops` blurred around the circle by a gaussian of `sigma` turns,
    /// resampled finely enough to keep the softened peak. This stands in
    /// for the web's blur before its ring mask: blurring the hairline
    /// itself spread its light across 16 points and left almost nothing.
    public static func blurredConicStops(_ stops: [Stop], sigma: Double) -> [Stop] {
        guard sigma.isFinite, sigma > 1e-4,
              let first = stops.firstIndex(where: { $0.alpha > 0 }),
              let last = stops.lastIndex(where: { $0.alpha > 0 }) else { return stops }
        let reach = 4 * sigma
        let low = max(stops[max(first - 1, 0)].turn - reach, 0)
        let high = min(stops[min(last + 1, stops.count - 1)].turn + reach, 1)
        let taps = 24
        let offsets = (-taps...taps).map { Double($0) * reach / Double(taps) }
        let weights = offsets.map { exp(-0.5 * ($0 / sigma) * ($0 / sigma)) }
        let total = weights.reduce(0, +)
        func blurred(_ turn: Double) -> Double {
            var value = 0.0
            for (offset, weight) in zip(offsets, weights) {
                value += weight * conicValue(stops, at: turn - offset)
            }
            return value / total
        }
        // two samples per sigma keep the softened peak within a percent of its true height
        let count = min(max(Int((high - low) / (sigma / 2)), 24), 240)
        var result: [Stop] = []
        if low > 0 { result.append(Stop(turn: 0, alpha: blurred(0))) }
        for index in 0...count {
            let turn = low + (high - low) * Double(index) / Double(count)
            result.append(Stop(turn: turn, alpha: blurred(turn)))
        }
        if high < 1 { result.append(Stop(turn: 1, alpha: blurred(1))) }
        return result
    }

    /// The standard normal cumulative distribution, within about 1e-7
    /// (Abramowitz and Stegun 7.1.26).
    public static func normalCDF(_ x: Double) -> Double {
        let z = abs(x) / 2.0.squareRoot()
        let t = 1 / (1 + 0.3275911 * z)
        let poly = t * (0.254829592 + t * (-0.284496736 + t * (1.421413741 + t * (-1.453152027 + t * 1.061405429))))
        let erf = 1 - poly * exp(-z * z)
        return x >= 0 ? 0.5 * (1 + erf) : 0.5 * (1 - erf)
    }

    private static func stops(_ pairs: [(Double, Double)]) -> [Stop] {
        pairs.map { Stop(turn: $0.0, alpha: $0.1) }
    }
}
