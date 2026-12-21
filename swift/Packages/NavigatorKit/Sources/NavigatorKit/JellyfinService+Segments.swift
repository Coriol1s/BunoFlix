import Foundation
import JellyfinAPI

// Media segments, the next episode and the server's autoplay setting.
// Plan: apple/docs/skip-and-next-episode.md, section 2.

/// The IMDb, TMDB and TVDB IDs Jellyfin stores for an item.
struct ProviderIDs: Hashable, Sendable {
    var imdb: String?
    var tmdb: Int?
    var tvdb: Int?

    init(imdb: String? = nil, tmdb: Int? = nil, tvdb: Int? = nil) {
        self.imdb = imdb
        self.tmdb = tmdb
        self.tvdb = tvdb
    }

    init(_ values: [String: String]?) {
        func value(_ key: String) -> String? {
            values?.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value.trimmingCharacters(in: .whitespaces)
        }
        func number(_ key: String) -> Int? { value(key).flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil } }
        imdb = value("Imdb").flatMap { $0.isIMDbID ? $0 : nil }
        tmdb = number("Tmdb")
        tvdb = number("Tvdb")
    }

    var isEmpty: Bool { imdb == nil && tmdb == nil && tvdb == nil }
}

/// Series provider IDs, kept for the app's lifetime. They rarely change,
/// and every episode of a show needs them.
actor SeriesProviderIDMemory {
    private var cached: [String: ProviderIDs] = [:]

    func ids(seriesID: String, fetch: @Sendable () async throws -> ProviderIDs) async throws -> ProviderIDs {
        if let hit = cached[seriesID] { return hit }
        let ids = try await fetch()
        cached[seriesID] = ids
        return ids
    }
}

extension JellyfinService {
    // MARK: Segments

    /// The item's media segments from `/MediaSegments/{itemId}`, as skip
    /// segments. Intro Skipper, Chapter Segments and the TheIntroDB plugin
    /// write here. Unknown segments are dropped.
    public func jellyfinSegments(itemID: String) async throws -> [SkipSegment] {
        let result = try await client.send(Paths.getItemSegments(itemID: itemID)).value
        return Self.skipSegments(result.items ?? [])
    }

    static func skipSegments(_ segments: [MediaSegmentDto]) -> [SkipSegment] {
        segments.compactMap { dto -> SkipSegment? in
            guard let kind = skipKind(dto.type), let startTicks = dto.startTicks, let endTicks = dto.endTicks else { return nil }
            let start = Double(max(0, startTicks)) / Double(PlaybackTicks.perSecond)
            let end = Double(endTicks) / Double(PlaybackTicks.perSecond)
            guard end > start else { return nil }
            return SkipSegment(kind: kind, start: start, end: end, source: .jellyfin, trust: .exact)
        }
        .sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    }

    static func skipKind(_ type: MediaSegmentType?) -> SkipSegment.Kind? {
        switch type {
        case .intro: .intro
        case .recap: .recap
        case .outro: .credits
        case .preview: .preview
        case .commercial: .commercial
        case .unknown, nil: nil
        }
    }

    // MARK: Next episode

    /// The episode after `item` in the server's order, across seasons and
    /// specials. Skips episodes that have no file or have not aired. Nil at
    /// the end of the series, or when `item` is not an episode.
    ///
    /// `/Shows/NextUp` is not used: it returns the current episode until it
    /// passes 90 %.
    public func nextEpisode(after item: MediaItem) async throws -> MediaItem? {
        guard item.kind == .episode, let seriesID = item.seriesID else { return nil }
        let parameters = Paths.GetEpisodesParameters(
            userID: session.userID,
            fields: Self.listFields + [.mediaSourceCount],
            isMissing: false,
            startItemID: item.id,
            limit: 6,
            enableUserData: true
        )
        let result = try await client.send(Paths.getEpisodes(seriesID: seriesID, parameters: parameters)).value
        return Self.followingEpisode(result.items ?? [], after: item.id).flatMap(Self.mediaItem)
    }

    /// The first playable, aired episode after `currentID` in a list that
    /// starts at the current episode.
    static func followingEpisode(_ items: [BaseItemDto], after currentID: String, now: Date = .now) -> BaseItemDto? {
        let start = items.firstIndex { $0.id == currentID }.map { $0 + 1 } ?? 0
        return items[start...].first { dto in
            dto.id != nil && dto.id != currentID
                && dto.type == .episode
                && dto.locationType != .virtual
                && dto.isPlaceHolder != true
                // The server leaves the count out when it is 1.
                && (dto.mediaSourceCount ?? 1) > 0
                && !(dto.premiereDate.map { $0 > now } ?? false)
        }
    }

    // MARK: Autoplay

    /// The server's "Play next episode automatically" setting for the
    /// signed-in user. Jellyfin turns it on by default.
    public func nextEpisodeAutoplay() async throws -> Bool {
        let user = try await client.send(Paths.getCurrentUser).value
        return user.configuration?.enableNextEpisodeAutoPlay ?? true
    }

    /// Saves the autoplay setting on the server. It reads the user's
    /// configuration first and changes only this field.
    public func setNextEpisodeAutoplay(_ enabled: Bool) async throws {
        try await updateUserConfiguration { configuration in
            configuration.enableNextEpisodeAutoPlay = enabled
        }
    }

    // MARK: Online lookups

    /// What online skip providers need for this item: the show's IMDb, TMDB
    /// and TVDB IDs with the season, episode and the episode's own TVDB ID,
    /// or a movie's own IDs. Nil when the server has no IDs or the request
    /// fails. Series IDs are kept in memory.
    public func skipTimingQuery(for item: MediaItem, durationSeconds: Double) async -> SkipTimingQuery? {
        guard durationSeconds.isFinite, durationSeconds > 0 else { return nil }
        switch item.kind {
        case .movie:
            guard let dto = try? await client.send(Paths.getItem(itemID: item.id, userID: session.userID)).value else { return nil }
            return Self.skipTimingQuery(kind: .movie, ids: ProviderIDs(dto.providerIDs), durationSeconds: durationSeconds)
        case .episode:
            guard let seriesID = item.seriesID else { return nil }
            async let episodeRequest = try? client.send(Paths.getItem(itemID: item.id, userID: session.userID)).value
            async let seriesRequest = try? seriesProviderIDMemory.ids(seriesID: seriesID) { [client, session] in
                ProviderIDs(try await client.send(Paths.getItem(itemID: seriesID, userID: session.userID)).value.providerIDs)
            }
            let (episode, series) = await (episodeRequest, seriesRequest)
            guard let series else { return nil }
            return Self.skipTimingQuery(
                kind: .episode, ids: series, episodeIDs: ProviderIDs(episode?.providerIDs),
                season: item.seasonNumber ?? episode?.parentIndexNumber,
                episode: item.episodeNumber ?? episode?.indexNumber,
                durationSeconds: durationSeconds
            )
        case .series:
            return nil
        }
    }

    static func skipTimingQuery(kind: SkipTimingQuery.Kind, ids: ProviderIDs, episodeIDs: ProviderIDs? = nil,
                                season: Int? = nil, episode: Int? = nil, durationSeconds: Double) -> SkipTimingQuery? {
        guard !ids.isEmpty, durationSeconds.isFinite, durationSeconds > 0 else { return nil }
        switch kind {
        case .movie:
            return SkipTimingQuery(kind: .movie, imdbID: ids.imdb, tmdbID: ids.tmdb, tvdbID: ids.tvdb, durationSeconds: durationSeconds)
        case .episode:
            guard let season, season >= 0, let episode, episode >= 1 else { return nil }
            return SkipTimingQuery(kind: .episode, imdbID: ids.imdb, tmdbID: ids.tmdb, tvdbID: ids.tvdb,
                                   tvdbEpisodeID: episodeIDs?.tvdb, season: season, episode: episode,
                                   durationSeconds: durationSeconds)
        }
    }
}
