import NavigatorKit
import NuvioKit
import SwiftUI

/// Everything one title page shows: the title's details, a show's seasons
/// and episodes, saved progress, related titles and the local like.
///
/// The page draws the summary it was opened with on the first frame, then
/// the details from one source. With Jellyfin as the source, a library
/// title shows the server's details and artwork only. With Cinemeta or
/// TMDB, the server's details wait for the provider's, so the page never
/// draws one source's logo, backdrop or genres and then swaps to another.
///
/// A catalog title (signed out, or not in the library) has no Jellyfin
/// details: the page fills from Cinemeta or TMDB alone, as mobile does.
///
/// A library title saves what it loaded, in memory for this launch and on
/// disk (`StartupCache`) for the next. Opened again, the page draws the
/// saved copy at once, then refreshes it from the server.
@MainActor
@Observable
final class TitleModel {
    let summary: MediaItem
    private(set) var details: TitleDetails?
    private(set) var loadFailed = false
    private(set) var seasons: [SeriesSeason] = []
    private(set) var episodesBySeason: [Int: [SeriesEpisode]] = [:]
    private(set) var loadingSeasons: Set<Int> = []
    /// Seasons picked in the menu whose load has not started yet. The load
    /// runs in a task, so without this the rail would show "not available"
    /// for a frame and the page would jump.
    private var pendingSeasons: Set<Int> = []
    /// The episode Jellyfin would resume or play next.
    private(set) var resume: SeriesEpisode?
    private(set) var seasonFacts: [Int: [Int: EpisodeMetadata]] = [:]
    private(set) var related: [MediaItem] = []
    /// Related catalog titles, for a catalog page.
    private(set) var relatedCatalog: [CatalogEntry] = []
    // parity: title.collection
    /// The TMDB collection a movie belongs to (such as Dune Collection),
    /// with this movie left out. Nil for series, without a TMDB token, or
    /// when the movie is in none.
    private(set) var collection: MovieCollection?
    /// The public catalog entry, for a title with no library item.
    let catalog: CatalogEntry?
    private(set) var loadingCatalog = false
    /// Nuvio mode: watched marks, positions and the heart come from Nuvio.
    let nuvio: Bool
    /// The catalog title on screen, to draw again after a change.
    private var shownCatalog: CatalogTitle?
    // parity: title.like
    private(set) var liked: Bool
    /// The library title uses the server's details only (Jellyfin source).
    private(set) var usesLibraryMetadata = false
    /// The metadata revision the details came from. A new source or token
    /// clears them, so the old source's art does not stay on screen.
    private var loadedRevision: Int?
    /// The metadata revision a catalog page opened with. Its summary came
    /// from that source, so after a change its artwork is not a fallback.
    private var catalogRevision: Int?

    /// A season picked in the season menu.
    var chosenSeason: Int?
    /// The episode the page was opened for (an episode route). Play starts
    /// it until the page reloads after playback. Cards and Shuffle play an
    /// episode without changing Play.
    var selectedEpisode: EpisodeCoordinates?
    /// The card the rail scrolls to (episode route, Shuffle). Ordinary taps
    /// never move the rail.
    var railFocus: EpisodeCoordinates?

    init(summary: MediaItem, episode: EpisodeCoordinates? = nil, catalog: CatalogEntry? = nil, nuvio: Bool = false) {
        self.nuvio = nuvio
        self.summary = summary
        self.catalog = catalog
        chosenSeason = episode?.season
        selectedEpisode = episode
        railFocus = episode
        liked = nuvio ? NuvioStore.shared.isSaved(contentID: summary.id, isMovie: summary.kind == .movie)
            : LocalLikes.isLiked(kind: summary.kind, id: summary.id)
        if let catalog {
            apply(catalog.title)
        } else if let saved = LibraryTitleMemory.saved[summary.id] {
            // Drawn on the first frame. `load` drops it if the metadata
            // source changed since.
            restore(saved.snapshot)
            loadedRevision = saved.revision
        }
    }

    var item: MediaItem { details?.item ?? summary }
    var isSeries: Bool { summary.kind == .series }
    var isCatalog: Bool { catalog != nil }

    /// Details are still on their way, and there is no synopsis yet.
    var isLoadingDetails: Bool {
        isCatalog ? loadingCatalog : details == nil && !loadFailed
    }

    // MARK: Seasons and episodes

    var season: Int {
        JellyfinService.selectedSeason(seasons, chosen: chosenSeason, resume: resume?.coordinates)
    }

    var seasonEpisodes: [SeriesEpisode] { episodesBySeason[season] ?? [] }

    var isLoadingEpisodes: Bool {
        (loadingSeasons.contains(season) || pendingSeasons.contains(season)) && seasonEpisodes.isEmpty
    }

    /// The season Play continues in: the opened episode's, else the resume
    /// episode's, else the first. Browsing seasons in the menu does not
    /// move it, so Play always means "continue where I am".
    var playSeason: Int {
        JellyfinService.selectedSeason(seasons, chosen: selectedEpisode?.season, resume: resume?.coordinates)
    }

    /// The episode Play starts: the opened episode, else the resume episode,
    /// else the play season's first.
    var playEpisode: SeriesEpisode? {
        let season = playSeason
        let episodes = episodesBySeason[season] ?? []
        return JellyfinService.playEpisode(episodes, season: season, requested: selectedEpisode ?? resume?.coordinates)
    }

    /// Provider facts for an episode: names, ratings, runtimes and dates
    /// from the title's catalog entry, with TMDB season facts applied.
    func catalogEpisode(_ episode: SeriesEpisode) -> CatalogEpisode? {
        let coordinates = episode.coordinates
        let entry = details?.metadata?.episodes?.first { $0.coordinates == coordinates }
        return entry?.applying(seasonFacts[coordinates.season]?[coordinates.episode])
    }

    /// `loads` says a `loadEpisodes` call for the season follows.
    func choose(season: Int, loads: Bool) {
        guard season != self.season else { return }
        chosenSeason = season
        if loads, !isCatalog, episodesBySeason[season] == nil { pendingSeasons.insert(season) }
        railFocus = nil
    }

    // MARK: Play

    /// Saved progress for what Play starts, in seconds.
    var resumeSeconds: Double? {
        if isSeries {
            guard let episode = playEpisode, episode.userData.positionSeconds > 0 else { return nil }
            return episode.userData.positionSeconds
        }
        let seconds = details?.userData.positionSeconds ?? 0
        return seconds > 0 ? seconds : nil
    }

    /// The movie or episode Play starts.
    var playTarget: MediaItem? {
        isSeries ? playEpisode?.item : (details?.item ?? summary)
    }

    /// How far into what Play starts, and the time left, once started.
    var resumeProgress: (fraction: Double, left: TimeLeftLabel)? {
        let position = resumeSeconds ?? 0
        let duration = isSeries ? playEpisode?.durationSeconds ?? 0 : details?.durationSeconds ?? 0
        guard position > 0, duration > position else { return nil }
        return (position / duration, TimeLeftLabel(seconds: duration - position))
    }

    // MARK: Watched

    // parity: title.mark-watched
    /// True when the server marks the whole title played. A change shows at
    /// once and stays until the server's copy reloads.
    var isWatched: Bool { watchedOverride ?? details?.userData.isPlayed ?? false }
    /// A library title with its details loaded can be marked watched.
    var canMarkWatched: Bool { (!isCatalog || nuvio) && details != nil }
    private var watchedOverride: Bool?

    /// Marks the movie or series played or unplayed on the server, then
    /// reloads the page so progress, episodes and Play follow.
    func setWatched(_ watched: Bool, service: JellyfinService, metadata: MetadataClient) async throws {
        watchedOverride = watched
        do {
            try await service.setPlayed(watched, itemID: summary.id)
        } catch {
            watchedOverride = nil
            throw error
        }
        await load(service: service, metadata: metadata, warmOnly: true)
        watchedOverride = nil
    }

    /// Nuvio mode: marks the movie, or every episode that is out.
    func setWatchedInNuvio(_ watched: Bool) {
        guard let title = shownCatalog else { return }
        let episodes: [CatalogEpisode?] = isSeries ? NuvioCatalog.released(title) : [nil]
        NuvioStore.shared.setWatched(watched, episodes.compactMap { NuvioCatalog.title(for: NuvioCatalog.item(title, $0), tmdbID: title.tmdbID) })
        refreshNuvio()
    }

    /// Draws Nuvio's marks and positions again.
    func refreshNuvio() {
        guard nuvio, let title = shownCatalog else { return }
        let rating = details?.rottenTomatoesRating
        apply(title)
        details?.rottenTomatoesRating = rating
        liked = NuvioStore.shared.isSaved(contentID: title.id, isMovie: !isSeries)
    }

    // MARK: Likes

    func toggleLike() {
        liked.toggle()
        if nuvio {
            if let title = shownCatalog ?? catalog?.title { NuvioStore.shared.setSaved(liked, NuvioCatalog.saved(title)) }
            return
        }
        LocalLikes.set(liked, kind: summary.kind, id: summary.id)
    }

    // MARK: Loading

    /// True when this library title's page is already in memory for the
    /// current metadata source, so it draws whole on its first frame.
    static func isSaved(id: String, revision: Int) -> Bool {
        LibraryTitleMemory.saved[id]?.revision == revision
    }

    /// The loaded details, for prefetching the page's art.
    var loadedDetails: TitleDetails? { details }

    /// Loads what the page shows first (the details, seasons and episodes)
    /// and keeps it in memory, without the ratings, related titles and
    /// season facts that load after.
    func warm(service: JellyfinService, metadata: MetadataClient) async {
        await load(service: service, metadata: metadata, warmOnly: true)
    }

    func load(service: JellyfinService, metadata: MetadataClient, warmOnly: Bool = false) async {
        if loadedRevision != metadata.titleRevision {
            if loadedRevision != nil {
                details = nil
                loadFailed = false
                seasonFacts = [:]
            }
            loadedRevision = metadata.titleRevision
        }
        usesLibraryMetadata = metadata.usesLibraryMetadata || BunoServerCopy.shared.ownsPage(summary.id)
        let scope = StartupCache.Scope(session: service.session)
        let revision = metadata.titleRevision
        if details == nil,
           let saved = await StartupCache.shared.libraryTitle(id: summary.id, scope: scope, titleRevision: revision),
           details == nil, !Task.isCancelled {
            restore(saved)
        }
        async let library: Void = loadLibrary(service: service, metadata: usesLibraryMetadata ? nil : metadata)
        async let seriesData: Void = isSeries ? loadSeries(service: service) : ()
        _ = await (library, seriesData)
        guard details != nil else { return }
        save(scope: scope, revision: revision)
        if warmOnly { return }
        // A Rotten Tomatoes score adds a badge. It never replaces the
        // server's details, so it can load after them.
        async let rating: Void = usesLibraryMetadata ? loadRating(metadata: metadata) : ()
        // parity: title.recommendations
        async let similar: Void = loadRelated(service: service)
        async let collected: Void = loadCollection(metadata: metadata)
        _ = await (rating, similar, collected)
        save(scope: scope, revision: revision)
        if isSeries, let tmdbID {
            await loadSeasonFacts(metadata: metadata, tmdbID: tmdbID, season: season)
        }
    }

    private func restore(_ snapshot: LibraryTitleSnapshot) {
        details = snapshot.details
        seasons = snapshot.seasons
        episodesBySeason = snapshot.episodesBySeason
        resume = snapshot.resume
    }

    /// Saves the loaded page for the next visit, after a load that reached
    /// the server.
    private func save(scope: StartupCache.Scope, revision: Int) {
        guard !isCatalog, let details, !Task.isCancelled else { return }
        let snapshot = LibraryTitleSnapshot(details: details, seasons: seasons, episodesBySeason: episodesBySeason,
                                            resume: resume)
        LibraryTitleMemory.store(snapshot, id: summary.id, revision: revision)
        let id = summary.id
        Task { try? await StartupCache.shared.saveLibraryTitle(snapshot, id: id, scope: scope, titleRevision: revision) }
    }

    /// One publish per source: the server's details alone (Jellyfin), or
    /// with the provider's title, Rotten Tomatoes score and cast already
    /// merged (Cinemeta or TMDB).
    private func loadLibrary(service: JellyfinService, metadata: MetadataClient?) async {
        do {
            var loaded = try await service.loadTitleDetails(id: summary.id, metadata: metadata)
            // A reload whose provider request failed keeps the provider copy
            // already on screen instead of falling back to the server's.
            if metadata != nil, loaded.metadata == nil, details?.metadata != nil { return }
            loaded.rottenTomatoesRating = loaded.rottenTomatoesRating ?? details?.rottenTomatoesRating
            details = loaded
            loadFailed = false
        } catch {
            if details == nil && !Task.isCancelled { loadFailed = true }
        }
    }

    private func loadRating(metadata: MetadataClient) async {
        guard let imdbID = details?.imdbID else { return }
        let kind: CatalogKind = isSeries ? .series : .movie
        guard let rating = try? await metadata.rottenTomatoesRating(kind: kind, imdbID: imdbID), !Task.isCancelled else { return }
        details?.rottenTomatoesRating = rating
    }

    private func loadRelated(service: JellyfinService) async {
        related = (try? await service.loadRelatedItems(id: summary.id)) ?? []
    }

    /// A library movie's collection, looked up by its TMDB ID or, without
    /// one, its IMDb ID. The server knows no collections across libraries,
    /// so TMDB lists them, as on the web app.
    private func loadCollection(metadata: MetadataClient) async {
        guard !isSeries else { return }
        let imdbID = (details?.imdbID ?? details?.metadata?.id).flatMap { $0.hasPrefix("tt") ? $0 : nil }
        guard tmdbID != nil || imdbID != nil else { return }
        var key = CatalogTitle(id: imdbID ?? "tmdb:\(tmdbID ?? 0)", kind: .movie, name: summary.name)
        key.tmdbID = tmdbID
        let found = try? await metadata.movieCollection(for: key)
        guard !Task.isCancelled else { return }
        collection = found
    }

    private func loadSeries(service: JellyfinService) async {
        async let seasonList = try? service.loadSeasons(seriesID: summary.id)
        async let nextUp = try? service.loadNextUpEpisode(seriesID: summary.id)
        let (loadedSeasons, loadedResume) = await (seasonList, nextUp)
        // A failed request keeps the saved seasons and resume episode.
        if let loadedSeasons { seasons = loadedSeasons }
        if let loadedResume { resume = loadedResume }
        await loadEpisodes(service: service, season: season, refresh: true)
        // Play's season can differ from the one on screen, for example after
        // the last episode of a season, when Next Up moves to the next one.
        if playSeason != season { await loadEpisodes(service: service, season: playSeason, refresh: true) }
    }

    /// Loads a season's episodes once. Switching back to a season reuses them.
    /// `refresh` reloads saved episodes, for their watched state.
    func loadEpisodes(service: JellyfinService, season: Int, refresh: Bool = false) async {
        pendingSeasons.remove(season)
        guard !isCatalog, refresh || episodesBySeason[season] == nil, !loadingSeasons.contains(season) else { return }
        loadingSeasons.insert(season)
        defer { loadingSeasons.remove(season) }
        if let episodes = try? await service.loadEpisodes(seriesID: summary.id, season: season) {
            episodesBySeason[season] = episodes
        }
    }

    func loadSeasonFacts(metadata: MetadataClient, tmdbID: Int, season: Int) async {
        // TMDB episode facts apply to provider episodes. Library episodes
        // keep the server's.
        guard isCatalog || !usesLibraryMetadata else { return }
        guard seasonFacts[season] == nil, let facts = try? await metadata.seasonFacts(tmdbID: tmdbID, season: season) else { return }
        seasonFacts[season] = facts
    }

    var tmdbID: Int? { details?.metadata?.tmdbID ?? details?.tmdbID }

    /// The title's IMDb identity, for its plain light-mode logo.
    var plainLogoTitle: PlainLogoTitle? {
        if let catalog {
            return PlainLogoTitle(kind: catalog.title.kind, imdbID: catalog.title.id, tmdbID: catalog.title.tmdbID ?? tmdbID)
        }
        return PlainLogoTitle(kind: isSeries ? .series : .movie, imdbID: details?.imdbID ?? details?.metadata?.id, tmdbID: tmdbID)
    }

    // MARK: Catalog

    /// Fills a catalog page: the cached title first, then the provider's,
    /// its Rotten Tomatoes score, a show's full cast, related titles and the
    /// shown season's TMDB facts.
    func loadCatalog(metadata: MetadataClient) async {
        guard let entry = catalog else { return }
        let kind = entry.title.kind
        let imdbID = entry.title.id
        var summary = entry.title
        if let catalogRevision, catalogRevision != metadata.titleRevision {
            summary.poster = nil
            summary.backdrop = nil
            summary.textlessBackdrop = nil
            summary.logo = nil
        }
        catalogRevision = catalogRevision ?? metadata.titleRevision
        loadingCatalog = details?.overview?.isEmpty != false
        defer { loadingCatalog = false }
        if let cached = await metadata.cachedTitle(kind: kind, imdbID: imdbID) {
            apply(CatalogTitle.merge(summary, cached) ?? summary)
            loadingCatalog = false
        }
        // tasks, not `async let`: leaving early with one still running can bring the app down.
        let fresh = Task { await freshCatalog(kind: kind, id: imdbID, metadata: metadata) }
        let rating = Task { try? await metadata.rottenTomatoesRating(kind: kind, imdbID: imdbID) }
        guard let found = await fresh.value, var title = CatalogTitle.merge(summary, found), !Task.isCancelled else { return }
        if isSeries, let tmdbID = title.tmdbID,
           let aggregate = try? await metadata.seriesCast(tmdbID: tmdbID), !aggregate.isEmpty {
            let regular = title.people ?? []
            title.people = TitlePerson.mergeCast(aggregate: aggregate, regular: regular.filter { $0.credit == "Actor" },
                                                 names: title.castNames ?? []) + regular.filter { $0.credit != "Actor" }
        }
        apply(title)
        details?.rottenTomatoesRating = await rating.value
        loadingCatalog = false
        let loaded = title
        async let similar = try? metadata.related(to: loaded)
        async let collected: MovieCollection? = isSeries ? nil : try? metadata.movieCollection(for: loaded)
        if isSeries, let tmdbID = loaded.tmdbID {
            await loadSeasonFacts(metadata: metadata, tmdbID: tmdbID, season: season)
        }
        relatedCatalog = (await similar ?? []).map { CatalogEntry(title: $0) }
        collection = await collected
    }

    /// Nuvio's titles can have IDs only an addon knows.
    private func freshCatalog(kind: CatalogKind, id: String, metadata: MetadataClient) async -> CatalogTitle? {
        if nuvio { return await NuvioCatalog.title(id, isMovie: kind == .movie, metadata: metadata, fresh: true) }
        return try? await metadata.title(kind: kind, imdbID: id)
    }

    private func apply(_ title: CatalogTitle) {
        shownCatalog = title
        if nuvio {
            var state = isSeries ? (userData: LibraryUserData.none, duration: 0) : NuvioCatalog.state(title.id, nil)
            if isSeries {
                let released = NuvioCatalog.released(title)
                let watched = !released.isEmpty && released.allSatisfy { NuvioCatalog.state(title.id, $0.coordinates).userData.isPlayed }
                state.userData = LibraryUserData(positionSeconds: 0, durationSeconds: 0, isPlayed: watched)
            }
            details = TitleDetails(catalog: title, item: title.mediaSummary, userData: state.userData, durationSeconds: state.duration)
        } else {
            details = TitleDetails(catalog: title, item: title.mediaSummary)
        }
        guard isSeries else { return }
        let grouped = nuvio ? SeriesEpisode.catalogSeasons(title) { NuvioCatalog.state(title.id, $0) } : SeriesEpisode.catalogSeasons(title)
        if nuvio, let current = NuvioCatalog.currentEpisode(title)?.coordinates {
            resume = grouped[current.season]?.first { $0.coordinates == current }
        }
        episodesBySeason = grouped
        let listed = (title.seasons ?? []).filter { grouped[$0.number]?.isEmpty == false }
        seasons = listed.isEmpty ? (title.seasons ?? []) : listed
    }
}

/// Library title pages loaded in this launch, by item ID, so a page opened
/// again draws its details on the first frame. The 48 most recent stay.
@MainActor
private enum LibraryTitleMemory {
    static private(set) var saved: [String: (revision: Int, snapshot: LibraryTitleSnapshot)] = [:]
    private static var order: [String] = []

    static func store(_ snapshot: LibraryTitleSnapshot, id: String, revision: Int) {
        saved[id] = (revision, snapshot)
        order.removeAll { $0 == id }
        order.append(id)
        while order.count > 48 { saved[order.removeFirst()] = nil }
    }
}
