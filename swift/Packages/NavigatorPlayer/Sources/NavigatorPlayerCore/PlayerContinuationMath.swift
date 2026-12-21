import Foundation

/// Pure rules for the skip pill, the Up Next card and the move to the next
/// episode. Plan: apple/docs/skip-and-next-episode.md, section 3.
public enum PlayerContinuationMath {
    /// With the chrome hidden, the skip pill stays this long, then fades.
    public static let skipPillHold: Double = 8
    /// After an auto-skip, the pill offers Undo this long.
    public static let undoWindow: Double = 5
    /// The next episode loads its session, segments and artwork when the
    /// Up Next card is this close (desktop `NEXT_EPISODE_PREFETCH_WINDOW`).
    public static let preloadWindow: Double = 5 * 60
    /// ...or within this share of the runtime, whichever is shorter.
    public static let preloadShare: Double = 0.25

    /// Whether to prepare the next episode now: within 5 minutes, or 25 % of
    /// the runtime, of the Up Next card, and before it.
    public static func shouldPreloadNext(position: Double, duration: Double, cardTime: Double) -> Bool {
        guard position.isFinite, duration.isFinite, cardTime.isFinite, duration > 0, position > 0, position < duration else { return false }
        let end = cardTime > 0 && cardTime <= duration ? cardTime : duration
        return end - position <= min(preloadWindow, duration * preloadShare)
    }

    /// The share of a countdown left, from 1 down to 0.
    public static func countdownFraction(remaining: Double, total: Double) -> Double {
        guard total > 0, remaining.isFinite else { return 0 }
        return min(1, max(0, remaining / total))
    }

    /// Whole seconds to show for a countdown: 10, 9, ... 1.
    public static func countdownSeconds(remaining: Double) -> Int {
        guard remaining.isFinite, remaining > 0 else { return 0 }
        return Int(remaining.rounded(.up))
    }

    // MARK: Versions

    /// One file version, by the fields the viewer sees.
    public struct Version: Hashable, Sendable {
        public var id: String
        public var title: String?
        public var technicalLine: String?

        public init(id: String, title: String?, technicalLine: String?) {
            self.id = id
            self.title = title
            self.technicalLine = technicalLine
        }
    }

    /// The next item's version that matches the one playing: the same
    /// name first, then the same technical line. Nil keeps the server's
    /// default, also when the next item has only one version.
    public static func matchingVersion(current: Version, in candidates: [Version]) -> String? {
        guard candidates.count > 1 else { return nil }
        func normalized(_ text: String?) -> String? {
            text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().nilIfEmpty
        }
        if let title = normalized(current.title), let match = candidates.first(where: { normalized($0.title) == title }) {
            return match.id
        }
        if let line = normalized(current.technicalLine), let match = candidates.first(where: { normalized($0.technicalLine) == line }) {
            return match.id
        }
        return nil
    }

    // MARK: Test segments

    /// One range from the Debug `-NavigatorFakeSegments` launch argument.
    public struct FakeSegment: Hashable, Sendable {
        public var kind: String
        public var start: Double
        public var end: Double

        public init(kind: String, start: Double, end: Double) {
            self.kind = kind
            self.start = start
            self.end = end
        }
    }

    /// Parses `intro:5-40,credits:-60`. A negative number counts from the
    /// end, and a range with one number runs to the end: `credits:-60` is
    /// the last minute. Entries that do not parse are left out.
    public static func fakeSegments(_ spec: String, duration: Double) -> [FakeSegment] {
        guard duration.isFinite, duration > 0 else { return [] }
        func time(_ text: Substring) -> Double? {
            guard let value = Double(text), value.isFinite else { return nil }
            return value < 0 ? max(0, duration + value) : min(duration, value)
        }
        return spec.split(separator: ",").compactMap { entry -> FakeSegment? in
            let parts = entry.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let kind = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            let range = parts[1].trimmingCharacters(in: .whitespaces)
            // The separator is the first "-" that is not a number's sign.
            let body = range.dropFirst()
            let start: Double?
            let end: Double?
            if let dash = body.firstIndex(of: "-") {
                start = time(range[range.startIndex..<dash])
                end = time(range[range.index(after: dash)...])
            } else {
                start = time(Substring(range))
                end = duration
            }
            guard !kind.isEmpty, let start, let end, end > start else { return nil }
            return FakeSegment(kind: kind, start: start, end: end)
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
