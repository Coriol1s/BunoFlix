import Foundation
@testable import NavigatorKit
import Testing

// Ported from the desktop tests: scripts/test-skip-segments.cjs,
// test-skip-providers.cjs, test-skip-button-recovery.cjs and
// test-playback-completion.cjs.

private func segment(_ kind: SkipSegment.Kind, _ start: Double, _ end: Double, _ source: SkipSegment.Source = .jellyfin,
                     _ trust: SkipSegment.Trust = .exact, confidence: Double? = nil) -> SkipSegment {
    SkipSegment(kind: kind, start: start, end: end, source: source, trust: trust, confidence: confidence)
}

private let askAll: [SkipSegment.Kind: SkipSegmentAction] = [.intro: .ask, .recap: .ask, .credits: .ask, .preview: .ask, .commercial: .ask]
private let skipAll: [SkipSegment.Kind: SkipSegmentAction] = [.intro: .skip, .recap: .skip, .credits: .skip, .preview: .skip, .commercial: .skip]

struct SkipSegmentMergeTests {
    // scripts/fixtures/modern-family-s08e16-skips.json, as the providers
    // return it after their own checks. The runtime is 22:22.1.
    let modernFamilyDuration = 1342.1
    /// TheIntroDB averages credits from 10:41 with no end and confidence 0.
    let theIntroDBCredits = segment(.credits, 641.366, .infinity, .theIntroDB, .verified, confidence: 0)
    let skipDBExact = [
        segment(.intro, 65.7, 78, .skipDB, .exact, confidence: 0.9),
        segment(.credits, 1263, 1342.1, .skipDB, .exact, confidence: 0.9),
    ]
    let skipDBOtherRelease = [
        segment(.intro, 65.7, 78, .skipDB, .unverified, confidence: 0.6),
        segment(.credits, 1263, 1342.1, .skipDB, .unverified, confidence: 0.6),
    ]

    @Test func modernFamilyExactReleaseGetsARealIntroAndClosingCredits() {
        let plan = SkipSegmentPlan.merge(jellyfin: [], online: [theIntroDBCredits] + skipDBExact, duration: modernFamilyDuration)
        #expect(plan.map { [$0.kind.rawValue, "\($0.start)", "\($0.end)", $0.source.rawValue] } == [
            ["intro", "65.7", "78.0", "skipDB"], ["credits", "1263.0", "1342.1", "skipDB"],
        ])
        #expect(SkipSegmentPlan.active(at: 15 * 60 + 50, segments: plan, actions: askAll) == nil,
                "Half the episode must never become skippable")
    }

    @Test func modernFamilyCreditsWithoutAnEndAreNeverSkippable() {
        // Null end, low confidence and a start before half the runtime.
        for confidence in [0, 0.3, nil] as [Double?] {
            var credits = theIntroDBCredits
            credits.confidence = confidence
            let plan = SkipSegmentPlan.merge(jellyfin: [], online: [credits], duration: 1290)
            #expect(plan.isEmpty)
        }
    }

    @Test func otherReleaseKeepsOnlyItsShortOpeningRange() {
        let plan = SkipSegmentPlan.merge(jellyfin: [], online: [theIntroDBCredits] + skipDBOtherRelease, duration: 1290)
        #expect(plan.count == 1)
        #expect(plan.first?.kind == .intro)
        #expect(plan.first?.trust == .unverified)
        #expect(plan.first?.start == 65.7, "A runtime difference never shifts the intro")
    }

    @Test func creditsFromZeroAreDropped() {
        let plan = SkipSegmentPlan.merge(jellyfin: [], online: [
            segment(.intro, 76.618, 89.131, .theIntroDB, .verified),
            segment(.credits, 0, .infinity, .theIntroDB, .verified),
        ], duration: 1292)
        #expect(plan.map(\.kind) == [.intro], "A valid intro survives invalid credits")
        #expect(SkipSegmentPlan.active(at: 950, segments: plan, actions: askAll) == nil)
        #expect(SkipSegmentPlan.active(at: 80, segments: plan, actions: askAll)?.kind == .intro)
    }

    @Test func invalidPrimaryCreditsLetAValidFallbackThrough() {
        let plan = SkipSegmentPlan.merge(jellyfin: [], online: [
            segment(.credits, 0, .infinity, .theIntroDB, .verified),
            segment(.credits, 1260, .infinity, .introDB, .verified),
        ], duration: 1292)
        #expect(SkipSegmentPlan.active(at: 1265, segments: plan, actions: askAll)?.source == .introDB)
    }

    @Test func openingTitlesLabelledAsCreditsAreDropped() {
        // Breaking Bad S5E14.
        let plan = SkipSegmentPlan.merge(jellyfin: [], online: [
            segment(.credits, 291, 307, .theIntroDB, .verified, confidence: 0.1),
            segment(.credits, 2787, 2846, .theIntroDB, .verified, confidence: 0.175),
        ], duration: 2847)
        #expect(plan.map(\.start) == [2787])
    }

    @Test func creditsMustStartInTheSecondHalf() {
        #expect(SkipSegmentPlan.merge(jellyfin: [segment(.credits, 999, 2000)], online: [], duration: 2000).isEmpty)
        #expect(SkipSegmentPlan.merge(jellyfin: [segment(.credits, 1000, 2100)], online: [], duration: 2000).map(\.end) == [2000])
    }

    @Test func introsAndRecapsAfterHalfTheRuntimeAreDropped() {
        let plan = SkipSegmentPlan.merge(jellyfin: [segment(.intro, 1100, 1160), segment(.recap, 10, 40)], online: [], duration: 2000)
        #expect(plan.map(\.kind) == [.recap])
    }

    @Test func clampsToTheRuntimeAndDropsEmptyRanges() {
        let plan = SkipSegmentPlan.merge(jellyfin: [
            segment(.intro, -3, 60),
            segment(.credits, 1900, 2050),
            segment(.recap, 70, 70),
            segment(.preview, 90, 80),
        ], online: [], duration: 2000)
        #expect(plan.map { [$0.start, $0.end] } == [[0, 60], [1900, 2000]])
        #expect(SkipSegmentPlan.merge(jellyfin: [segment(.intro, 0, 60)], online: [], duration: 0).isEmpty)
    }

    @Test func joinsTouchingSegmentsOfOneKind() {
        let plan = SkipSegmentPlan.merge(jellyfin: [segment(.intro, 30, 60), segment(.intro, 60.2, 90), segment(.recap, 90, 100)],
                                         online: [], duration: 2000)
        #expect(plan.map { [$0.start, $0.end] } == [[30, 90], [90, 100]])
    }

    @Test func postCreditsSceneBetweenTwoCreditsRangesGetsNoPill() {
        let plan = SkipSegmentPlan.merge(jellyfin: [], online: [
            segment(.intro, 0, 90, .theIntroDB, .verified),
            segment(.credits, 3200, 3300, .theIntroDB, .verified),
            segment(.credits, 3500, .infinity, .theIntroDB, .verified),
            segment(.intro, 2, 95, .introDB, .verified),
            segment(.recap, 100, 130, .introDB, .verified),
            segment(.credits, 3000, 3600, .introDB, .verified),
        ], duration: 3600)
        #expect(Set(plan.filter { $0.kind == .intro }.map(\.source)) == [.theIntroDB], "Never two sources for one kind")
        #expect(plan.first { $0.kind == .recap }?.source == .introDB, "A lower source fills a missing kind")
        #expect(plan.filter { $0.kind == .credits }.count == 2)
        #expect(SkipSegmentPlan.active(at: 92, segments: plan, actions: askAll) == nil, "The fallback intro cannot come back")
        #expect(SkipSegmentPlan.active(at: 3250, segments: plan, actions: askAll)?.end == 3300)
        #expect(SkipSegmentPlan.active(at: 3300, segments: plan, actions: askAll) == nil)
        #expect(SkipSegmentPlan.active(at: 3400, segments: plan, actions: askAll) == nil, "No pill during the post-credits scene")
        #expect(SkipSegmentPlan.active(at: 3500, segments: plan, actions: askAll)?.end == 3600)
        #expect(SkipSegmentPlan.active(at: 90, segments: plan, actions: askAll) == nil, "Hide at the exact end")
    }

    @Test func jellyfinWinsAndOverlappingOnlineRangesAreDropped() {
        let plan = SkipSegmentPlan.merge(jellyfin: [segment(.intro, 60, 120)], online: [
            segment(.intro, 58, 118, .skipDB, .exact),
            // Overlaps the Jellyfin intro by 10 s: dropped even as a recap.
            segment(.recap, 110, 140, .skipDB, .exact),
            segment(.credits, 1800, 1900, .skipDB, .exact),
        ], duration: 2000)
        #expect(plan.map(\.source) == [.jellyfin, .skipDB])
        #expect(plan.map(\.kind) == [.intro, .credits])

        let touching = SkipSegmentPlan.merge(jellyfin: [segment(.intro, 60, 120)],
                                             online: [segment(.recap, 118.5, 140, .skipDB, .exact)], duration: 2000)
        #expect(touching.map(\.kind) == [.intro, .recap], "An overlap of 2 s or less is kept")
    }

    @Test func skipDBBeatsSoundTheIntroDBPerKind() {
        let plan = SkipSegmentPlan.merge(jellyfin: [], online: skipDBExact + [
            segment(.intro, 80, 92, .theIntroDB, .verified),
            segment(.recap, 1, 12, .theIntroDB, .verified),
        ], duration: modernFamilyDuration)
        #expect(plan.first { $0.kind == .intro }?.source == .skipDB)
        #expect(plan.first { $0.kind == .credits }?.source == .skipDB)
        #expect(plan.first { $0.kind == .recap }?.source == .theIntroDB, "Priority is per kind")
    }

    @Test func priorityOrder() {
        func winner(_ online: [SkipSegment]) -> SkipSegment.Source? {
            SkipSegmentPlan.merge(jellyfin: [], online: online, duration: 1342.1).first { $0.kind == .intro }?.source
        }
        let weak = segment(.intro, 80, 92, .theIntroDB, .verified, confidence: 0.2)
        let introDB = segment(.intro, 74, 87, .introDB, .verified)
        #expect(winner([weak, skipDBExact[0]]) == .skipDB, "A release-matched alternative beats weak consensus")
        #expect(winner([weak]) == .theIntroDB, "Weak consensus stays when nothing is better")
        #expect(winner([weak, introDB]) == .introDB, "IntroDB beats TheIntroDB under 0.5")
        #expect(winner([segment(.intro, 80, 92, .theIntroDB, .verified, confidence: 0.5), introDB]) == .theIntroDB)
        #expect(winner([segment(.intro, 80, 92, .theIntroDB, .verified), introDB]) == .theIntroDB, "No confidence counts as sound")
        let unverifiedSkipDB = segment(.intro, 72.7, 85.3, .skipDB, .unverified, confidence: 0.6)
        #expect(winner([unverifiedSkipDB, segment(.intro, 300, 320, .theIntroDB, .unverified)]) == .skipDB)
        #expect(winner([unverifiedSkipDB, segment(.intro, 80, 100, .theIntroDB, .verified, confidence: 0.3)]) == .theIntroDB,
                "An uncertain SkipDB intro never beats sound timing")
    }

    @Test func viewerOrderPicksTheProviderWithinATier() {
        func winner(_ online: [SkipSegment], _ order: [SkipSegment.Source]) -> SkipSegment.Source? {
            SkipSegmentPlan.merge(jellyfin: [], online: online, duration: 1342.1, order: order).first { $0.kind == .intro }?.source
        }
        let sound = [skipDBExact[0], segment(.intro, 80, 92, .theIntroDB, .verified), segment(.intro, 74, 87, .introDB, .verified)]
        #expect(winner(sound, [.skipDB, .theIntroDB, .introDB]) == .skipDB)
        #expect(winner(sound, [.introDB, .skipDB, .theIntroDB]) == .introDB)
        #expect(winner(sound, [.theIntroDB, .introDB, .skipDB]) == .theIntroDB)
        #expect(winner(Array(sound.dropFirst()), [.skipDB, .introDB]) == .introDB, "A missing provider goes last")
    }

    @Test func orderNeverLiftsAnUnverifiedTimingAboveASoundOne() {
        let unverifiedSkipDB = segment(.intro, 72.7, 85.3, .skipDB, .unverified, confidence: 0.6)
        let weak = segment(.intro, 80, 100, .theIntroDB, .verified, confidence: 0.3)
        let introDB = segment(.intro, 200, 215, .introDB, .verified)
        let plan = SkipSegmentPlan.merge(jellyfin: [], online: [unverifiedSkipDB, weak], duration: 1342.1,
                                         order: [.skipDB, .theIntroDB, .introDB])
        #expect(plan.first?.source == .theIntroDB)
        let first = SkipSegmentPlan.merge(jellyfin: [], online: [weak, introDB], duration: 1342.1,
                                          order: [.theIntroDB, .introDB, .skipDB])
        #expect(first.first?.source == .introDB, "Weak TheIntroDB consensus stays below sound timings")
        let jellyfin = SkipSegmentPlan.merge(jellyfin: [segment(.intro, 60, 90)], online: [introDB], duration: 1342.1,
                                             order: [.introDB])
        #expect(jellyfin.map(\.source) == [.jellyfin], "Jellyfin always comes first")
    }

    @Test func corroborationPromotesAnUnverifiedIntro() {
        let unverified = segment(.intro, 72.7, 85.3, .skipDB, .unverified, confidence: 0.6)
        let agreeing = SkipSegmentPlan.merge(jellyfin: [], online: [
            unverified, segment(.intro, 73, 85, .theIntroDB, .unverified, confidence: 0.4),
        ], duration: 1290)
        #expect(agreeing.first?.source == .skipDB)
        #expect(agreeing.first?.trust == .verified)

        let introDB = SkipSegmentPlan.merge(jellyfin: [], online: [unverified, segment(.intro, 74, 87, .introDB, .verified)], duration: 1290)
        #expect(introDB.first?.source == .skipDB)
        #expect(introDB.first?.trust == .verified)

        let oneEdge = SkipSegmentPlan.merge(jellyfin: [], online: [unverified, segment(.intro, 73, 96, .introDB, .verified)], duration: 1290)
        #expect(oneEdge.first?.source == .introDB, "Both edges must agree")

        let sameProvider = SkipSegmentPlan.merge(jellyfin: [], online: [
            segment(.intro, 100, 120, .theIntroDB, .unverified), segment(.intro, 101, 121, .theIntroDB, .unverified),
        ], duration: 1309.5)
        #expect(sameProvider.count == 2)
        #expect(sameProvider.allSatisfy { $0.trust == .unverified }, "One provider cannot corroborate itself")
    }

    @Test func unverifiedSegmentsMustBeShortConcreteEarlyIntros() {
        func kept(_ item: SkipSegment) -> Bool {
            !SkipSegmentPlan.merge(jellyfin: [], online: [item], duration: 1290).isEmpty
        }
        #expect(kept(segment(.intro, 72.7, 85.3, .skipDB, .unverified)))
        #expect(!kept(segment(.intro, -.infinity, 85.3, .skipDB, .unverified)), "Open start")
        #expect(!kept(segment(.intro, 72.7, .infinity, .skipDB, .unverified)), "Open end")
        #expect(!kept(segment(.intro, 72.7, 250, .skipDB, .unverified)), "Longer than 120 s")
        #expect(!kept(segment(.intro, 600, 660, .skipDB, .unverified)), "Ends after half the runtime")
        #expect(!kept(segment(.recap, 72.7, 85.3, .skipDB, .unverified)))
        #expect(!kept(segment(.credits, 1260, 1290, .theIntroDB, .unverified)))
    }

    @Test func onlineSegmentsAutoSkipOnlyOnExactConfidentMatches() {
        #expect(SkipSegmentPlan.action(for: segment(.intro, 0, 60), preferred: .skip) == .skip)
        #expect(SkipSegmentPlan.action(for: segment(.intro, 0, 60, .skipDB, .exact, confidence: 0.9), preferred: .skip) == .skip)
        #expect(SkipSegmentPlan.action(for: segment(.intro, 0, 60, .skipDB, .exact), preferred: .skip) == .skip)
        #expect(SkipSegmentPlan.action(for: segment(.intro, 0, 60, .skipDB, .exact, confidence: 0.79), preferred: .skip) == .ask)
        #expect(SkipSegmentPlan.action(for: segment(.intro, 0, 60, .theIntroDB, .verified), preferred: .skip) == .ask)
        #expect(SkipSegmentPlan.action(for: segment(.intro, 0, 60, .theIntroDB, .unverified), preferred: .skip) == .ask)
        #expect(SkipSegmentPlan.action(for: segment(.intro, 0, 60, .theIntroDB, .unverified), preferred: .off) == .off)
    }
}

struct SkipSegmentActiveTests {
    let segments = [
        segment(.intro, 30, 90, .theIntroDB, .verified),
        segment(.recap, 100, 120, .introDB, .verified),
        segment(.credits, 1800, 1850, .theIntroDB, .verified),
        segment(.credits, 1900, 2000, .theIntroDB, .verified),
    ]

    @Test func introIsOfferedTwoSecondsEarly() {
        #expect(SkipSegmentPlan.active(at: 27.99, segments: segments, actions: askAll) == nil)
        #expect(SkipSegmentPlan.active(at: 28, segments: segments, actions: askAll)?.kind == .intro)
        #expect(SkipSegmentPlan.active(at: 1799, segments: segments, actions: askAll) == nil, "Credits are never offered early")
        let overlapping = [segment(.recap, 0, 30)] + segments
        #expect(SkipSegmentPlan.active(at: 29, segments: overlapping, actions: askAll)?.kind == .recap,
                "A playing recap wins over an upcoming intro")
    }

    @Test func offRespectsTheViewerAndShortSegmentsAreIgnored() {
        var actions = askAll
        actions[.intro] = .off
        #expect(SkipSegmentPlan.active(at: 45, segments: segments, actions: actions) == nil)
        let short = [segment(.intro, 10, 12.5), segment(.recap, 20, 20.8)]
        #expect(SkipSegmentPlan.active(at: 11, segments: short, actions: askAll) == nil, "Ask needs 3 s")
        #expect(SkipSegmentPlan.active(at: 11, segments: short, actions: skipAll)?.kind == .intro, "Skip needs 1 s")
        #expect(SkipSegmentPlan.active(at: 20.5, segments: short, actions: skipAll) == nil)
    }

    @Test func defaultActionsLeavePreviewsAndCommercialsOff() {
        let plan = [segment(.preview, 1950, 2000), segment(.commercial, 500, 560)]
        #expect(SkipSegmentPlan.active(at: 1960, segments: plan, actions: [:]) == nil)
        #expect(SkipSegmentPlan.active(at: 520, segments: plan, actions: [:]) == nil)
        #expect(SkipSegmentPlan.active(at: 45, segments: segments, actions: [:])?.kind == .intro)
    }
}

struct SkipSegmentStateTests {
    let segments = [
        segment(.intro, 30, 90),
        segment(.recap, 100, 120),
        segment(.credits, 1800, 1850),
        segment(.credits, 1900, 2000),
    ]

    @Test func rearmAfterSeekAndStaleSeekEcho() {
        var state = SkipSegmentState(position: 45)
        let intro = segments[0]
        state.markSkipped(intro)
        #expect(state.active(at: 45, segments: segments, actions: askAll) == nil, "A stale playhead echo cannot bring it back")
        #expect(state.active(at: 29, segments: segments, actions: askAll) == nil, "Nor can the lead-in")
        state.rearm(afterSeekTo: 89.95)
        #expect(state.active(at: 89.95, segments: segments, actions: askAll) == nil,
                "A seek landing just before the end does not re-arm the intro")
        state.rearm(afterSeekTo: 130)
        state.rearm(afterSeekTo: 50)
        #expect(state.active(at: 50, segments: segments, actions: askAll)?.kind == .intro, "A deliberate rewind re-arms it")

        state.markSkipped(intro)
        state.markSkipped(segments[1])
        #expect(state.active(at: 119.95, segments: segments, actions: askAll) == nil)
        state.markSkipped(segments[2])
        state.rearm(afterSeekTo: 1849.95)
        #expect(state.active(at: 1849.95, segments: segments, actions: askAll) == nil)
        #expect(state.active(at: 1870, segments: segments, actions: askAll) == nil, "No pill for the scene between credits")
        #expect(state.active(at: 1920, segments: segments, actions: askAll)?.end == 2000, "Later credits stay skippable")

        state.rearm(afterSeekTo: 0)
        #expect(state.active(at: 45, segments: segments, actions: askAll)?.kind == .intro, "Rewinding to the start re-arms every segment")
        #expect(state.skipped.isEmpty)
    }

    @Test func autoSkipOnlyWhenPlaybackCrossesTheStart() {
        var state = SkipSegmentState(position: 29.8)
        #expect(state.autoSkip(advancingTo: 30.05, segments: segments, actions: skipAll) == segments[0])
        #expect(state.isSkipped(segments[0]))
        #expect(state.autoSkip(advancingTo: 30.3, segments: segments, actions: skipAll) == nil, "Only once")

        var seeked = SkipSegmentState(position: 10)
        seeked.rearm(afterSeekTo: 50)
        #expect(seeked.autoSkip(advancingTo: 50.25, segments: segments, actions: skipAll) == nil, "Never after a seek into the middle")
        #expect(seeked.active(at: 50.25, segments: segments, actions: skipAll)?.kind == .intro, "It asks instead")

        var jumped = SkipSegmentState(position: 10)
        #expect(jumped.autoSkip(advancingTo: 50, segments: segments, actions: skipAll) == nil, "A jump between ticks is a seek")

        var asking = SkipSegmentState(position: 29.8)
        #expect(asking.autoSkip(advancingTo: 30.05, segments: segments, actions: askAll) == nil)

        var fromStart = SkipSegmentState(position: 0)
        let opening = [segment(.intro, 0, 60)]
        #expect(fromStart.autoSkip(advancingTo: 0.25, segments: opening, actions: skipAll) == opening[0], "An intro at 0 skips from the start")

        var online = SkipSegmentState(position: 29.8)
        let verified = [segment(.intro, 30, 90, .theIntroDB, .verified)]
        #expect(online.autoSkip(advancingTo: 30.05, segments: verified, actions: skipAll) == nil, "Online timings that are not exact only ask")
    }

    @Test func undoAsksFromThenOn() throws {
        var state = SkipSegmentState(position: 29.8)
        let skipped = state.autoSkip(advancingTo: 30.05, segments: segments, actions: skipAll)
        let intro = try #require(skipped)
        state.undoSkip(intro)
        #expect(!state.isSkipped(intro))
        #expect(state.action(for: intro, actions: skipAll) == .ask)
        #expect(state.autoSkip(advancingTo: 30.25, segments: segments, actions: skipAll) == nil)
        #expect(state.active(at: 30.25, segments: segments, actions: skipAll) == intro)
    }
}

struct UpNextTests {
    static let fallbackCases: [(minutes: Double, expected: Double)] = [
        (25, 1470), (45, 2665), (55, 3260), (40, 2365), (50, 2960), (10, 570),
    ]

    @Test(arguments: fallbackCases)
    func fallbackTimes(minutes: Double, expected: Double) {
        #expect(SkipSegmentPlan.upNextTime(segments: [], duration: minutes * 60) == expected)
    }

    @Test func shortEpisodesHaveNoFallback() {
        #expect(SkipSegmentPlan.upNextTime(segments: [], duration: 9 * 60) == nil)
        #expect(SkipSegmentPlan.upNextTime(segments: [], duration: 0) == nil)
        // Credits that reach the end still work for a short episode.
        #expect(SkipSegmentPlan.upNextTime(segments: [segment(.credits, 500, 538)], duration: 540) == 500)
    }

    @Test func creditsThatReachTheEndWin() {
        let duration = 1342.1
        let credits = segment(.credits, 1263, 1340)
        #expect(SkipSegmentPlan.upNextTime(segments: [credits], duration: duration) == 1263)
        #expect(SkipSegmentPlan.creditsReachEnd(credits, duration: duration))
        let early = segment(.credits, 1200, 1300)
        #expect(!SkipSegmentPlan.creditsReachEnd(early, duration: duration))
        #expect(SkipSegmentPlan.upNextTime(segments: [early], duration: duration) == duration - 30)
        // With a post-credits scene, the last credits range counts.
        let split = [segment(.credits, 3200, 3300), segment(.credits, 3500, 3600)]
        #expect(SkipSegmentPlan.endCredits(in: split, duration: 3600)?.start == 3500)
        #expect(SkipSegmentPlan.upNextTime(segments: split, duration: 3600) == 3500)
    }

    @Test func fallbackNeedsTwentySecondsLeft() {
        let duration = 25.0 * 60
        #expect(!SkipSegmentPlan.offersUpNext(at: duration - 31, segments: [], duration: duration))
        #expect(SkipSegmentPlan.offersUpNext(at: duration - 30, segments: [], duration: duration))
        #expect(SkipSegmentPlan.offersUpNext(at: duration - 20, segments: [], duration: duration))
        #expect(!SkipSegmentPlan.offersUpNext(at: duration - 19, segments: [], duration: duration))
        let credits = [segment(.credits, duration - 15, duration)]
        #expect(SkipSegmentPlan.offersUpNext(at: duration - 10, segments: credits, duration: duration))
    }

    @Test func countdowns() {
        #expect(SkipSegmentPlan.countdownLength(remaining: 40) == 10)
        #expect(SkipSegmentPlan.countdownLength(remaining: 6.5) == 6.5)
        #expect(SkipSegmentPlan.countdownLength(remaining: -1) == 0)
        #expect(SkipSegmentPlan.endCountdown == 5)
    }
}

struct PlaybackCompletionTests {
    let runtime = 100.0 * 60

    @Test func completionRules() {
        func minutes(_ value: Double) -> Double { value * 60 }
        #expect(!SkipSegmentPlan.completesItem(position: minutes(89), duration: runtime), "Before 90 % is not finished")
        #expect(SkipSegmentPlan.completesItem(position: minutes(90), duration: runtime))
        #expect(SkipSegmentPlan.completesItem(position: minutes(85), duration: runtime, creditsStart: minutes(84)), "Earlier credits finish it")
        #expect(!SkipSegmentPlan.completesItem(position: minutes(83), duration: runtime, creditsStart: minutes(84)))
        #expect(SkipSegmentPlan.completesItem(position: minutes(90), duration: runtime, creditsStart: minutes(95)), "Late credits never delay 90 %")
        #expect(!SkipSegmentPlan.completesItem(position: minutes(45), duration: runtime, creditsStart: minutes(40)),
                "Credits before half the runtime are ignored")
        #expect(!SkipSegmentPlan.completesItem(position: 0, duration: runtime))
        #expect(!SkipSegmentPlan.completesItem(position: 10, duration: 0))
    }

    @Test func anEndedEventAt47PercentDoesNotComplete() {
        #expect(!SkipSegmentPlan.completesItem(position: 470, duration: 1000))
        #expect(!SkipSegmentPlan.completesItem(position: 470, duration: 1000, creditsStart: 460))
    }
}
