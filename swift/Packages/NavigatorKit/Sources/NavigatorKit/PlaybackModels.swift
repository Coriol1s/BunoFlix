import Foundation

/// The player that will open a stream. Each one sends the server its own
/// device profile, so the server knows what it can play without converting.
public enum PlaybackClient: Sendable {
    /// AetherEngine: FFmpeg demuxing with VideoToolbox decoding. Plays MKV,
    /// HEVC, AV1, HDR10 and Dolby Vision files as they are.
    case aether
    /// AVPlayer: MP4 and MOV with codecs Apple decodes, an HLS transcode otherwise.
    case avPlayer
}

/// How the server delivers the stream, in the words Jellyfin reports use.
public enum PlaybackMethod: String, Sendable {
    case directPlay = "DirectPlay"
    case directStream = "DirectStream"
    case transcode = "Transcode"
}

/// One audio, video or subtitle stream in a media source.
public struct PlaybackStream: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case video
        case audio
        case subtitle
    }

    /// The server's stream index, used in reports and subtitle URLs.
    public var index: Int
    public var kind: Kind
    public var codec: String?
    public var profile: String?
    public var language: String?
    public var title: String?
    public var displayTitle: String?
    public var channels: Int?
    public var width: Int?
    public var height: Int?
    public var bitDepth: Int?
    /// Jellyfin's range type, such as `SDR`, `HDR10` or `DOVIWithHDR10`.
    public var videoRange: String?
    public var isDefault: Bool
    public var isForced: Bool
    public var isHearingImpaired: Bool
    public var isExternal: Bool
    public var isTextSubtitle: Bool

    public var id: Int { index }

    public init(
        index: Int,
        kind: Kind,
        codec: String? = nil,
        profile: String? = nil,
        language: String? = nil,
        title: String? = nil,
        displayTitle: String? = nil,
        channels: Int? = nil,
        width: Int? = nil,
        height: Int? = nil,
        bitDepth: Int? = nil,
        videoRange: String? = nil,
        isDefault: Bool = false,
        isForced: Bool = false,
        isHearingImpaired: Bool = false,
        isExternal: Bool = false,
        isTextSubtitle: Bool = false
    ) {
        self.index = index
        self.kind = kind
        self.codec = codec
        self.profile = profile
        self.language = language
        self.title = title
        self.displayTitle = displayTitle
        self.channels = channels
        self.width = width
        self.height = height
        self.bitDepth = bitDepth
        self.videoRange = videoRange
        self.isDefault = isDefault
        self.isForced = isForced
        self.isHearingImpaired = isHearingImpaired
        self.isExternal = isExternal
        self.isTextSubtitle = isTextSubtitle
    }
}

/// A chapter mark from the server. Chapters only have a start; each one ends
/// where the next starts.
public struct PlaybackChapter: Hashable, Codable, Sendable {
    public var name: String?
    public var startSeconds: Double
    /// The server's chapter image, when it extracted one.
    public var imageURL: URL?

    public init(name: String?, startSeconds: Double, imageURL: URL? = nil) {
        self.name = name
        self.startSeconds = startSeconds
        self.imageURL = imageURL
    }
}

/// A subtitle file next to the video. The URL carries the key, because the
/// player fetches it without custom headers.
public struct ExternalSubtitle: Identifiable, Hashable, Sendable {
    public var streamIndex: Int
    public var url: URL
    public var language: String?
    public var title: String?
    public var codec: String?
    public var isForced: Bool
    public var isDefault: Bool

    public var id: Int { streamIndex }

    public init(streamIndex: Int, url: URL, language: String?, title: String?, codec: String? = nil, isForced: Bool = false, isDefault: Bool = false) {
        self.streamIndex = streamIndex
        self.url = url
        self.language = language
        self.title = title
        self.codec = codec
        self.isForced = isForced
        self.isDefault = isDefault
    }
}

/// One file version of an item, such as a director's cut or a 4K copy.
public struct MediaVersion: Identifiable, Hashable, Sendable {
    public var id: String
    /// The version's name, only when the item has more than one.
    public var title: String?
    /// A release-style line such as `1080p HDR10 HEVC 10bit EAC3 5.1`.
    public var technicalLine: String?
    public var filename: String?
    public var size: Int?

    public init(id: String, title: String?, technicalLine: String?, filename: String? = nil, size: Int? = nil) {
        self.id = id
        self.title = title
        self.technicalLine = technicalLine
        self.filename = filename
        self.size = size
    }
}

/// Everything the player needs to open one item, and to report on it.
public struct PlaybackSession: Sendable {
    public var itemID: String
    public var mediaSourceID: String
    public var playSessionID: String?
    public var url: URL
    /// Headers the player sends with every media request.
    public var httpHeaders: [String: String]
    public var method: PlaybackMethod
    /// The bitrate preference used to negotiate this session.
    public var streamingQuality: StreamingQuality
    /// Where to start, from the server's resume point.
    public var startSeconds: Double
    public var durationSeconds: Double?
    public var container: String?
    public var streams: [PlaybackStream]
    public var externalSubtitles: [ExternalSubtitle]
    /// WebVTT for every text subtitle stream by stream index, for the second
    /// subtitle track. Includes embedded streams, unlike `externalSubtitles`.
    public var secondarySubtitleURLs: [Int: URL]
    public var chapters: [PlaybackChapter]
    public var versions: [MediaVersion]
    public var technicalLine: String?
    /// The chosen source's `HasSegments` flag. False means the server has no
    /// media segments for it, so the player skips that request. Nil when the
    /// server does not say.
    public var hasSegments: Bool?
    public var trackDefaults: ServerTrackDefaults?
    public var trickplay: TrickplaySource?
    /// A live channel: no length, no resume point, no seeking.
    public var isLive = false
    /// The server's open connection to the channel, closed by the stop report.
    public var liveStreamID: String?
    /// Played from the channel's own address, not through the server.
    public var isFromSource = false

    public init(
        itemID: String,
        mediaSourceID: String,
        playSessionID: String?,
        url: URL,
        httpHeaders: [String: String] = [:],
        method: PlaybackMethod,
        startSeconds: Double = 0,
        durationSeconds: Double? = nil,
        container: String? = nil,
        streams: [PlaybackStream] = [],
        externalSubtitles: [ExternalSubtitle] = [],
        secondarySubtitleURLs: [Int: URL] = [:],
        chapters: [PlaybackChapter] = [],
        versions: [MediaVersion] = [],
        technicalLine: String? = nil,
        hasSegments: Bool? = nil,
        trackDefaults: ServerTrackDefaults? = nil,
        streamingQuality: StreamingQuality = .original,
        trickplay: TrickplaySource? = nil
    ) {
        self.itemID = itemID
        self.mediaSourceID = mediaSourceID
        self.playSessionID = playSessionID
        self.url = url
        self.httpHeaders = httpHeaders
        self.method = method
        self.startSeconds = startSeconds
        self.durationSeconds = durationSeconds
        self.container = container
        self.streams = streams
        self.externalSubtitles = externalSubtitles
        self.secondarySubtitleURLs = secondarySubtitleURLs
        self.chapters = chapters
        self.versions = versions
        self.technicalLine = technicalLine
        self.hasSegments = hasSegments
        self.trackDefaults = trackDefaults
        self.streamingQuality = streamingQuality
        self.trickplay = trickplay
    }

    public var audioStreams: [PlaybackStream] { streams.filter { $0.kind == .audio } }
    public var subtitleStreams: [PlaybackStream] { streams.filter { $0.kind == .subtitle } }
    public var videoStream: PlaybackStream? { streams.first { $0.kind == .video } }
}

/// Jellyfin counts time in ticks of 100 nanoseconds.
public enum PlaybackTicks {
    public static let perSecond = 10_000_000

    public static func seconds(_ ticks: Int?) -> Double {
        guard let ticks, ticks > 0 else { return 0 }
        return Double(ticks) / Double(perSecond)
    }

    public static func ticks(_ seconds: Double) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int((seconds * Double(perSecond)).rounded())
    }
}
