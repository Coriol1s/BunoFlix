import Foundation

// Shared contract for skip segments, between the Jellyfin loader, the online
// timing providers, the merge rules in `SkipSegmentPlan` and the player.
// Plan: apple/docs/skip-and-next-episode.md.

/// A part of a video the viewer may want to skip, in seconds of the file.
public struct SkipSegment: Hashable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case intro
        case recap
        case credits
        case preview
        case commercial
    }

    /// Where the timing came from. Jellyfin always outranks the others.
    public enum Source: String, CaseIterable, Codable, Sendable {
        case jellyfin
        case theIntroDB
        case skipDB
        case introDB
    }

    /// How well an online timing matches this file. Jellyfin segments are
    /// `.exact`: the server made them from this file.
    public enum Trust: String, Codable, Sendable {
        /// Made from this file, or an online match within 2 seconds.
        case exact
        /// An online match the provider vouches for, within 15 seconds.
        case verified
        /// A timing that may come from another release. Ask only, and only
        /// for short intros.
        case unverified
    }

    public var kind: Kind
    /// Start in seconds, inclusive.
    public var start: Double
    /// End in seconds, exclusive.
    public var end: Double
    public var source: Source
    public var trust: Trust
    /// The provider's confidence in 0...1, when it gives one.
    public var confidence: Double?

    public init(kind: Kind, start: Double, end: Double, source: Source, trust: Trust = .exact, confidence: Double? = nil) {
        self.kind = kind
        self.start = start
        self.end = end
        self.source = source
        self.trust = trust
        self.confidence = confidence
    }

    public var duration: Double { end - start }

    public func contains(_ time: Double) -> Bool { time >= start && time < end }
}

/// What the player does when playback reaches a segment of one kind.
public enum SkipSegmentAction: String, CaseIterable, Codable, Sendable {
    /// Show a Skip button.
    case ask
    /// Skip at once and offer Undo.
    case skip
    /// Do nothing.
    case off
}

/// What an online provider needs to find a title's timings.
public struct SkipTimingQuery: Hashable, Sendable {
    public enum Kind: String, Sendable {
        case movie
        case episode
    }

    public var kind: Kind
    /// The movie's IDs, or the show's for an episode.
    public var imdbID: String?
    public var tmdbID: Int?
    public var tvdbID: Int?
    /// The episode's own TVDB ID, when the server has it.
    public var tvdbEpisodeID: Int?
    public var season: Int?
    public var episode: Int?
    /// The file's runtime in seconds, used to match the release.
    public var durationSeconds: Double

    public init(kind: Kind, imdbID: String? = nil, tmdbID: Int? = nil, tvdbID: Int? = nil, tvdbEpisodeID: Int? = nil,
                season: Int? = nil, episode: Int? = nil, durationSeconds: Double) {
        self.kind = kind
        self.imdbID = imdbID
        self.tmdbID = tmdbID
        self.tvdbID = tvdbID
        self.tvdbEpisodeID = tvdbEpisodeID
        self.season = season
        self.episode = episode
        self.durationSeconds = durationSeconds
    }
}

/// An online source of skip timings, such as TheIntroDB. Returns segments
/// already checked against the query's runtime, with `trust` set. An empty
/// array means the provider has no timings. Throws only for failures, which
/// the caller treats as no answer.
public protocol SkipTimingLookup: Sendable {
    var source: SkipSegment.Source { get }
    func segments(for query: SkipTimingQuery) async throws -> [SkipSegment]
}
