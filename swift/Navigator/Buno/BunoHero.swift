import Foundation
import NavigatorKit

/// BunoFlix: the Home hero's titles, from Moonfin 3.2's media bar options.
/// Picks from every library title Home has loaded, not only the newest six:
/// sorted as Settings asks, series you're following first, watched titles
/// left out.
enum BunoHero {
    enum Key {
        static let source = "bunoflix.hero.source"
        static let followed = "bunoflix.hero.followed"
        static let skipWatched = "bunoflix.hero.skipWatched"
    }

    enum Source: String, CaseIterable {
        case recent, rated, newest, random
        var title: String {
            switch self {
            case .recent: "Recently added"
            case .rated: "Highest rated"
            case .newest: "Newest releases"
            case .random: "Shuffle"
            }
        }
    }

    /// Shuffled once per launch, so the hero doesn't reshuffle on every refresh.
    private nonisolated(unsafe) static var shuffleSeed: [String: Int] = [:]

    static func pick(_ content: LibraryHomeContent) -> [CatalogEntry] {
        let defaults = UserDefaults.standard
        let source = Source(rawValue: defaults.string(forKey: Key.source) ?? "") ?? .recent
        let followed = defaults.object(forKey: Key.followed) == nil ? true : defaults.bool(forKey: Key.followed)
        let skipWatched = defaults.object(forKey: Key.skipWatched) == nil ? true : defaults.bool(forKey: Key.skipWatched)
        // the default keeps Navigator's own pick unless a filter needs a wider pool.
        if source == .recent, !followed, !skipWatched { return content.featured }

        var seen = Set<String>()
        var pool: [CatalogEntry] = []
        let library = content.sections.filter { $0.id.hasPrefix("jellyfin:") || $0.id.hasPrefix("library:") }
        for entry in content.featured + library.flatMap(\.items)
        where entry.libraryItemID != nil && entry.title.backdrop != nil && seen.insert(entry.id).inserted {
            pool.append(entry)
        }
        if skipWatched {
            let unwatched = pool.filter { $0.title.played != true }
            if !unwatched.isEmpty { pool = unwatched }
        }
        switch source {
        case .recent: break
        case .rated:
            pool.sort { ($0.title.communityScore ?? $0.title.imdbRating ?? 0) > ($1.title.communityScore ?? $1.title.imdbRating ?? 0) }
        case .newest:
            pool.sort { ($0.title.releaseDate ?? "\($0.title.year ?? 0)") > ($1.title.releaseDate ?? "\($1.title.year ?? 0)") }
        case .random:
            for entry in pool where shuffleSeed[entry.id] == nil { shuffleSeed[entry.id] = Int.random(in: 0..<1_000_000) }
            pool.sort { (shuffleSeed[$0.id] ?? 0) < (shuffleSeed[$1.id] ?? 0) }
        }
        if followed {
            // shows with an episode in progress or up next come first.
            let following = Set(content.continueWatching.compactMap(\.playableItem.seriesID))
            func isFollowed(_ entry: CatalogEntry) -> Bool {
                guard let id = entry.libraryItemID else { return false }
                return following.contains(id)
            }
            pool = pool.filter(isFollowed) + pool.filter { !isFollowed($0) }
        }
        let picked = Array(pool.prefix(HomeLayout.heroLimit))
        return picked.isEmpty ? content.featured : picked
    }
}
