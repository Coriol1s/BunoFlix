import Foundation

/// The episode selection for a bulk download. Filtering is independent of
/// file resolution: each selected episode still needs an authorized plan.
public enum EpisodeDownloadScope: Hashable, Sendable {
    /// A number of episodes in order, starting with `from`. Specials are
    /// included only when `from` is a special.
    case upcoming(from: EpisodeCoordinates, count: Int)
    case season(Int)
    case unwatched
    case all

    public var seasonNumber: Int? {
        if case .season(let number) = self { return number }
        return nil
    }

    public func select(from episodes: [SeriesEpisode], excluding existingItemIDs: Set<String> = []) -> [SeriesEpisode] {
        var unique = Set<String>()
        var selected = episodes.sorted { $0.coordinates < $1.coordinates }.filter { episode in
            guard episode.isPlayable, unique.insert(episode.id).inserted else { return false }
            switch self {
            case .upcoming(let start, _):
                return episode.coordinates >= start && (start.season == 0) == (episode.coordinates.season == 0)
            case .season(let number): return episode.coordinates.season == number
            case .unwatched: return !episode.userData.isPlayed
            case .all: return true
            }
        }
        // The window is fixed first, so episodes already in Downloads count
        // toward "next 3" instead of pulling in later ones.
        if case .upcoming(_, let count) = self { selected = Array(selected.prefix(max(0, count))) }
        return selected.filter { !existingItemIDs.contains($0.id) }
    }
}
