import Foundation

/// A title page for a title known only from the public catalog: signed
/// out, or signed in to a library that does not have it. Mobile draws the
/// same page from Cinemeta or TMDB in both cases, so the catalog title
/// fills the library shapes the page already reads.
extension TitleDetails {
    /// `userData` and `durationSeconds` carry what Nuvio mode knows about
    /// where the title was left.
    public init(catalog: CatalogTitle, item: MediaItem, userData: LibraryUserData = .none, durationSeconds: Double = 0) {
        self.item = item
        imdbID = catalog.id.isIMDbID ? catalog.id : nil
        tmdbID = catalog.tmdbID
        releaseDate = nil
        endDate = nil
        status = nil
        self.durationSeconds = durationSeconds
        criticRating = nil
        taglines = []
        studios = []
        people = []
        chapters = []
        self.userData = userData
        isPlayable = false
        metadata = catalog
        rottenTomatoesRating = nil
    }
}

extension SeriesEpisode {
    /// A catalog episode. It has no library image or progress; the card
    /// reads its still, facts and date from the catalog entry.
    public init(catalog episode: CatalogEpisode, seriesID: String, seriesName: String,
                userData: LibraryUserData = .none, durationSeconds: Double = 0) {
        item = MediaItem(id: episode.id, kind: .episode, name: episode.name, overview: episode.overview,
                         seriesID: seriesID, seriesName: seriesName,
                         seasonNumber: episode.coordinates.season, episodeNumber: episode.coordinates.episode)
        coordinates = episode.coordinates
        lastEpisodeNumber = episode.coordinates.episode
        image = nil
        releaseDate = nil
        self.userData = userData
        self.durationSeconds = durationSeconds
        isPlayable = false
    }

    /// A show's catalog episodes by season, in episode order.
    /// `state` answers with an episode's progress and length in seconds.
    public static func catalogSeasons(_ title: CatalogTitle,
                                      state: (EpisodeCoordinates) -> (userData: LibraryUserData, duration: Double)? = { _ in nil }) -> [Int: [SeriesEpisode]] {
        let episodes = (title.episodes ?? [])
            .sorted { $0.coordinates < $1.coordinates }
            .map { episode in
                let known = state(episode.coordinates)
                return SeriesEpisode(catalog: episode, seriesID: title.id, seriesName: title.name,
                                     userData: known?.userData ?? .none, durationSeconds: known?.duration ?? 0)
            }
        return Dictionary(grouping: unique(episodes, by: \.coordinates), by: \.coordinates.season)
    }
}
