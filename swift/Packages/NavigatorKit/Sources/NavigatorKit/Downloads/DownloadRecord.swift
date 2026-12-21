import Foundation

/// Downloads belong to one server account, never to a token or a URL alone.
public struct DownloadAccount: Codable, Hashable, Sendable {
    public let server: URL
    public let userID: String

    public init(server: URL, userID: String) {
        self.server = server
        self.userID = userID
    }
}

/// How the authorized resolver obtained the original file.
public enum DownloadDelivery: String, Codable, Hashable, Sendable {
    case serverFile
    case authorizedRemote
}

public enum DownloadState: String, Codable, Sendable {
    case queued
    case transferring
    case waiting
    case paused
    case failed
    case ready

    var acceptsTransferEvents: Bool {
        self == .queued || self == .transferring || self == .waiting
    }
}

/// A local subtitle's metadata. The file name is derived from its stream index.
struct SavedDownloadSubtitle: Codable, Hashable, Sendable {
    let streamIndex: Int
    let language: String?
    let title: String?
    let codec: String?
    let isForced: Bool
    let isDefault: Bool
}

/// Durable offline metadata. No request headers or signed URLs are stored here.
/// The artwork saved beside a download, so Downloads and the offline title
/// page draw without the server.
public enum DownloadArtwork: String, Codable, CaseIterable, Sendable {
    /// The movie poster, or the series poster for an episode.
    case poster
    /// An episode's own still.
    case still
    /// The movie or series backdrop.
    case backdrop
    /// The movie or series logo.
    case logo

    /// The width to request from the server.
    var maxWidth: Int {
        switch self {
        case .poster: 480
        case .still: 640
        case .backdrop: 1280
        case .logo: 640
        }
    }
}

public struct DownloadRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let account: DownloadAccount
    public let item: MediaItem
    public let mediaSourceID: String
    // Older manifests did not store a delivery kind. Those jobs used only
    // the Jellyfin original-file endpoint and remain recoverable.
    private let storedDelivery: DownloadDelivery?
    public var delivery: DownloadDelivery { storedDelivery ?? .serverFile }
    public let container: String?
    public let technicalLine: String?
    public let versionTitle: String?
    public var expectedBytes: Int64?
    public var receivedBytes: Int64 = 0
    public var bytesPerSecond: Double = 0
    public var state: DownloadState = .queued
    public var errorMessage: String?
    public let durationSeconds: Double?
    public let streams: [PlaybackStream]
    public let chapters: [PlaybackChapter]
    public var positionSeconds: Double
    public var isPlayed: Bool = false
    public let createdAt: Date
    public var lastPlayedAt: Date?
    public var progressSyncedAt: Date?

    // A new generation is allocated before each native task starts.
    var attempt: UUID?
    var credentialDigest: String?
    var retryCount: Int = 0
    var posterAvailable: Bool = false
    /// Saved artwork other than the poster. Optional so older manifests
    /// decode; they have only `posterAvailable`.
    var artwork: Set<DownloadArtwork>?
    var subtitles: [SavedDownloadSubtitle] = []
    /// The provider title whose card art the Downloads card draws while
    /// online. Nil for library metadata and for older manifests.
    public let artworkTitle: CatalogTitle?

    init(plan: JellyfinDownloadPlan, id: UUID = UUID(), createdAt: Date = Date()) {
        self.id = id
        account = plan.account
        var item = plan.item
        item.poster = nil
        item.backdrop = nil
        item.logo = nil
        self.item = item
        mediaSourceID = plan.mediaSourceID
        storedDelivery = plan.delivery
        container = plan.container
        technicalLine = plan.technicalLine
        versionTitle = plan.versionTitle
        expectedBytes = plan.expectedBytes.flatMap { $0 > 0 ? $0 : nil }
        durationSeconds = plan.durationSeconds
        streams = plan.streams
        chapters = plan.chapters.map { PlaybackChapter(name: $0.name, startSeconds: $0.startSeconds) }
        positionSeconds = PlaybackTicks.seconds(plan.item.playbackPositionTicks)
        artworkTitle = plan.artworkTitle
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, account, item, mediaSourceID, container, technicalLine, versionTitle
        case storedDelivery = "delivery"
        case expectedBytes, receivedBytes, bytesPerSecond, state, errorMessage
        case durationSeconds, streams, chapters, positionSeconds, isPlayed, createdAt
        case lastPlayedAt, progressSyncedAt, attempt, credentialDigest, retryCount
        case posterAvailable, artwork, subtitles, artworkTitle
    }

    // The extension has no path separators or other user-supplied components.
    var mediaFileName: String {
        let format = container?.lowercased().split(separator: ",").first.map(String.init)
        let supported = ["mkv", "mp4", "m4v", "mov", "avi", "webm", "ts", "m2ts", "mpg",
                         "mpeg", "wmv", "flv", "ogv", "vob", "asf", "3gp"]
        return "media." + (format.flatMap { supported.contains($0) ? $0 : nil } ?? "video")
    }
}

public enum DownloadError: LocalizedError, Equatable, Sendable {
    case accountMismatch
    case invalidRequest
    case alreadyDownloaded
    case insufficientSpace
    case unavailableStorage
    case notFound
    case invalidState
    case invalidResponse
    case wrongSize
    case emptyFile
    case unauthorized
    case serverStatus(Int)

    public var errorDescription: String? {
        switch self {
        case .accountMismatch: "Sign in to this download's account."
        case .invalidRequest: "This media source cannot be downloaded."
        case .alreadyDownloaded: "This version is already in Downloads."
        case .insufficientSpace: "There is not enough free storage."
        case .unavailableStorage: "Navigator cannot access download storage."
        case .notFound: "This download is no longer available."
        case .invalidState: "This download cannot be started again yet."
        case .invalidResponse: "The server did not return a video file."
        case .wrongSize: "The video file has an unexpected size."
        case .emptyFile: "The server returned an empty file."
        case .unauthorized: "The server denied the download. Check your account."
        case .serverStatus(let status): "The server returned an error (\(status))."
        }
    }
}

/// Native task identifiers are scoped to a session; the description is durable.
struct DownloadAttempt: Equatable, Hashable, Sendable {
    let id: UUID
    let generation: UUID

    var description: String { "\(id.uuidString):\(generation.uuidString)" }

    init(id: UUID, generation: UUID) {
        self.id = id
        self.generation = generation
    }

    init?(_ description: String?) {
        guard let parts = description?.split(separator: ":"), parts.count == 2,
              let id = UUID(uuidString: String(parts[0])),
              let generation = UUID(uuidString: String(parts[1])) else { return nil }
        self.init(id: id, generation: generation)
    }
}

extension SeriesEpisode {
    /// A downloaded episode as the title page's episode card draws it, from
    /// the record alone, so the offline page needs no server. Nil when the
    /// record is not an episode with a season and number.
    public init?(download record: DownloadRecord) {
        guard record.item.kind == .episode,
              let season = record.item.seasonNumber, let number = record.item.episodeNumber,
              let coordinates = EpisodeCoordinates(season: season, episode: number) else { return nil }
        item = record.item
        self.coordinates = coordinates
        lastEpisodeNumber = number
        image = nil
        releaseDate = nil
        let duration = record.durationSeconds ?? 0
        userData = LibraryUserData(
            isPlayed: record.isPlayed,
            positionSeconds: record.isPlayed ? 0 : record.positionSeconds,
            progress: duration > 0 && !record.isPlayed ? min(1, record.positionSeconds / duration) : nil
        )
        durationSeconds = duration
        isPlayable = record.state == .ready
    }
}

extension LibraryUserData {
    init(isPlayed: Bool, positionSeconds: Double, progress: Double?) {
        self.isPlayed = isPlayed
        isFavorite = false
        likes = nil
        playCount = nil
        unplayedCount = nil
        self.positionSeconds = positionSeconds
        self.progress = progress
        lastPlayed = nil
    }
}
