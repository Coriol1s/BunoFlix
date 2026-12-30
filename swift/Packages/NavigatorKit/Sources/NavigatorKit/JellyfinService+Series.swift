import Foundation
import JellyfinAPI

public struct EpisodeCoordinates: Hashable, Codable, Sendable, Comparable {
    public let season: Int
    public let episode: Int

    public init?(season: Int, episode: Int) {
        guard (0...10_000).contains(season), (1...10_000).contains(episode) else { return nil }
        self.season = season
        self.episode = episode
    }

    public var code: String { "S\(season) • E\(episode)" }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.season, lhs.episode) < (rhs.season, rhs.episode)
    }
}

public struct TimeLeftLabel: Hashable, Codable, Sendable {
    public let label: String
    public let spoken: String

    public init(seconds: Double) {
        let total = Int(exactly: seconds.isFinite ? max(0, ceil(seconds / 60)) : 0) ?? 0
        let hours = total / 60
        let minutes = total % 60
        let showMinutes = minutes != 0 || hours == 0
        let compact = [hours > 0 ? "\(hours)h" : nil, showMinutes ? "\(minutes)m" : nil]
        let expanded = [
            hours > 0 ? "\(hours) hour\(hours == 1 ? "" : "s")" : nil,
            showMinutes ? "\(minutes) minute\(minutes == 1 ? "" : "s")" : nil,
        ]
        label = compact.compactMap { $0 }.joined(separator: " ") + " left"
        spoken = expanded.compactMap { $0 }.joined(separator: " ") + " left"
    }
}

public struct LibraryUserData: Hashable, Codable, Sendable {
    public let isPlayed: Bool
    public let isFavorite: Bool
    public let likes: Bool?
    public let playCount: Int?
    public let unplayedCount: Int?
    public let positionSeconds: Double
    public let progress: Double?
    public let lastPlayed: Date?

    public static let none = LibraryUserData(positionSeconds: 0, durationSeconds: 0, isPlayed: false)

    /// Progress kept outside Jellyfin.
    public init(positionSeconds: Double, durationSeconds: Double, isPlayed: Bool) {
        self.isPlayed = isPlayed
        isFavorite = false
        likes = nil
        playCount = nil
        unplayedCount = nil
        self.positionSeconds = isPlayed ? 0 : positionSeconds
        progress = !isPlayed && durationSeconds > 0 && positionSeconds > 0 ? min(1, positionSeconds / durationSeconds) : nil
        lastPlayed = nil
    }

    init(_ user: UserItemDataDto?) {
        isPlayed = user?.isPlayed == true
        isFavorite = user?.isFavorite == true
        likes = user?.isLikes
        playCount = user?.playCount
        unplayedCount = user?.unplayedItemCount
        positionSeconds = secondsFromTicks(user?.playbackPositionTicks)
        progress = user?.playedPercentage.map { min(1, max(0, $0 / 100)) }
        lastPlayed = user?.lastPlayedDate
    }
}

public struct SeriesSeason: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let number: Int
    public let name: String
    public let episodeCount: Int?
    public let poster: ImageRef?
    public let userData: LibraryUserData?

    // public so the downloaded title page can list only its saved seasons
    public init(id: String, number: Int, name: String?, episodeCount: Int?, poster: ImageRef? = nil, userData: LibraryUserData? = nil) {
        self.id = id
        self.number = number
        self.name = name?.nonBlank ?? (number == 0 ? "Specials" : "Season \(number)")
        self.episodeCount = episodeCount
        self.poster = poster
        self.userData = userData
    }
}

public struct SeriesEpisode: Identifiable, Hashable, Codable, Sendable {
    public var id: String { item.id }
    public let item: MediaItem
    public let coordinates: EpisodeCoordinates
    public let lastEpisodeNumber: Int
    public let image: ImageRef?
    public let releaseDate: Date?
    public let userData: LibraryUserData
    public let durationSeconds: Double
    public let isPlayable: Bool

    public var timeLeft: TimeLeftLabel? {
        guard durationSeconds > 0, userData.positionSeconds > 0 else { return nil }
        return TimeLeftLabel(seconds: durationSeconds - userData.positionSeconds)
    }

    init?(_ dto: BaseItemDto) {
        guard dto.type == .episode, let item = JellyfinService.mediaItem(dto),
              let coordinates = dto.episodeCoordinates else { return nil }
        self.item = item
        self.coordinates = coordinates
        lastEpisodeNumber = max(coordinates.episode, dto.indexNumberEnd ?? coordinates.episode)
        image = dto.imageTags?["Primary"].map { ImageRef(itemID: item.id, kind: .primary, tag: $0) }
        releaseDate = dto.premiereDate
        userData = LibraryUserData(dto.userData)
        durationSeconds = secondsFromTicks(dto.runTimeTicks)
        isPlayable = dto.locationType != .virtual
    }
}

func secondsFromTicks(_ ticks: Int?) -> Double { Double(max(0, ticks ?? 0)) / 10_000_000 }

extension BaseItemDto {
    var episodeCoordinates: EpisodeCoordinates? {
        guard let parentIndexNumber, let indexNumber else { return nil }
        return EpisodeCoordinates(season: parentIndexNumber, episode: indexNumber)
    }
}

extension JellyfinService {
    public func loadSeasons(seriesID: String) async throws -> [SeriesSeason] {
        var parameters = Paths.GetSeasonsParameters()
        parameters.userID = session.userID
        parameters.enableUserData = true
        parameters.fields = [.childCount]
        let result = try await client.send(Paths.getSeasons(seriesID: seriesID, parameters: parameters)).value
        return Self.seasons(result.items ?? [])
    }

    public func loadEpisodes(seriesID: String, season: Int? = nil) async throws -> [SeriesEpisode] {
        var parameters = Paths.GetEpisodesParameters()
        parameters.userID = session.userID
        parameters.season = season
        parameters.enableUserData = true
        parameters.fields = Self.listFields
        let result = try await client.send(Paths.getEpisodes(seriesID: seriesID, parameters: parameters)).value
        return Self.episodes(result.items ?? [], season: season)
    }

    public func loadEpisode(seriesID: String, coordinates: EpisodeCoordinates) async throws -> SeriesEpisode? {
        try await loadEpisodes(seriesID: seriesID, season: coordinates.season).first {
            $0.coordinates.episode <= coordinates.episode && coordinates.episode <= $0.lastEpisodeNumber && $0.isPlayable
        }
    }

    public func loadNextUpEpisode(seriesID: String) async throws -> SeriesEpisode? {
        try await loadNextUpItems(seriesID: seriesID, limit: 1).compactMap(SeriesEpisode.init).first { $0.isPlayable }
    }

    /// Resuming a special never changes the default season. Explicit
    /// navigation can still select a special.
    public static func selectedSeason(_ seasons: [SeriesSeason], chosen: Int? = nil,
                                      resume: EpisodeCoordinates? = nil) -> Int {
        if let chosen { return chosen }
        if let resume, resume.season > 0, seasons.contains(where: { $0.number == resume.season }) { return resume.season }
        return seasons.first { $0.number > 0 }?.number ?? seasons.first?.number ?? 1
    }

    public static func selectedEpisode(_ episodes: [SeriesEpisode], season: Int,
                                       requested: EpisodeCoordinates? = nil) -> EpisodeCoordinates? {
        if let requested, requested.season == season { return requested }
        return episodes.first { $0.coordinates.season == season }?.coordinates
    }

    /// The requested episode's file, or the first episode of the play season.
    public static func playEpisode(_ episodes: [SeriesEpisode], season: Int,
                                   requested: EpisodeCoordinates? = nil) -> SeriesEpisode? {
        guard let target = selectedEpisode(episodes, season: season, requested: requested) else { return nil }
        return episodes.first { $0.coordinates.episode <= target.episode && target.episode <= $0.lastEpisodeNumber }
            ?? episodes.first
    }

    func loadNextUpItems(seriesID: String? = nil, limit: Int = 24) async throws -> [BaseItemDto] {
        let parameters = Paths.GetNextUpParameters(
            userID: session.userID, limit: limit, fields: Self.listFields,
            seriesID: seriesID, enableUserData: true, enableTotalRecordCount: false,
            enableResumable: seriesID != nil
        )
        return try await client.send(Paths.getNextUp(parameters: parameters)).value.items ?? []
    }

    static func seasons(_ items: [BaseItemDto]) -> [SeriesSeason] {
        items.compactMap { dto -> SeriesSeason? in
            guard dto.type == .season, let id = dto.id, let number = dto.indexNumber, (0...10_000).contains(number) else { return nil }
            let poster = dto.imageTags?["Primary"].map { ImageRef(itemID: id, kind: .primary, tag: $0) }
            return SeriesSeason(id: id, number: number, name: dto.name, episodeCount: dto.episodeCount ?? dto.childCount,
                                poster: poster, userData: LibraryUserData(dto.userData))
        }.sorted { $0.number < $1.number }
    }

    static func episodes(_ items: [BaseItemDto], season: Int?) -> [SeriesEpisode] {
        unique(items.compactMap(SeriesEpisode.init).filter { season == nil || $0.coordinates.season == season }, by: \.id)
            .sorted { $0.coordinates < $1.coordinates }
    }
}
