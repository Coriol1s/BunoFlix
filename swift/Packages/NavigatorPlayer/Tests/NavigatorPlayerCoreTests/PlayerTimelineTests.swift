import Foundation
import NavigatorPlayerCore
import Testing

/// Ported from `mobile/tests/player-presentation.test.mjs`.
struct PlayerTimelineTests {
    @Test func videoFramingCyclesThroughFitFillAndStretch() {
        #expect(PlayerVideoFit.fit.next == .fill)
        #expect(PlayerVideoFit.fill.next == .stretch)
        #expect(PlayerVideoFit.stretch.next == .fit)
        #expect(PlayerVideoFit.allCases.map(\.label) == ["Fit", "Fill", "Stretch"])
    }

    @Test func seeksStayInsidePlaybackBounds() {
        #expect(PlayerTimelineMath.clampSeekTime(-5, duration: 120) == 0)
        #expect(PlayerTimelineMath.clampSeekTime(150, duration: 120) == 119.9)
        #expect(PlayerTimelineMath.clampSeekTime(40, duration: 0) == nil)
        #expect(PlayerTimelineMath.seekByDelta(25, delta: -10, duration: 120) == 15)
        #expect(PlayerTimelineMath.seekByDelta(5, delta: -10, duration: 120) == 0)
        #expect(PlayerTimelineMath.seekByDelta(115, delta: 10, duration: 120) == 119.9)
        #expect(PlayerTimelineMath.seekByDelta(.nan, delta: 10, duration: 120) == nil)
        #expect(PlayerTimelineMath.seekTarget(duration: 100, fraction: 0.5) == 50)
        #expect(PlayerTimelineMath.seekTarget(duration: 100, fraction: 1.2) == 99.9)
        #expect(PlayerTimelineMath.seekTarget(duration: 0, fraction: 0.5) == nil)
    }

    @Test func endTimeFollowsRateAndRejectsInvalidInput() throws {
        let base = Date(timeIntervalSince1970: 1_790_000_000)
        let normal = try #require(PlayerTimelineMath.endTime(currentTime: 0, duration: 3600, now: base, rate: 1))
        let fast = try #require(PlayerTimelineMath.endTime(currentTime: 0, duration: 3600, now: base, rate: 2))
        #expect(normal.timeIntervalSince(base) == 3600)
        #expect(fast.timeIntervalSince(base) == 1800)
        #expect(PlayerTimelineMath.endTime(currentTime: 0, duration: 0, now: base) == nil)
        #expect(PlayerTimelineMath.endTime(currentTime: -1, duration: 100, now: base) == nil)
    }

    @Test func activeChapterIsTheLatestAtOrBeforePlayback() {
        let chapters = [
            PlayerChapter(title: "Cold open", time: 0),
            PlayerChapter(title: "Act 1", time: 120),
            PlayerChapter(title: "Credits", time: 2400),
        ]
        #expect(PlayerTimelineMath.activeChapterIndex([], currentTime: 10) == nil)
        #expect(PlayerTimelineMath.activeChapterIndex(chapters, currentTime: 0) == 0)
        #expect(PlayerTimelineMath.activeChapterIndex(chapters, currentTime: 119) == 0)
        #expect(PlayerTimelineMath.activeChapterIndex(chapters, currentTime: 120) == 1)
        #expect(PlayerTimelineMath.activeChapterIndex(chapters, currentTime: 2500) == 2)
    }

    @Test func chapterNotchesSkipTheEndsAndCountCrossings() {
        let chapters = [
            PlayerChapter(title: "Start", time: 0),
            PlayerChapter(title: "Middle", time: 50),
            PlayerChapter(title: "Late", time: 75),
            PlayerChapter(title: "End", time: 99.5),
        ]
        let marks = PlayerTimelineMath.chapterMarks(chapters, duration: 100)
        #expect(marks == [0.5, 0.75])
        #expect(PlayerTimelineMath.chapterMarks([chapters[1]], duration: 100).isEmpty)
        #expect(PlayerTimelineMath.chapterSegment(fraction: 0.2, marks: marks) == 0)
        #expect(PlayerTimelineMath.chapterSegment(fraction: 0.5, marks: marks) == 1)
        #expect(PlayerTimelineMath.chapterSegment(fraction: 0.9, marks: marks) == 2)
    }

    @Test func controlsAutoHideOnlyDuringUninterruptedPlayback() {
        let playing = PlayerTimelineMath.AutoHideInput(
            firstFrame: true, isPlaying: true, ended: false, failed: false,
            isBuffering: false, isScrubbing: false, hasOpenPanel: false, isSpeedBoost: false
        )
        #expect(PlayerTimelineMath.shouldAutoHide(playing))
        let blockers: [WritableKeyPath<PlayerTimelineMath.AutoHideInput, Bool>] = [
            \.ended, \.failed, \.isBuffering, \.isScrubbing, \.hasOpenPanel, \.isSpeedBoost,
        ]
        for blocker in blockers {
            var state = playing
            state[keyPath: blocker] = true
            #expect(!PlayerTimelineMath.shouldAutoHide(state))
        }
        var paused = playing
        paused.isPlaying = false
        #expect(!PlayerTimelineMath.shouldAutoHide(paused))
        var loading = playing
        loading.firstFrame = false
        #expect(!PlayerTimelineMath.shouldAutoHide(loading))
    }

    @Test func doubleTapZonesSplitTheScreenInThirds() {
        #expect(PlayerTimelineMath.doubleTapZone(x: 80, width: 400) == .backward)
        #expect(PlayerTimelineMath.doubleTapZone(x: 200, width: 400) == .center)
        #expect(PlayerTimelineMath.doubleTapZone(x: 340, width: 400) == .forward)
        #expect(PlayerTimelineMath.doubleTapZone(x: 10, width: 0) == .center)
    }

    @Test func scrubPreviewFitsTheFrameAndTheSpace() {
        func size(_ track: Double, _ window: Double, _ w: Double, _ h: Double) -> [Double] {
            let result = PlayerTimelineMath.scrubPreviewSize(trackWidth: track, windowHeight: window, frameWidth: w, frameHeight: h)
            return [result.width, result.height]
        }
        #expect(size(1000, 800, 16, 9) == [320, 180])
        #expect(size(1000, 800, 4, 3) == [320, 240])
        #expect(size(600, 360, 4, 3) == [160, 120])
        #expect(size(100, 800, 2, 1) == [100, 50])
    }

    @Test func scrubTooltipStaysInsideTheTimeline() {
        #expect(PlayerTimelineMath.scrubTooltipOffset(fraction: 0, trackWidth: 300, tooltipWidth: 120) == 0)
        #expect(PlayerTimelineMath.scrubTooltipOffset(fraction: 0.5, trackWidth: 300, tooltipWidth: 120) == 90)
        #expect(PlayerTimelineMath.scrubTooltipOffset(fraction: 1, trackWidth: 300, tooltipWidth: 120) == 180)
        #expect(PlayerTimelineMath.scrubTooltipOffset(fraction: 0.5, trackWidth: 0, tooltipWidth: 120) == 0)
    }

    @Test func scrubTooltipKeepsTheInsetAtBothEnds() {
        #expect(PlayerTimelineMath.scrubTooltipOffset(fraction: 0, trackWidth: 300, tooltipWidth: 120, inset: 8) == 8)
        #expect(PlayerTimelineMath.scrubTooltipOffset(fraction: 0.3, trackWidth: 300, tooltipWidth: 120, inset: 8) == 30)
        #expect(PlayerTimelineMath.scrubTooltipOffset(fraction: 1, trackWidth: 300, tooltipWidth: 120, inset: 8) == 172)
        #expect(PlayerTimelineMath.scrubTooltipOffset(fraction: 1, trackWidth: 100, tooltipWidth: 84, inset: 8) == 8)
    }

    @Test func speedsMatchApple() {
        #expect(PlayerTimelineMath.speeds == [0.5, 1, 1.25, 1.5, 2])
        #expect(PlayerTimelineMath.speeds.map(PlayerTimelineMath.speedLabel) == ["0.5×", "1×", "1.25×", "1.5×", "2×"])
        #expect(PlayerTimelineMath.seekStep == 10)
        #expect(PlayerTimelineMath.timeGap == 8)
    }
}

struct PlayerClockTests {
    @Test func timeLabelsKeepTheDurationShape() {
        #expect(PlayerClockFormat.clock(98, duration: 185) == "1:38")
        #expect(PlayerClockFormat.clock(98, duration: 2700) == "01:38")
        #expect(PlayerClockFormat.clock(98, duration: 6814) == "0:01:38")
        #expect(PlayerClockFormat.clock(6814, duration: 6814) == "1:53:34")
        #expect(PlayerClockFormat.clock(98, duration: 36000) == "00:01:38")
        // An unknown duration falls back to the plain shape.
        #expect(PlayerClockFormat.clock(98, duration: 0) == "1:38")
        // A position past a stale duration keeps every field.
        #expect(PlayerClockFormat.clock(4000, duration: 185) == "1:06:40")
    }

    @Test func remainingTimeKeepsTheHourInTheLastHour() {
        #expect(PlayerClockFormat.remaining(65, duration: 185) == "-2:00")
        #expect(PlayerClockFormat.remaining(60, duration: 3725) == "-1:01:05")
        #expect(PlayerClockFormat.remaining(3000, duration: 3725) == "-0:12:05")
        #expect(PlayerClockFormat.remaining(10, duration: 0) == "-0:00")
    }

    @Test func columnsFitTheirOwnLabels() {
        func widths(_ duration: Double, _ scale: Double) -> [Double] {
            let result = PlayerClockFormat.columnWidths(duration: duration, fontScale: scale)
            return [result.elapsed, result.trailing]
        }
        #expect(widths(185, 1) == [31, 37])
        #expect(widths(6814, 1) == [51, 57])
        #expect(widths(6814, 1.25) == [64, 71])
        #expect(widths(360_000, 1)[0] > widths(6814, 1)[0])
        for duration in [185.0, 2700, 6814] {
            #expect(PlayerClockFormat.clock(0, duration: duration).count == PlayerClockFormat.clock(duration, duration: duration).count)
            #expect(PlayerClockFormat.remaining(0, duration: duration).count == PlayerClockFormat.remaining(duration - 1, duration: duration).count)
            #expect(widths(duration, 1)[1] > widths(duration, 1)[0])
        }
    }
}
