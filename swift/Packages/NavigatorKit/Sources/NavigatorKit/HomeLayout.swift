import Foundation

public enum HomeLayout {
    /// The hero holds at most this many titles, as in the mobile app.
    public static let heroLimit = 6

    /// The newest movies and shows take turns in the hero, newest first.
    /// Titles without a backdrop are left out, because the hero is artwork-led.
    public static func featured(movies: [MediaItem], shows: [MediaItem], limit: Int = heroLimit) -> [MediaItem] {
        let movies = movies.filter { $0.backdrop != nil }
        let shows = shows.filter { $0.backdrop != nil }
        var featured: [MediaItem] = []
        var index = 0
        while featured.count < limit, index < movies.count || index < shows.count {
            for item in [movies[safe: index], shows[safe: index]].compactMap({ $0 }) where featured.count < limit {
                featured.append(item)
            }
            index += 1
        }
        return featured
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
