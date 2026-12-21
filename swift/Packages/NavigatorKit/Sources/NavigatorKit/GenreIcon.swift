import Foundation

/// The Lucide icon for a genre chip on the title page.
///
/// Names cover TMDB's movie and TV genres and the common extra genres
/// Jellyfin gets from other providers. Matching ignores case, spaces,
/// hyphens and "&" ("Sci-Fi & Fantasy", "Science Fiction"). A genre with no
/// match gets the clapperboard, so every chip has an icon.
public enum GenreIcon {
    public static func icon(for genre: String) -> Lucide {
        icons[key(genre)] ?? .clapperboard
    }

    static func key(_ genre: String) -> String {
        genre.lowercased().filter { $0.isLetter }
    }

    private static let icons: [String: Lucide] = {
        let groups: [(Lucide, [String])] = [
            (.flame, ["Action", "Action & Adventure"]),
            (.compass, ["Adventure"]),
            (.palette, ["Animation"]),
            (.sparkles, ["Anime"]),
            (.bookUser, ["Biography"]),
            (.toyBrick, ["Children", "Kids"]),
            (.laugh, ["Comedy"]),
            (.fingerprintPattern, ["Crime"]),
            (.camera, ["Documentary"]),
            (.drama, ["Drama"]),
            (.usersRound, ["Family"]),
            (.wandSparkles, ["Fantasy"]),
            (.venetianMask, ["Film Noir"]),
            (.dices, ["Game Show"]),
            (.scrollText, ["History"]),
            (.ghost, ["Horror"]),
            (.tv, ["Mini-Series", "TV Movie"]),
            (.music, ["Music", "Musical"]),
            (.search, ["Mystery"]),
            (.newspaper, ["News"]),
            (.cctv, ["Reality", "Reality TV"]),
            (.rose, ["Romance"]),
            (.rocket, ["Science Fiction", "Sci-Fi", "Sci-Fi & Fantasy"]),
            (.heartCrack, ["Soap"]),
            (.trophy, ["Sport", "Sports"]),
            (.zap, ["Suspense", "Thriller"]),
            (.micVocal, ["Talk", "Talk Show"]),
            (.swords, ["War"]),
            (.landmark, ["War & Politics"]),
            (.cactus, ["Western"]),
        ]
        var icons: [String: Lucide] = [:]
        for (icon, names) in groups {
            for name in names { icons[key(name)] = icon }
        }
        return icons
    }()
}
