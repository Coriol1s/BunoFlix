import Foundation
import NavigatorPlayerCore
import Testing

/// The skip pill, Up Next and next-episode rules in `PlayerContinuationMath`.
struct PlayerContinuationTests {
    @Test func preloadStartsFiveMinutesBeforeTheCard() {
        // A 45-minute episode with Up Next at 44:25.
        let duration = 45.0 * 60
        let card = duration - 35
        #expect(!PlayerContinuationMath.shouldPreloadNext(position: card - 301, duration: duration, cardTime: card))
        #expect(PlayerContinuationMath.shouldPreloadNext(position: card - 299, duration: duration, cardTime: card))
        #expect(PlayerContinuationMath.shouldPreloadNext(position: card + 5, duration: duration, cardTime: card))
        #expect(!PlayerContinuationMath.shouldPreloadNext(position: duration, duration: duration, cardTime: card))
        #expect(!PlayerContinuationMath.shouldPreloadNext(position: 0, duration: duration, cardTime: card))
    }

    @Test func shortRuntimesPreloadInTheLastQuarter() {
        // 12 minutes: a quarter is 3 minutes, shorter than 5.
        let duration = 12.0 * 60
        let card = duration - 30
        #expect(!PlayerContinuationMath.shouldPreloadNext(position: card - 181, duration: duration, cardTime: card))
        #expect(PlayerContinuationMath.shouldPreloadNext(position: card - 179, duration: duration, cardTime: card))
    }

    @Test func countdown() {
        #expect(PlayerContinuationMath.countdownFraction(remaining: 5, total: 10) == 0.5)
        #expect(PlayerContinuationMath.countdownFraction(remaining: -1, total: 10) == 0)
        #expect(PlayerContinuationMath.countdownFraction(remaining: 3, total: 0) == 0)
        #expect(PlayerContinuationMath.countdownSeconds(remaining: 9.2) == 10)
        #expect(PlayerContinuationMath.countdownSeconds(remaining: 0.1) == 1)
        #expect(PlayerContinuationMath.countdownSeconds(remaining: 0) == 0)
    }

    @Test func versionMatchesByNameThenTechnicalLine() {
        typealias Version = PlayerContinuationMath.Version
        let next = [
            Version(id: "a", title: "Theatrical", technicalLine: "1080p H.264 AAC 2.0"),
            Version(id: "b", title: "Director's cut", technicalLine: "2160p HDR10 HEVC EAC3 5.1"),
        ]
        #expect(PlayerContinuationMath.matchingVersion(current: Version(id: "x", title: "director's cut ", technicalLine: nil), in: next) == "b")
        #expect(PlayerContinuationMath.matchingVersion(current: Version(id: "x", title: "4K", technicalLine: "1080p H.264 AAC 2.0"), in: next) == "a")
        #expect(PlayerContinuationMath.matchingVersion(current: Version(id: "x", title: "4K", technicalLine: "720p"), in: next) == nil)
        #expect(PlayerContinuationMath.matchingVersion(current: Version(id: "x", title: "Theatrical", technicalLine: nil), in: [next[0]]) == nil)
    }

    @Test func fakeSegmentsParse() {
        let segments = PlayerContinuationMath.fakeSegments("intro:5-40, credits:-60,recap:bad,preview:50-20,outro:3", duration: 600)
        #expect(segments == [
            .init(kind: "intro", start: 5, end: 40),
            .init(kind: "credits", start: 540, end: 600),
            .init(kind: "outro", start: 3, end: 600),
        ])
        #expect(PlayerContinuationMath.fakeSegments("credits:-90--30", duration: 600) == [.init(kind: "credits", start: 510, end: 570)])
        #expect(PlayerContinuationMath.fakeSegments("intro:5-40", duration: 0).isEmpty)
    }

    // MARK: Thumb anchor

    private func anchor(_ width: Double, _ height: Double, insets: PlayerInsets = PlayerInsets(), iPhone: Bool = false) -> (PlayerLayoutMetrics, PlayerSkipAnchor) {
        let layout = PlayerLayoutMetrics(width: width, height: height, insets: insets, iPhone: iPhone)
        return (layout, layout.skipAnchor)
    }

    /// Clear of the chrome while it shows, and never past the center.
    private func expectInBounds(_ layout: PlayerLayoutMetrics, _ anchor: PlayerSkipAnchor, height: Double) {
        #expect(anchor.centerFromBottom - anchor.pillHeight / 2 >= layout.subtitleRaisedBottom)
        #expect(anchor.centerFromBottom + anchor.pillHeight / 2 <= height / 2)
        #expect(anchor.touchHeight >= 48)
    }

    @Test func iPhoneLandscapeAnchorsLowOnTheTrailingSide() {
        // iPhone Air in landscape: the housing inset on both sides.
        let (layout, anchor) = anchor(912, 420, insets: PlayerInsets(leading: 62, bottom: 21, trailing: 62), iPhone: true)
        let share = anchor.centerFromBottom / 420
        #expect(share >= 0.30 && share <= 0.35)
        #expect(anchor.trailing == 62)
        #expect(anchor.pillHeight == 40)
        #expect(anchor.fontSize == 15)
        expectInBounds(layout, anchor, height: 420)
    }

    @Test func iPadAnchorsLowAboveTheChrome() {
        // 11-inch iPad, landscape and portrait.
        let (landscape, wide) = anchor(1194, 834, insets: PlayerInsets(top: 24, bottom: 20))
        #expect(wide.centerFromBottom == (834 * 0.2).rounded())
        #expect(wide.pillHeight == 48)
        #expect(wide.touchHeight == 56)
        #expect(wide.fontSize == 18)
        #expect(wide.iconSize == 26)
        #expect(wide.trailing == 32)
        expectInBounds(landscape, wide, height: 834)

        let (portrait, tall) = anchor(834, 1194, insets: PlayerInsets(top: 24, bottom: 20))
        #expect(tall.centerFromBottom == (1194 * 0.2).rounded())
        expectInBounds(portrait, tall, height: 1194)
    }

    @Test func smallWindowsLandInBetween() {
        // A small Stage Manager window: between the phone and tablet shares.
        let (layout, anchor) = anchor(700, 500)
        let share = anchor.centerFromBottom / 500
        #expect(share < PlayerSkipAnchor.shortShare && share > PlayerSkipAnchor.tallShare)
        #expect(anchor.pillHeight == 40)
        expectInBounds(layout, anchor, height: 500)
    }
}
