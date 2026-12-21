import Foundation

/// A title page for a title known only from the public catalog: signed
/// out, or signed in to a library that does not have it. Mobile draws the
/// same page from Cinemeta or TMDB in both cases, so the catalog title
/// fills the library shapes the page already reads.
extension TitleDetails {
    public init(catalog: CatalogTitle, item: MediaItem) {
        self.item = item
        imdbID = catalog.id.isIMDbID ? catalog.id : nil
        tmdbID = catalog.tmdbID
        releaseDate = nil
        endDate = nil
        status = nil
        durationSeconds = 0
        criticRating = nil
        taglines = []
        studios = []
        people = []
        chapters = []
        userData = LibraryUserData(nil)
        isPlayable = false
        metadata = catalog
        rottenTomatoesRating = nil
    }
}

extension SeriesEpisode {
    /// A catalog episode. It has no library image or progress; the card
    /// reads its still, facts and date from the catalog entry.
    public init(catalog episode: CatalogEpisode, seriesID: String, seriesName: String) {
        item = MediaItem(id: episode.id, kind: .episode, name: episode.name, overview: episode.overview,
                         seriesID: seriesID, seriesName: seriesName,
                         seasonNumber: episode.coordinates.season, episodeNumber: episode.coordinates.episode)
        coordinates = episode.coordinates
        lastEpisodeNumber = episode.coordinates.episode
        image = nil
        releaseDate = nil
        userData = LibraryUserData(nil)
        durationSeconds = 0
        isPlayable = false
    }

    /// A show's catalog episodes by season, in episode order.
    public static func catalogSeasons(_ title: CatalogTitle) -> [Int: [SeriesEpisode]] {
        let episodes = (title.episodes ?? [])
            .sorted { $0.coordinates < $1.coordinates }
            .map { SeriesEpisode(catalog: $0, seriesID: title.id, seriesName: title.name) }
        return Dictionary(grouping: unique(episodes, by: \.coordinates), by: \.coordinates.season)
    }
}
