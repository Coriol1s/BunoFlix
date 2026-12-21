import Foundation

// The rules for skip segments and Up Next, ported from the desktop app
// (`lib/media/skip-segments.ts`, `components/player-skip-segments.tsx` and
// `lib/playback-completion.ts`). Plan: apple/docs/skip-and-next-episode.md.

/// Pure rules for skip segments: merging sources, choosing the segment to
/// offer, Up Next timing and when an item counts as watched.
public enum SkipSegmentPlan {
    /// An intro pill shows this many seconds before the intro starts.
    public static let introLeadIn: Double = 2
    /// The longest unverified intro the player may offer.
    public static let maxUnverifiedIntro: Double = 120
    /// Two sources agree on an intro when both edges are this close.
    public static let agreementTolerance: Double = 3
    /// An online range may overlap a Jellyfin segment by this much.
    public static let jellyfinOverlapTolerance: Double = 2
    /// Segments of one kind and source this close together are joined.
    public static let joinTolerance: Double = 0.5
    /// A Skip-mode segment shorter than this is ignored.
    public static let minimumSkipDuration: Double = 1
    /// An Ask-mode segment shorter than this is ignored.
    public static let minimumAskDuration: Double = 3
    /// Online timings auto-skip only at this confidence or more.
    public static let minimumAutoSkipConfidence: Double = 0.8
    /// Credits that end this close to the end of the file reach the end.
    public static let creditsEndTolerance: Double = 5
    /// An item counts as watched at this share of its runtime.
    public static let finishedRatio: Double = 0.9
    /// The Up Next countdown, in seconds.
    public static let upNextCountdown: Double = 10
    /// The countdown that runs once more at the real end, in seconds.
    public static let endCountdown: Double = 5
    /// Without credits, Up Next needs at least this much time left.
    public static let upNextMinimumRemaining: Double = 20
    /// Without credits, Up Next needs a runtime of at least 10 minutes.
    public static let upNextMinimumRuntime: Double = 10 * 60

    // MARK: Merge

    /// Merges Jellyfin and online segments into one plan, at most one source
    /// per kind.
    ///
    /// A provider passes `.infinity` as the end of an open range; it ends at
    /// `duration`. Jellyfin segments always win. Online sources fill only the
    /// kinds Jellyfin did not provide, in three tiers. Within each tier the
    /// providers follow `order`, the viewer's priority:
    ///
    /// 1. Sound timings: exact, verified or corroborated, and TheIntroDB
    ///    with a confidence of 0.5 or more, or none.
    /// 2. Sound TheIntroDB timings under 0.5.
    /// 3. Unverified timings.
    ///
    /// The default order (SkipDB, TheIntroDB, IntroDB) is the order the
    /// desktop tests settled on. The first group that has a kind supplies
    /// every segment of that kind.
    public static func merge(jellyfin: [SkipSegment], online: [SkipSegment], duration: Double,
                             order: [SkipSegment.Source] = PlaybackPreferenceValues.defaultOnlineSourceOrder) -> [SkipSegment] {
        guard duration.isFinite, duration > 0 else { return [] }
        let server = prepared(jellyfin.filter { $0.source == .jellyfin }, duration: duration)
        let candidates = prepared(online.filter { $0.source != .jellyfin }, duration: duration)
            .filter { segment in
                !server.contains { overlap(segment, $0) > jellyfinOverlapTolerance }
            }
        let checked = corroborated(candidates)

        // a provider missing from the order still counts, after the listed ones,
        // so a stale saved order never hides a source.
        let ranked = PlaybackPreferenceValues.normalizedOrder(order)
        func tier(_ test: @escaping (SkipSegment) -> Bool) -> [[SkipSegment]] {
            ranked.map { source in checked.filter { $0.source == source && test($0) } }
        }
        let sound: (SkipSegment) -> Bool = { $0.trust != .unverified }
        // only TheIntroDB averages submissions, so only its low confidence means weak consensus.
        let weak: (SkipSegment) -> Bool = { $0.source == .theIntroDB && ($0.confidence ?? 1) < 0.5 }
        let groups: [[SkipSegment]] = [server]
            + tier { sound($0) && !weak($0) }
            + tier { sound($0) && weak($0) }
            + tier { !sound($0) }
        var merged: [SkipSegment] = []
        for group in groups {
            let covered = Set(merged.map(\.kind))
            merged += group.filter { !covered.contains($0.kind) }
        }
        return merged.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    }

    /// Clamps, joins and checks one source's segments against the runtime.
    static func prepared(_ segments: [SkipSegment], duration: Double) -> [SkipSegment] {
        let half = duration / 2
        let clamped = segments.compactMap { segment -> Clamped? in
            guard !segment.start.isNaN, !segment.end.isNaN else { return nil }
            // A confidence outside 0...1, or zero, is not a real match.
            if let confidence = segment.confidence, !(confidence > 0 && confidence <= 1) { return nil }
            let concrete = segment.start.isFinite && segment.start >= 0 && segment.end.isFinite && segment.end <= duration
            var copy = segment
            copy.start = min(max(0, segment.start), duration)
            copy.end = min(max(0, segment.end), duration)
            guard copy.end > copy.start else { return nil }
            return Clamped(segment: copy, concrete: concrete)
        }
        return joined(clamped).compactMap { item -> SkipSegment? in
            let segment = item.segment
            switch segment.kind {
            case .intro, .recap:
                guard segment.start <= half else { return nil }
            case .credits:
                // Credits from 0, or opening titles labelled as credits,
                // would offer to skip the story.
                guard segment.start >= half, segment.duration <= half else { return nil }
            case .preview, .commercial:
                break
            }
            if segment.trust == .unverified {
                // An unverified timing may come from another release. Only a
                // short opening range with two real edges is safe to offer.
                guard segment.kind == .intro, item.concrete, segment.duration <= maxUnverifiedIntro,
                      segment.end <= half else { return nil }
            }
            return segment
        }
    }

    private struct Clamped {
        var segment: SkipSegment
        var concrete: Bool
    }

    /// Joins segments of one source and kind that touch, as Swiftfin does.
    /// Overlapping alternatives stay separate.
    private static func joined(_ items: [Clamped]) -> [Clamped] {
        let sorted = items.sorted { ($0.segment.start, $0.segment.end) < ($1.segment.start, $1.segment.end) }
        var result: [Clamped] = []
        for item in sorted {
            if let index = result.lastIndex(where: { $0.segment.source == item.segment.source && $0.segment.kind == item.segment.kind }),
               abs(item.segment.start - result[index].segment.end) <= joinTolerance {
                var previous = result[index]
                previous.segment.end = max(previous.segment.end, item.segment.end)
                previous.segment.trust = lowerTrust(previous.segment.trust, item.segment.trust)
                previous.segment.confidence = [previous.segment.confidence, item.segment.confidence].compactMap { $0 }.min()
                previous.concrete = previous.concrete && item.concrete
                result[index] = previous
            } else {
                result.append(item)
            }
        }
        return result
    }

    private static func lowerTrust(_ first: SkipSegment.Trust, _ second: SkipSegment.Trust) -> SkipSegment.Trust {
        let order: [SkipSegment.Trust] = [.unverified, .verified, .exact]
        return order.firstIndex(of: first)! <= order.firstIndex(of: second)! ? first : second
    }

    /// An unverified intro that another source matches on both edges
    /// within 3 s becomes verified. It still cannot auto-skip.
    static func corroborated(_ segments: [SkipSegment]) -> [SkipSegment] {
        segments.map { segment in
            guard segment.trust == .unverified, segment.kind == .intro else { return segment }
            let agrees = segments.contains { other in
                other.source != segment.source && other.kind == .intro
                    && abs(other.start - segment.start) <= agreementTolerance
                    && abs(other.end - segment.end) <= agreementTolerance
            }
            guard agrees else { return segment }
            var copy = segment
            copy.trust = .verified
            return copy
        }
    }

    /// How many seconds two segments share.
    static func overlap(_ first: SkipSegment, _ second: SkipSegment) -> Double {
        min(first.end, second.end) - max(first.start, second.start)
    }

    /// The same kind and an overlapping range: the "same" segment after a
    /// re-merge changes its edges.
    static func matches(_ first: SkipSegment, _ second: SkipSegment) -> Bool {
        first.kind == second.kind && first.start < second.end && second.start < first.end
    }

    // MARK: Actions

    /// The action the player takes for a segment. Online timings skip on
    /// their own only when the match is exact, with a confidence of 0.8 or
    /// more when the provider gives one. Otherwise they can only ask.
    public static func action(for segment: SkipSegment, preferred: SkipSegmentAction) -> SkipSegmentAction {
        guard preferred == .skip, segment.source != .jellyfin else { return preferred }
        let trusted = segment.trust == .exact && (segment.confidence ?? 1) >= minimumAutoSkipConfidence
        return trusted ? .skip : .ask
    }

    /// The action for a segment under the viewer's per-kind choices.
    public static func action(for segment: SkipSegment, actions: [SkipSegment.Kind: SkipSegmentAction]) -> SkipSegmentAction {
        action(for: segment, preferred: actions[segment.kind] ?? PlaybackPreferenceValues.defaultActions[segment.kind] ?? .off)
    }

    /// Whether a segment is long enough to act on with this action.
    static func isLongEnough(_ segment: SkipSegment, for action: SkipSegmentAction) -> Bool {
        switch action {
        case .skip: segment.duration >= minimumSkipDuration
        case .ask: segment.duration >= minimumAskDuration
        case .off: false
        }
    }

    // MARK: Active segment

    /// The segment the player offers at `time`, or nil.
    ///
    /// A segment under the playhead wins over an intro that starts within
    /// the 2 s lead-in. Skipped segments, segments set to off, Skip-mode
    /// segments under 1 s and Ask-mode segments under 3 s are left out.
    public static func active(at time: Double, segments: [SkipSegment], skipped: [SkipSegment] = [],
                              actions: [SkipSegment.Kind: SkipSegmentAction]) -> SkipSegment? {
        active(at: time, segments: segments, skipped: skipped) { action(for: $0, actions: actions) }
    }

    static func active(at time: Double, segments: [SkipSegment], skipped: [SkipSegment],
                       action: (SkipSegment) -> SkipSegmentAction) -> SkipSegment? {
        let eligible = segments.filter { segment in
            !skipped.contains { matches($0, segment) } && isLongEnough(segment, for: action(segment))
        }
        return eligible.first { $0.contains(time) }
            ?? eligible.first { $0.kind == .intro && time >= max(0, $0.start - introLeadIn) && time < $0.start }
    }

    // MARK: Up Next

    /// The last credits segment when it reaches the last 5 s of the file.
    /// When a next episode exists, the player shows Up Next for it instead
    /// of a Skip credits pill.
    public static func endCredits(in segments: [SkipSegment], duration: Double) -> SkipSegment? {
        guard duration.isFinite, duration > 0 else { return nil }
        return segments.filter { $0.kind == .credits && duration - $0.end <= creditsEndTolerance }
            .max { $0.start < $1.start }
    }

    /// Whether a credits segment ends within 5 s of the end of the file.
    public static func creditsReachEnd(_ segment: SkipSegment, duration: Double) -> Bool {
        segment.kind == .credits && duration.isFinite && duration > 0 && duration - segment.end <= creditsEndTolerance
    }

    /// When the Up Next card shows: the start of credits that reach the end.
    /// Without them, the jellyfin-web fallback: 30 s before the end, 35 s
    /// from 40 minutes and 40 s from 50 minutes. Nil for runtimes under 10
    /// minutes without credits.
    public static func upNextTime(segments: [SkipSegment], duration: Double) -> Double? {
        guard duration.isFinite, duration > 0 else { return nil }
        if let credits = endCredits(in: segments, duration: duration) { return credits.start }
        guard duration >= upNextMinimumRuntime else { return nil }
        let lead: Double = duration >= 50 * 60 ? 40 : duration >= 40 * 60 ? 35 : 30
        return duration - lead
    }

    /// Whether the Up Next card may show at `position`. Without credits it
    /// also needs 20 s left, as in jellyfin-web, so a seek to the last
    /// seconds waits for the end countdown instead.
    public static func offersUpNext(at position: Double, segments: [SkipSegment], duration: Double) -> Bool {
        guard let start = upNextTime(segments: segments, duration: duration), position >= start, position < duration else { return false }
        return endCredits(in: segments, duration: duration) != nil || duration - position >= upNextMinimumRemaining
    }

    /// The Up Next countdown: 10 s, never longer than the time left.
    public static func countdownLength(remaining: Double) -> Double {
        guard remaining.isFinite else { return upNextCountdown }
        return min(upNextCountdown, max(0, remaining))
    }

    // MARK: Completion

    /// Whether playback at `position` counts as watched: at 90 % of the
    /// runtime or at the credits start, whichever comes first. A credits
    /// start before half the runtime is ignored.
    public static func completesItem(position: Double, duration: Double, creditsStart: Double? = nil) -> Bool {
        guard duration.isFinite, duration > 0, position.isFinite, position > 0 else { return false }
        let credits = creditsStart.flatMap { $0.isFinite && $0 >= duration / 2 ? $0 : nil } ?? .infinity
        return position >= min(duration * finishedRatio, credits)
    }
}

/// What the viewer skipped, and which segments they chose to watch, for one
/// item. The player keeps one and updates it from its tick and its seeks.
public struct SkipSegmentState: Hashable, Sendable {
    /// A seek that lands this close before a skipped segment's end is the
    /// skip's own seek arriving late, not a rewind.
    public static let seekEchoTolerance: Double = 0.25
    /// A larger jump between two ticks is a seek, not playback.
    public static let maximumPlaybackStep: Double = 5

    /// Segments the viewer skipped, or the player skipped for them.
    public private(set) var skipped: [SkipSegment] = []
    /// Segments the viewer undid. They only ask from now on.
    public private(set) var asked: [SkipSegment] = []
    /// The playhead at the last tick or seek.
    public private(set) var lastPosition: Double?

    /// Pass the start position, so an intro at 0 can auto-skip when
    /// playback starts there.
    public init(position: Double? = nil) {
        lastPosition = position
    }

    public func isSkipped(_ segment: SkipSegment) -> Bool {
        skipped.contains { SkipSegmentPlan.matches($0, segment) }
    }

    /// Marks a segment as skipped. Call it before the seek, because late
    /// position updates can land a few frames before the segment's end.
    public mutating func markSkipped(_ segment: SkipSegment) {
        guard !isSkipped(segment) else { return }
        skipped.append(segment)
    }

    /// Undo after an auto-skip: the segment is offered again and only asks.
    /// The player then seeks back to its start.
    public mutating func undoSkip(_ segment: SkipSegment) {
        skipped.removeAll { SkipSegmentPlan.matches($0, segment) }
        if !asked.contains(where: { SkipSegmentPlan.matches($0, segment) }) { asked.append(segment) }
        lastPosition = segment.start
    }

    /// Call after a seek the viewer made, never after the player's own skip.
    /// Skipped segments that end after the new playhead are offered again,
    /// except when the seek lands within 0.25 s of their end.
    public mutating func rearm(afterSeekTo time: Double) {
        skipped.removeAll { time < $0.end - Self.seekEchoTolerance }
        lastPosition = time
    }

    /// The action for a segment, after the viewer's choices and Undo.
    public func action(for segment: SkipSegment, actions: [SkipSegment.Kind: SkipSegmentAction]) -> SkipSegmentAction {
        let action = SkipSegmentPlan.action(for: segment, actions: actions)
        return action == .skip && asked.contains(where: { SkipSegmentPlan.matches($0, segment) }) ? .ask : action
    }

    /// The segment to offer at `time`. See `SkipSegmentPlan.active`.
    public func active(at time: Double, segments: [SkipSegment], actions: [SkipSegment.Kind: SkipSegmentAction]) -> SkipSegment? {
        SkipSegmentPlan.active(at: time, segments: segments, skipped: skipped) { action(for: $0, actions: actions) }
    }

    /// Call on every playback tick. Returns a segment to skip now, already
    /// marked as skipped, when playback just crossed its start and its action
    /// is Skip. A seek into the middle of a segment never auto-skips it.
    public mutating func autoSkip(advancingTo time: Double, segments: [SkipSegment],
                                  actions: [SkipSegment.Kind: SkipSegmentAction]) -> SkipSegment? {
        let previous = lastPosition
        lastPosition = time
        guard let previous, time >= previous, time - previous <= Self.maximumPlaybackStep else { return nil }
        let crossed = segments.first { segment in
            previous <= segment.start && segment.start < time && time < segment.end
                && !isSkipped(segment)
                && action(for: segment, actions: actions) == .skip
                && SkipSegmentPlan.isLongEnough(segment, for: .skip)
        }
        guard let crossed else { return nil }
        markSkipped(crossed)
        return crossed
    }
}
