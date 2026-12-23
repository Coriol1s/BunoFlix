import Foundation

/// Every place the app can navigate to. Stack pages push inside the current
/// tab; `.player` presents full screen over everything. Mirrors the mobile
/// app's routes (`movie/[id]`, `series/[id]`, `series/[id]/[season]/[episode]`,
/// `licenses`, `licenses/[id]`, `player`).
public enum Route: Hashable, Sendable {
    /// A movie title page. The summary draws the first frame; the page loads
    /// the full item by ID.
    case movie(MediaItem)
    /// A show title page with its seasons and episodes.
    case series(MediaItem)
    /// The show page with one episode selected, as the mobile episode route
    /// does. `series` is the show summary.
    case episode(series: MediaItem, season: Int, episode: Int)
    /// A public catalog title that may or may not be in the Jellyfin library.
    case catalogTitle(CatalogEntry)
    /// The open source licenses list.
    case licenses
    /// One license, by its ID in the licenses list.
    case license(id: String)
    /// The editor for one metadata key in Settings, by its credential ID
    /// (`tmdb` or `mdblist`).
    case metadataCredential(id: String)
    /// A downloaded movie or show, drawn from the files on the device. The
    /// ID is the movie's item ID or the show's series ID.
    case downloadedTitle(id: String)
    /// A box set (collection) opened from the Library tab: a grid of its
    /// movies and shows with its own sort and filters. `id` is the box set's
    /// item ID and `name` is the title in the top bar.
    case collection(id: String, name: String)
    /// One Live TV channel group.
    case liveGroup(id: String, name: String)
    /// The Quick Connect form in Settings that approves another device's
    /// code for the signed-in user.
    case authorizeDevice
    /// Settings, pushed on the current tab from the account button.
    case settings
    /// Full-screen playback of a movie or an episode. `mediaSourceID` picks
    /// one version (media source) of a title that has several, as the
    /// stream page does; nil lets the server choose. `artwork` is the
    /// catalog backdrop and logo the opening screen already shows, for an
    /// item that carries no library artwork (the Home hero and rails).
    case player(MediaItem, mediaSourceID: String? = nil, artwork: PlayerArtwork? = nil)

    /// The title page for a library item. An episode opens its show with the
    /// episode selected.
    public static func title(for item: MediaItem, selectEpisode: Bool = true) -> Route {
        switch item.kind {
        case .movie:
            return .movie(item)
        case .series:
            return .series(item)
        case .episode:
            guard let seriesID = item.seriesID else { return .movie(item) }
            let show = MediaItem(
                id: seriesID,
                kind: .series,
                name: item.seriesName ?? item.name,
                backdrop: item.backdrop,
                poster: item.poster,
                logo: item.logo
            )
            guard selectEpisode, let season = item.seasonNumber, let episode = item.episodeNumber else { return .series(show) }
            return .episode(series: show, season: season, episode: episode)
        }
    }

    /// True when the route covers the whole window instead of pushing.
    public var presentsFullScreen: Bool {
        if case .player = self { return true }
        return false
    }

    /// The library item the route shows, when it shows one.
    public var item: MediaItem? {
        switch self {
        case let .movie(item), let .series(item), let .player(item, _, _): item
        case let .episode(series, _, _): series
        case .catalogTitle, .licenses, .license, .metadataCredential, .authorizeDevice, .downloadedTitle, .collection, .liveGroup, .settings: nil
        }
    }
}

/// Catalog artwork for the player's loading screen when the item has no
/// library backdrop or logo.
public struct PlayerArtwork: Hashable, Sendable {
    public var backdrop: URL?
    public var logo: URL?
    /// The title's IMDb and TMDB IDs, when the hero or card knows them, so a
    /// title page can draw the light-mode plain logo from its first frame.
    public var imdbID: String?
    public var tmdbID: Int?

    public init(backdrop: URL?, logo: URL?, imdbID: String? = nil, tmdbID: Int? = nil) {
        self.backdrop = backdrop
        self.logo = logo
        self.imdbID = imdbID
        self.tmdbID = tmdbID
    }
}
