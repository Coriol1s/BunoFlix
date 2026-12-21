import Foundation

/// The kinds of library item the prototype shows.
public enum MediaKind: String, Codable, Sendable {
    case movie
    case series
    case episode
}

/// A library item reduced to what Home, the title page and the player need.
public struct MediaItem: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public var kind: MediaKind
    public var name: String
    public var overview: String?
    public var year: Int?
    public var runtimeMinutes: Int?
    public var officialRating: String?
    public var communityRating: Double?
    public var genres: [String]
    /// Show name and coordinates for an episode.
    public var seriesID: String?
    public var seriesName: String?
    public var seasonNumber: Int?
    public var episodeNumber: Int?
    /// Fraction watched, 0...1, when the user started it.
    public var progress: Double?
    public var playbackPositionTicks: Int?
    public var backdrop: ImageRef?
    public var poster: ImageRef?
    public var logo: ImageRef?

    public init(
        id: String,
        kind: MediaKind,
        name: String,
        overview: String? = nil,
        year: Int? = nil,
        runtimeMinutes: Int? = nil,
        officialRating: String? = nil,
        communityRating: Double? = nil,
        genres: [String] = [],
        seriesID: String? = nil,
        seriesName: String? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        progress: Double? = nil,
        playbackPositionTicks: Int? = nil,
        backdrop: ImageRef? = nil,
        poster: ImageRef? = nil,
        logo: ImageRef? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.overview = overview
        self.year = year
        self.runtimeMinutes = runtimeMinutes
        self.officialRating = officialRating
        self.communityRating = communityRating
        self.genres = genres
        self.seriesID = seriesID
        self.seriesName = seriesName
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.progress = progress
        self.playbackPositionTicks = playbackPositionTicks
        self.backdrop = backdrop
        self.poster = poster
        self.logo = logo
    }

    /// `S1 E2` for an episode.
    public var episodeCode: String? {
        guard kind == .episode, let seasonNumber, let episodeNumber else { return nil }
        return "S\(seasonNumber) E\(episodeNumber)"
    }

    /// The item the title page shows: the show for an episode, the item itself otherwise.
    public var titleID: String {
        kind == .episode ? (seriesID ?? id) : id
    }

    /// Remaining minutes for a started title.
    public var minutesLeft: Int? {
        guard let runtimeMinutes, let progress, progress > 0 else { return nil }
        return max(1, Int((Double(runtimeMinutes) * (1 - progress)).rounded()))
    }
}

/// A server image: the item that owns it, its type and cache tag.
public struct ImageRef: Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case primary = "Primary"
        case backdrop = "Backdrop"
        case logo = "Logo"
        case thumb = "Thumb"
    }

    public let itemID: String
    public let kind: Kind
    public let tag: String

    public init(itemID: String, kind: Kind, tag: String) {
        self.itemID = itemID
        self.kind = kind
        self.tag = tag
    }
}

/// Everything Home shows, in display order.
public struct HomeContent: Sendable, Equatable {
    public var featured: [MediaItem]
    public var continueWatching: [MediaItem]
    public var recentMovies: [MediaItem]
    public var recentShows: [MediaItem]

    public init(featured: [MediaItem] = [], continueWatching: [MediaItem] = [], recentMovies: [MediaItem] = [], recentShows: [MediaItem] = []) {
        self.featured = featured
        self.continueWatching = continueWatching
        self.recentMovies = recentMovies
        self.recentShows = recentShows
    }

    public var isEmpty: Bool {
        featured.isEmpty && continueWatching.isEmpty && recentMovies.isEmpty && recentShows.isEmpty
    }
}

/// The signed-in account, persisted in the Keychain.
public struct StoredSession: Codable, Equatable, Sendable {
    public var server: URL
    public var serverName: String?
    public var userID: String
    public var userName: String
    public var accessToken: String
    public var deviceID: String

    public init(server: URL, serverName: String?, userID: String, userName: String, accessToken: String, deviceID: String) {
        self.server = server
        self.serverName = serverName
        self.userID = userID
        self.userName = userName
        self.accessToken = accessToken
        self.deviceID = deviceID
    }
}

/// The signed-in user as the account button draws them: the name, and the
/// tag of their Jellyfin profile picture when they set one. Kept with the
/// session in memory, not in the Keychain, and read again each launch.
public struct AccountProfile: Hashable, Codable, Sendable {
    public let userID: String
    public let name: String
    public let imageTag: String?

    public init(userID: String, name: String, imageTag: String?) {
        self.userID = userID
        self.name = name
        self.imageTag = imageTag
    }

    /// The letter shown when there is no picture: the name's first letter
    /// or digit, uppercased.
    public static func initial(of name: String) -> String {
        guard let first = name.first(where: { $0.isLetter || $0.isNumber }) else { return "?" }
        return String(first).uppercased()
    }
}
