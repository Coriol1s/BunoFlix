import Foundation

/// The facts that identify one release of a show, read from one version.
/// "Match selected release" compares them to pick the same release for
/// other episodes. Ported from the web player's episode release matching
/// in `lib/media/resolve-playback.ts`, with probe facts as extra checks.
public struct ReleaseFingerprint: Hashable, Sendable {
    public var id: String
    public var name: String?
    public var filename: String?
    public var resolution: String?
    public var source: String?
    public var videoCodec: String?
    public var audioFormat: String?
    public var dynamicRange: String?
    public var bitDepth: Int?

    public init(id: String, name: String? = nil, filename: String? = nil, resolution: String? = nil,
                source: String? = nil, videoCodec: String? = nil, audioFormat: String? = nil,
                dynamicRange: String? = nil, bitDepth: Int? = nil) {
        self.id = id
        self.name = name
        self.filename = filename
        self.resolution = resolution
        self.source = source
        self.videoCodec = videoCodec
        self.audioFormat = audioFormat
        self.dynamicRange = dynamicRange
        self.bitDepth = bitDepth
    }
}

extension JellyfinMediaSource {
    public var releaseFingerprint: ReleaseFingerprint {
        ReleaseFingerprint(id: id, name: name, filename: filename, resolution: resolution, source: source,
                           videoCodec: videoCodec, audioFormat: audioFormat, dynamicRange: dynamicRange,
                           bitDepth: bitDepth)
    }
}

/// The result of matching one episode's versions to the selected release.
public enum ReleaseMatch: Hashable, Sendable {
    /// The same file naming, or the same release group and format.
    case same(String)
    /// The clear best of the close versions, or the only version that
    /// does not conflict.
    case similar(String)
    /// No version is close enough. The viewer must choose.
    case needsSelection

    public var sourceID: String? {
        switch self {
        case .same(let id), .similar(let id): id
        case .needsSelection: nil
        }
    }
}

public enum ReleaseMatcher {
    static let exactFile = 1_000
    static let groupAndFormat = 900
    static let uniqueName = 850
    static let minimumSimilarity = 80
    static let minimumSpecs = 60
    static let margin = 10

    /// The version of the next episode that is the same release as
    /// `reference`. A difference in resolution, source, HDR, bit depth,
    /// codecs or release group rules a version out. Close versions must
    /// win by a clear margin, so the result never guesses.
    public static func match(_ reference: ReleaseFingerprint, in candidates: [ReleaseFingerprint]) -> ReleaseMatch {
        let referenceProfile = FileProfile(reference.filename)
        let referenceName = normalized(reference.name)
        let nameCount = candidates.filter { referenceName != nil && normalized($0.name) == referenceName }.count
        let scored = candidates.map { candidate in
            (id: candidate.id, score: score(reference, referenceProfile, candidate, nameIsUnique: nameCount == 1))
        }
        let ranked = scored.filter { $0.score > 0 }.sorted { $0.score > $1.score }
        guard let best = ranked.first else { return .needsSelection }
        if best.score >= groupAndFormat { return .same(best.id) }
        if best.score >= uniqueName { return .similar(best.id) }
        if candidates.count == 1 { return .similar(best.id) }
        let runnerUp = ranked.dropFirst().first?.score ?? 0
        guard best.score - runnerUp >= margin else { return .needsSelection }
        return .similar(best.id)
    }

    /// 0 means not the same release.
    static func score(_ reference: ReleaseFingerprint, _ referenceProfile: FileProfile?,
                      _ candidate: ReleaseFingerprint, nameIsUnique: Bool) -> Int {
        guard !conflicts(reference, candidate) else { return 0 }
        let candidateProfile = FileProfile(candidate.filename)
        if let a = referenceProfile, let b = candidateProfile {
            guard a.show == b.show else { return 0 }
            if let group = a.group, let other = b.group, group != other { return 0 }
            if a.template == b.template { return exactFile }
            if a.group != nil, a.group == b.group, a.format == b.format { return groupAndFormat }
            let shared = a.tokens.intersection(b.tokens).count
            if shared >= 4, a.format == b.format || a.format.isEmpty || b.format.isEmpty {
                let similarity = 100 * shared / (a.tokens.count + b.tokens.count - shared)
                if similarity >= minimumSimilarity { return similarity }
            }
        }
        // Jellyfin names local versions after the file's quality suffix,
        // so the same name usually means the same release.
        if nameIsUnique, let name = normalized(reference.name), normalized(candidate.name) == name {
            return uniqueName
        }
        // No usable file names: match the probed facts. The resolution must
        // be known on both sides, and more agreement ranks higher.
        guard let resolution = normalized(reference.resolution), normalized(candidate.resolution) == resolution else {
            return candidateCountsAsUnknown(reference, candidate) ? 1 : 0
        }
        let pairs: [(String?, String?)] = [
            (reference.source, candidate.source), (reference.videoCodec, candidate.videoCodec),
            (reference.audioFormat, candidate.audioFormat), (reference.dynamicRange, candidate.dynamicRange),
            (reference.bitDepth.map(String.init), candidate.bitDepth.map(String.init)),
        ]
        let agreeing = pairs.filter { normalized($0.0) != nil && normalized($0.0) == normalized($0.1) }.count
        return min(minimumSimilarity - 1, minimumSpecs + 4 * agreeing)
    }

    /// True when a known fact differs on both sides.
    static func conflicts(_ a: ReleaseFingerprint, _ b: ReleaseFingerprint) -> Bool {
        let pairs: [(String?, String?)] = [
            (a.resolution, b.resolution), (a.source, b.source), (a.videoCodec, b.videoCodec),
            (a.audioFormat, b.audioFormat), (a.dynamicRange, b.dynamicRange),
            (a.bitDepth.map(String.init), b.bitDepth.map(String.init)),
        ]
        return pairs.contains { pair in
            guard let left = normalized(pair.0), let right = normalized(pair.1) else { return false }
            return left != right
        }
    }

    /// With no resolution on either side and nothing else to compare, a
    /// lone version still counts, at the lowest score. `match` accepts it
    /// only when it is the only candidate.
    private static func candidateCountsAsUnknown(_ a: ReleaseFingerprint, _ b: ReleaseFingerprint) -> Bool {
        normalized(a.resolution) == nil || normalized(b.resolution) == nil
    }

    static func normalized(_ text: String?) -> String? {
        text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().nonBlank
    }
}

/// The parts of a release file name that stay the same from episode to
/// episode: the show, the text after the episode number, the release group
/// and the technical tags.
struct FileProfile: Equatable {
    let show: String
    let group: String?
    let template: String
    let tokens: Set<String>
    let format: Set<String>

    private static let fileExtension = StreamPattern(#"\.(mkv|mp4|m4v|webm|avi|mov|ts)$"#)
    private static let episode = StreamPattern(#"(^|[^a-z0-9])(?:s\d{1,3}[ ._-]*e\d{1,4}|\d{1,3}x\d{1,4})(?![a-z0-9])"#)
    private static let multiEpisode = StreamPattern(#"^[ ._-]*e\d"#)
    private static let technical = StreamPattern(#"\b(?:\d{3,4}p|4k|web[ .-]?(?:dl|rip)|blu[ .-]?ray|hdtv|remux)\b"#)
    private static let groupTag = StreamPattern(#"-([a-z0-9]{2,})$"#)
    private static let notGroup = StreamPattern(
        #"^(?:dl|rip|ray|hdr\d*|sdr|dv|hevc|avc|[hx]26[45]|aac|atmos|opus|proper|repack\d*|internal|\d+p)$"#)
    private static let word = StreamPattern("[a-z0-9]+")
    /// Tags that describe the format, with their common spellings joined.
    private static let formatTags: [String: String] = [
        "2160p": "2160p", "4k": "2160p", "uhd": "2160p", "1080p": "1080p", "720p": "720p", "576p": "576p", "480p": "480p",
        "web": "web", "webdl": "web", "webrip": "webrip", "bluray": "bluray", "blu": "bluray", "remux": "remux", "hdtv": "hdtv",
        "hevc": "hevc", "x265": "hevc", "h265": "hevc", "avc": "avc", "x264": "avc", "h264": "avc", "av1": "av1",
        "dv": "dv", "dovi": "dv", "hdr": "hdr", "hdr10": "hdr", "hdr10plus": "hdr10plus", "sdr": "sdr",
        "10bit": "10bit", "atmos": "atmos", "truehd": "truehd", "dts": "dts", "ddp": "eac3", "ddp5": "eac3",
        "eac3": "eac3", "dd": "ac3", "dd5": "ac3", "ac3": "ac3", "aac": "aac", "flac": "flac", "opus": "opus",
    ]

    init?(_ filename: String?) {
        guard var name = filename?.lowercased().nonBlank else { return nil }
        name = Self.fileExtension.strip(name)
        guard let marker = Self.episode.first(in: name) else { return nil }
        let show = String(name[..<marker.lowerBound]).filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let suffix = String(name[marker.upperBound...]).replacingOccurrences(of: "_", with: ".")
        guard !show.isEmpty, !Self.multiEpisode.test(suffix),
              let technical = Self.technical.first(in: suffix) else { return nil }
        let tag = Self.groupTag.value(in: suffix, group: 1)
        let group = tag.flatMap { Self.notGroup.test($0) ? nil : $0 }
        var end = suffix.endIndex
        if let group { end = suffix.index(end, offsetBy: -(group.count + 1)) }
        let tags = technical.lowerBound <= end ? String(suffix[technical.lowerBound..<end]) : ""
        let tokens = Set(Self.word.values(in: tags))
        self.show = show
        self.group = group
        template = suffix.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        self.tokens = tokens
        format = Set(tokens.compactMap { Self.formatTags[$0] })
    }
}
