import Foundation

/// A chapter start and its title, as engines and the server report them.
public struct PlayerChapter: Hashable, Sendable {
    public var title: String
    /// Start in seconds on the playback clock.
    public var time: Double
    /// A server-rendered chapter image, when the server has one.
    public var imageURL: URL?

    public init(title: String, time: Double, imageURL: URL? = nil) {
        self.title = title
        self.time = time
        self.imageURL = imageURL
    }
}

/// Timeline and transport rules, ported from `mobile/lib/player-presentation.ts`.
public enum PlayerTimelineMath {
    /// BunoFlix: the skip length, set in Settings > Playback (default 10s).
    public static let seekStepKey = "bunoflix.seekStep"
    public static let seekStepChoices: [Double] = [5, 10, 15, 30, 60]
    public static var seekStep: Double {
        let value = UserDefaults.standard.double(forKey: seekStepKey)
        return value > 0 ? value : 10
    }
    public static let autoHideDelay: Duration = .seconds(5)
    // apple's default avkit speeds; the quarter steps 0.75 and 1.75 added rows without a clear use
    public static let speeds: [Double] = [0.5, 1, 1.25, 1.5, 2]
    public static let timeGap: Double = 8

    public static func clampSeekTime(_ time: Double, duration: Double) -> Double? {
        guard duration.isFinite, duration > 0, time.isFinite else { return nil }
        return min(max(0, duration - 0.1), max(0, time))
    }

    public static func seekByDelta(_ currentTime: Double, delta: Double, duration: Double) -> Double? {
        guard currentTime.isFinite else { return nil }
        return clampSeekTime(currentTime + delta, duration: duration)
    }

    /// The time at a fraction of the bar. Never the very end, which would end playback.
    public static func seekTarget(duration: Double, fraction: Double) -> Double? {
        guard duration.isFinite, duration > 0, fraction.isFinite else { return nil }
        return min(max(0, duration - 0.1), duration * max(0, min(1, fraction)))
    }

    public static func activeChapterIndex(_ chapters: [PlayerChapter], currentTime: Double) -> Int? {
        guard !chapters.isEmpty, currentTime.isFinite else { return nil }
        var active: Int?
        for (index, chapter) in chapters.enumerated() {
            if chapter.time <= currentTime + 0.25 { active = index } else { break }
        }
        return active
    }

    /// Timeline fractions of the chapter notches. Chapters at the very ends
    /// get no notch, so they give no scrub tick either.
    public static func chapterMarks(_ chapters: [PlayerChapter], duration: Double) -> [Double] {
        guard duration > 0, chapters.count > 1 else { return [] }
        return chapters
            .map { $0.time / duration }
            .filter { $0 > 0.015 && $0 < 0.985 }
            .sorted()
    }

    /// How many notches lie at or before the finger. A change is a crossing.
    public static func chapterSegment(fraction: Double, marks: [Double]) -> Int {
        var segment = 0
        for mark in marks {
            if fraction < mark { break }
            segment += 1
        }
        return segment
    }

    public struct AutoHideInput: Equatable, Sendable {
        public var firstFrame: Bool
        public var isPlaying: Bool
        public var ended: Bool
        public var failed: Bool
        public var isBuffering: Bool
        public var isScrubbing: Bool
        public var hasOpenPanel: Bool
        public var isSpeedBoost: Bool

        public init(firstFrame: Bool, isPlaying: Bool, ended: Bool, failed: Bool, isBuffering: Bool, isScrubbing: Bool, hasOpenPanel: Bool, isSpeedBoost: Bool) {
            self.firstFrame = firstFrame
            self.isPlaying = isPlaying
            self.ended = ended
            self.failed = failed
            self.isBuffering = isBuffering
            self.isScrubbing = isScrubbing
            self.hasOpenPanel = hasOpenPanel
            self.isSpeedBoost = isSpeedBoost
        }
    }

    /// Controls hide after five seconds of uninterrupted playback only.
    public static func shouldAutoHide(_ state: AutoHideInput) -> Bool {
        state.firstFrame && state.isPlaying && !state.ended && !state.failed
            && !state.isBuffering && !state.isScrubbing && !state.hasOpenPanel && !state.isSpeedBoost
    }

    public enum TapZone: Equatable, Sendable {
        case backward, center, forward
    }

    /// Double taps on the outer thirds seek; the middle toggles playback.
    public static func doubleTapZone(x: Double, width: Double) -> TapZone {
        guard x.isFinite, width.isFinite, width > 0 else { return .center }
        let ratio = x / width
        if ratio <= 0.32 { return .backward }
        if ratio >= 0.68 { return .forward }
        return .center
    }

    /// Fit the extracted frame inside a responsive preview envelope: up to
    /// 320 points wide and a third of the window high.
    public static func scrubPreviewSize(trackWidth: Double, windowHeight: Double, frameWidth: Double, frameHeight: Double) -> (width: Double, height: Double) {
        let ratio = frameWidth > 0 && frameHeight > 0 ? frameWidth / frameHeight : 16.0 / 9.0
        let maxWidth = max(0, min(trackWidth, max(208, min(320, trackWidth * 0.4))))
        let maxHeight = max(0, windowHeight / 3)
        let width = min(maxWidth, maxHeight * ratio)
        return (width, width / ratio)
    }

    /// Leading offset of the preview, clamped to the timeline edges.
    public static func scrubTooltipOffset(fraction: Double, trackWidth: Double, tooltipWidth: Double, inset: Double = 0) -> Double {
        guard trackWidth.isFinite, trackWidth > 0 else { return 0 }
        let clamped = max(0, min(1, fraction.isFinite ? fraction : 0))
        let width = max(0, tooltipWidth)
        let travel = max(0, trackWidth - width)
        let margin = min(max(0, inset), travel / 2)
        return min(travel - margin, max(margin, clamped * trackWidth - width / 2))
    }

    /// The `Ends at 9:41 PM` line, at the current speed.
    public static func endTime(currentTime: Double, duration: Double, now: Date = .now, rate: Double = 1) -> Date? {
        guard duration.isFinite, duration > 0, currentTime.isFinite, currentTime >= 0 else { return nil }
        let speed = rate.isFinite && rate > 0 ? rate : 1
        return now.addingTimeInterval(max(0, (duration - currentTime) / speed))
    }

    /// `1×`, `1.25×`, the speed menu's labels.
    public static func speedLabel(_ rate: Double) -> String {
        let text = rate == rate.rounded() ? String(Int(rate)) : String(rate)
        return "\(text)×"
    }
}
