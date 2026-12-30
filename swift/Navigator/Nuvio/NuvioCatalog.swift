import Foundation
import NavigatorKit
import NuvioKit

/// What the player opens in place of a library file: a title, and the
/// source picked for it.
struct NuvioPlayback: Hashable {
    var title: NuvioTitle
    /// Nil finds the best one.
    var stream: AddonStream?
    /// The next best, for when the first doesn't play.
    var others: [AddonStream] = []
    /// Where to start when Nuvio has no position of its own.
    var startSeconds: Double?
}

/// Turns Nuvio's data into the titles, episodes and rows the app draws.
@MainActor
enum NuvioCatalog {
    private static var store: NuvioStore { .shared }
    private static var titles: [String: CatalogTitle] = [:]
    private static let hiddenKey = "bunoflix.nuvio.hiddenNextUp"

    static func install() {
        HomeStore.nuvioSource = { try await home(metadata: $0) }
        HomeStore.nuvioRemove = { remove($0) }
        HomeStore.nuvioProfile = { profileKey }
    }

    static var profileKey: String {
        guard let profile = store.profile else { return "local" }
        return "\(store.server.url)#\(profile.index)"
    }

    /// Jellyfin's IDs are 32 hexadecimal digits; IMDb's and addons' aren't.
    static func isLibraryID(_ id: String) -> Bool {
        let digits = id.filter { $0 != "-" }
        return digits.count == 32 && digits.allSatisfy(\.isHexDigit)
    }

    // MARK: Titles

    /// A title's details, from the metadata source for an IMDb ID, else from
    /// an addon. `fresh` looks for new episodes.
    static func title(_ id: String, isMovie: Bool, metadata: MetadataClient, fresh: Bool = false) async -> CatalogTitle? {
        let key = "\(isMovie)|\(id)", kind: CatalogKind = isMovie ? .movie : .series
        if !fresh {
            if let known = titles[key] { return known }
            if let saved = await metadata.cachedTitle(kind: kind, imdbID: id), isMovie || saved.episodes?.isEmpty == false { return saved }
        }
        var found: CatalogTitle?
        if AddonTitles.isIMDb(id) { found = try? await metadata.title(kind: kind, imdbID: id) }
        if found == nil || (!isMovie && found?.episodes?.isEmpty != false), !Task.isCancelled,
           let meta = await store.meta(contentID: id, isMovie: isMovie), let own = AddonTitles.meta(meta.data) {
            found = CatalogTitle.merge(own, found)
            if found?.episodes?.isEmpty != false { found?.episodes = own.episodes }
        }
        if let found {
            if titles.count > 300 { titles.removeAll() }
            titles[key] = found
        }
        return found ?? titles[key]
    }

    /// Plugins look titles up by TMDB number.
    static func tmdbID(_ id: String, isMovie: Bool, metadata: MetadataClient) async -> Int? {
        if let found = await metadata.tmdbID(for: CatalogTitle(id: id, kind: isMovie ? .movie : .series, name: "")) { return found }
        let known = BunoTaste.shared.xmap["imdb:\(id)"]?.split(separator: ":").last.flatMap { Int($0) }
        if let known { return known }
        guard AddonTitles.isIMDb(id), BunoConfig.shared.hasTmdb else { return nil }
        let found = await BunoRanker.shared.tmdb("/find/\(id)", ["external_source": "imdb_id"])
        return (found?[arr: isMovie ? "movie_results" : "tv_results"].first as? JSONObject)?.int("id")
    }

    // MARK: Episodes

    /// Regular episodes that are out, in order; specials when that's all there is.
    static func released(_ title: CatalogTitle, now: Date = .now) -> [CatalogEpisode] {
        let today = now.formatted(.iso8601.year().month().day())
        let out = (title.episodes ?? []).filter { episode in episode.releaseDate.map { String($0.prefix(10)) <= today } ?? true }
        let regular = out.filter { $0.coordinates.season > 0 }
        return regular.isEmpty ? out : regular
    }

    /// The episode Play means: the one left halfway, the one after the last
    /// one finished, or the first.
    static func currentEpisode(_ title: CatalogTitle) -> CatalogEpisode? {
        let episodes = released(title)
        guard let last = store.history(of: title.id), let season = last.season, let number = last.episode,
              let at = EpisodeCoordinates(season: season, episode: number) else { return episodes.first }
        let here = (title.episodes ?? []).first { $0.coordinates == at }
        guard last.finished else { return here ?? episodes.first }
        return episodes.first { $0.coordinates > at } ?? here ?? episodes.first
    }

    static func state(_ contentID: String, _ at: EpisodeCoordinates?) -> (userData: LibraryUserData, duration: Double) {
        let progress = store.progress(contentID: contentID, season: at?.season, episode: at?.episode)
        let duration = Double(progress?.duration ?? 0) / 1000
        let watched = store.isWatched(contentID: contentID, season: at?.season, episode: at?.episode)
        // begun again after it was watched: the new position counts.
        let position = progress.map { $0.isFinished ? 0 : Double($0.position) / 1000 } ?? 0
        return (LibraryUserData(positionSeconds: position, durationSeconds: duration, isPlayed: watched && position < 30), duration)
    }

    // MARK: Playing

    /// The movie or episode an item is, as addons name it. Nil for a show.
    static func title(for item: MediaItem, tmdbID: Int? = nil) -> NuvioTitle? {
        switch item.kind {
        case .movie: NuvioTitle(contentID: item.id, isMovie: true, name: item.name, tmdbID: tmdbID)
        case .episode:
            NuvioTitle(contentID: item.seriesID ?? item.id, isMovie: false, name: item.seriesName ?? item.name, videoID: item.id,
                       season: item.seasonNumber, episode: item.episodeNumber, tmdbID: tmdbID)
        case .series: nil
        }
    }

    static func item(_ title: CatalogTitle, _ episode: CatalogEpisode?) -> MediaItem {
        episode.map { SeriesEpisode(catalog: $0, seriesID: title.id, seriesName: title.name).item } ?? title.mediaSummary
    }

    /// What Play starts for a movie, a show or an episode.
    static func playTarget(_ item: MediaItem, metadata: MetadataClient) async -> MediaItem? {
        guard item.kind == .series else { return item }
        guard let title = await title(item.id, isMovie: false, metadata: metadata), let episode = currentEpisode(title) else { return nil }
        return self.item(title, episode)
    }

    static func next(after title: NuvioTitle, metadata: MetadataClient) async -> (title: NuvioTitle, item: MediaItem, still: URL?)? {
        guard !title.isMovie, let season = title.season, let number = title.episode,
              let at = EpisodeCoordinates(season: season, episode: number),
              let show = await self.title(title.contentID, isMovie: false, metadata: metadata),
              let episode = released(show).first(where: { $0.coordinates > at }) else { return nil }
        let item = item(show, episode)
        guard let next = self.title(for: item, tmdbID: title.tmdbID ?? show.tmdbID) else { return nil }
        return (next, item, episode.thumbnail ?? show.backdrop)
    }

    // MARK: Home

    /// The addons' rows, or public ones while there are no addons.
    static func home(metadata: MetadataClient) async throws -> LibraryHomeContent {
        let watching = Task { await continueWatching(metadata: metadata) }
        // the first manifests may still be on their way after signing in.
        if store.addons.contains(where: { $0.manifest == nil && $0.problem == nil }) { await store.refreshAddons() }
        let ranks = store.ranksCatalogs
        let sections = await store.catalogRows().compactMap { row -> CatalogSection? in
            var titles = AddonTitles.catalog(row.metas.data)
            if ranks { titles = BunoRanker.shared.ranked(titles) }
            return titles.isEmpty ? nil : CatalogSection(id: row.id, name: row.name, items: titles.prefix(60).map { CatalogEntry(title: $0) })
        }
        var content = LibraryHomeContent(featured: featured(sections), sections: sections)
        if content.featured.isEmpty {
            do {
                let open = try await metadata.loadPublicHome()
                content.featured = open.featured
                if sections.isEmpty { content.sections = open.sections }
            } catch where !sections.isEmpty {}
        }
        content.continueWatching = await watching.value
        return content
    }

    /// Titles with wide art, a few from each of the first rows.
    private static func featured(_ sections: [CatalogSection]) -> [CatalogEntry] {
        var picked: [CatalogEntry] = [], seen = Set<String>()
        for place in 0..<8 {
            for section in sections.prefix(4) where picked.count < 6 && section.items.indices.contains(place) {
                let entry = section.items[place]
                if entry.title.backdrop != nil, seen.insert(entry.id).inserted { picked.append(entry) }
            }
        }
        return picked
    }

    /// What was left halfway, and the next episode of shows being watched.
    static func continueWatching(metadata: MetadataClient) async -> [ContinueWatchingEntry] {
        let hidden = UserDefaults.standard.dictionary(forKey: hiddenKey) as? [String: Double] ?? [:]
        let recent = store.history.filter { item in
            guard item.last.timeIntervalSince1970 > hidden[item.contentID] ?? 0 else { return false }
            if !item.finished { return item.fraction > 0.01 }
            return !item.isMovie && item.season != nil && item.last.timeIntervalSinceNow > -120 * 86_400
        }.prefix(24)
        let jobs = recent.map { item in (item, Task { await entry(item, metadata: metadata) }) }
        var out: [ContinueWatchingEntry] = []
        for (_, job) in jobs { if let entry = await job.value { out.append(entry) } }
        return out
    }

    private static func entry(_ last: NuvioHistory, metadata: MetadataClient) async -> ContinueWatchingEntry? {
        // a finished episode may be the newest one known, so look for more.
        guard let title = await title(last.contentID, isMovie: last.isMovie, metadata: metadata, fresh: last.finished) else { return nil }
        var card = title
        card.episodes = nil; card.seasons = nil; card.people = nil
        let entry = CatalogEntry(title: card)
        if last.isMovie {
            let known = state(last.contentID, nil)
            return ContinueWatchingEntry(entry: entry, playableItem: item(title, nil), coordinates: nil, state: .resume,
                                         positionSeconds: known.userData.positionSeconds, durationSeconds: known.duration)
        }
        guard let season = last.season, let number = last.episode, let at = EpisodeCoordinates(season: season, episode: number) else { return nil }
        guard last.finished else {
            guard let episode = title.episodes?.first(where: { $0.coordinates == at }) else { return nil }
            let known = state(last.contentID, at)
            return ContinueWatchingEntry(entry: entry, playableItem: item(title, episode), coordinates: at, state: .resume,
                                         positionSeconds: known.userData.positionSeconds, durationSeconds: known.duration)
        }
        guard let episode = released(title).first(where: { $0.coordinates > at }),
              !store.isWatched(contentID: last.contentID, season: episode.coordinates.season, episode: episode.coordinates.episode) else { return nil }
        return ContinueWatchingEntry(entry: entry, playableItem: item(title, episode), coordinates: episode.coordinates, state: .nextUp,
                                     positionSeconds: 0, durationSeconds: 0)
    }

    private static func remove(_ entry: ContinueWatchingEntry) {
        let id = entry.entry.title.id
        var hidden = UserDefaults.standard.dictionary(forKey: hiddenKey) as? [String: Double] ?? [:]
        hidden[id] = Date.now.timeIntervalSince1970
        UserDefaults.standard.set(hidden, forKey: hiddenKey)
        store.removeFromContinue(contentID: id)
    }

    // MARK: Library

    static func saved(_ title: CatalogTitle) -> NuvioSaved {
        NuvioSaved(contentID: title.id, type: title.kind.rawValue, name: title.name, poster: title.poster?.absoluteString,
                   background: title.backdrop?.absoluteString, logo: title.logo?.absoluteString,
                   releaseInfo: title.releaseInfo ?? title.year.map(String.init), addedAt: 0)
    }

    static func title(_ saved: NuvioSaved) -> CatalogTitle {
        var title = CatalogTitle(id: saved.contentID, kind: saved.type == "movie" ? .movie : .series, name: saved.name)
        title.poster = saved.poster.flatMap { URL(string: $0) }
        title.backdrop = saved.background.flatMap { URL(string: $0) }
        title.logo = saved.logo.flatMap { URL(string: $0) }
        title.releaseInfo = saved.releaseInfo
        title.year = saved.releaseInfo.flatMap { Int($0.prefix(4)) }
        return title
    }
}
