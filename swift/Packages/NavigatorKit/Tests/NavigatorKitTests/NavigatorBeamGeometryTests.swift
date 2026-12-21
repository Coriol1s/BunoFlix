import Foundation
@testable import NavigatorKit
import Testing

struct NavigatorBeamGeometryTests {
    private typealias Beam = NavigatorBeamGeometry

    @Test func theNormalDistributionMatchesKnownValues() {
        #expect(abs(Beam.normalCDF(0) - 0.5) < 1e-7)
        #expect(abs(Beam.normalCDF(1.959964) - 0.975) < 1e-6)
        #expect(abs(Beam.normalCDF(-1) - 0.158655) < 1e-6)
        #expect(abs(Beam.normalCDF(0.7) + Beam.normalCDF(-0.7) - 1) < 1e-9)
    }

    @Test func theInsetShadowIsHalfStrengthAtItsSpreadAndFadesInward() {
        // box-shadow: inset 0 0 9px 1px, a gaussian of 4.5 points around a 1-point band
        #expect(abs(Beam.insetShadowCoverage(depth: 1) - 0.5) < 1e-5)
        #expect(abs(Beam.insetShadowCoverage(depth: 0) - 0.588) < 1e-3)
        #expect(abs(Beam.insetShadowCoverage(depth: 5.5) - 0.159) < 1e-3)
        #expect(Beam.insetShadowCoverage(depth: 12) < 0.01)
    }

    @Test func theInsetShadowBandsStopUnderOnePercent() {
        let bands = Beam.insetShadowBands()
        #expect(bands.count == 11)
        #expect(bands.allSatisfy { $0 >= 0.01 })
        #expect(zip(bands, bands.dropFirst()).allSatisfy { $0 > $1 })
    }

    @Test func a135DegreeGradientRunsBetweenTheTopLeftAndBottomRightCorners() {
        let square = Beam.gradientLine(width: 100, height: 100)
        #expect(abs(square.start.x) < 1e-9 && abs(square.start.y) < 1e-9)
        #expect(abs(square.end.x - 100) < 1e-9 && abs(square.end.y - 100) < 1e-9)
        // in a wide box the line keeps 45 degrees and passes the corners at its ends, not the diagonal
        let wide = Beam.gradientLine(width: 300, height: 100)
        #expect(abs((wide.end.x - wide.start.x) - (wide.end.y - wide.start.y)) < 1e-9)
        #expect(abs((0 - wide.start.x) + (0 - wide.start.y)) < 1e-9)
        #expect(abs((300 - wide.end.x) + (100 - wide.end.y)) < 1e-9)
    }

    @Test func theEdgeFadeKeepsCSSStopOrderOnShortBoxes() {
        #expect(rounded(Beam.edgeFadeStops(length: 200)) == [200, 0, 0.14, 0.86, 1])
        // a stop before an earlier one moves up to it
        #expect(rounded(Beam.edgeFadeStops(length: 40)) == [40, 0, 0.7, 0.7, 1])
        // shorter than the fade: the line runs to 28 and the far edge never turns white
        #expect(rounded(Beam.edgeFadeStops(length: 20)) == [28, 0, 1, 1, 1])
    }

    @Test func conicStopsInterpolateAndWrapAroundTheCircle() {
        #expect(abs(Beam.conicValue(Beam.window, at: 0.48) - 0.675) < 1e-9)
        #expect(Beam.conicValue(Beam.window, at: 0.6) == 1)
        #expect(Beam.conicValue(Beam.window, at: 1.6) == Beam.conicValue(Beam.window, at: 0.6))
        #expect(Beam.conicValue(Beam.window, at: 0.1) == 0)
    }

    @Test func theWindowIsTheMdPreset() {
        // md is dark until 30% of the turn and from 95%; the sm window ran from 22% to 97%
        #expect(Beam.conicValue(Beam.window, at: 0.29) == 0)
        #expect(Beam.conicValue(Beam.window, at: 0.31) > 0)
        #expect(Beam.conicValue(Beam.window, at: 0.95) == 0)
    }

    @Test func blurringTheBloomSoftensItsPeakAndKeepsItsLight() {
        // 8 points at the mean half side of a 360 by 500 card
        let sigma = Beam.bloomSigma(width: 360, height: 500)
        #expect(abs(sigma - 8 / (2 * .pi * 215)) < 1e-12)
        let blurred = Beam.blurredConicStops(Beam.bloomDark, sigma: sigma)
        let peak = blurred.map(\.alpha).max() ?? 0
        #expect(peak < 0.85 && peak > 0.5)
        #expect(abs(area(Beam.bloomDark) - area(blurred)) < 0.002)
        #expect(abs(Beam.conicValue(blurred, at: 0.3)) < 1e-4)
        #expect(blurred.first?.turn == 0)
        #expect(blurred.last?.turn == 1)
        #expect(zip(blurred, blurred.dropFirst()).allSatisfy { $0.turn <= $1.turn })
    }

    @Test func aNegligibleOrUnmeasuredBlurLeavesTheStopsAlone() {
        #expect(Beam.blurredConicStops(Beam.bloomLight, sigma: 0) == Beam.bloomLight)
        // a card before its first layout has no size, so no finite blur
        #expect(Beam.blurredConicStops(Beam.bloomLight, sigma: Beam.bloomSigma(width: 0, height: 0)) == Beam.bloomLight)
    }

    @Test func aboutHalfTheBloomIsLeftOnTheRing() {
        #expect(abs(Beam.bloomEdge - 0.537) < 1e-3)
    }

    private func rounded(_ fade: (end: Double, locations: [Double])) -> [Double] {
        ([fade.end] + fade.locations).map { ($0 * 100).rounded() / 100 }
    }

    private func area(_ stops: [Beam.Stop]) -> Double {
        zip(stops, stops.dropFirst()).reduce(0) { $0 + ($1.1.turn - $1.0.turn) * ($1.0.alpha + $1.1.alpha) / 2 }
    }
}
