import Foundation

public enum CatalogKind: String, CaseIterable, Codable, Sendable {
    case movie
    case series

    var tmdbPath: String { self == .movie ? "movie" : "tv" }
}

public struct CatalogTitle: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let kind: CatalogKind
    public var name: String
    public var tmdbID: Int?
    public var poster: URL?
    /// A TMDB poster with no language: art without the title printed on it.
    /// Poster cards draw the logo over it.
    public var textlessPoster: URL?
    public var backdrop: URL?
    public var textlessBackdrop: URL?
    public var logo: URL?
    public var overview: String?
    public var year: Int?
    public var releaseInfo: String?
    public var releaseDate: String?
    public var certification: String?
    public var imdbRating: Double?
    public var genres: [String]?
    public var runtimeLabel: String?
    public var castNames: [String]?
    public var people: [TitlePerson]?
    public var networks: [TitleCompany]?
    public var seasons: [SeriesSeason]?
    public var episodes: [CatalogEpisode]?
    /// BunoFlix: the art already came from a full TMDB detail, so cards draw
    /// what they have instead of looking more up.
    public var artworkComplete: Bool?
    /// BunoFlix: the library's watched flag and score, for the hero's choices.
    public var played: Bool?
    public var communityScore: Double?

    public init(id: String, kind: CatalogKind, name: String) {
        self.id = id
        self.kind = kind
        self.name = name
    }

    /// Only what a poster card draws, so a download's manifest stays small.
    public var cardArt: CatalogTitle {
        var title = CatalogTitle(id: id, kind: kind, name: name)
        title.tmdbID = tmdbID
        title.poster = poster
        title.textlessPoster = textlessPoster
        title.textlessBackdrop = textlessBackdrop
        title.logo = logo
        title.genres = genres
        title.year = year
        title.artworkComplete = artworkComplete
        return title
    }

        public var imdbRatingLabel: String? {
        imdbRating.map { $0.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).precision(.fractionLength(1))) }
    }

    public static func merge(_ summary: Self?, _ detail: Self?) -> Self? {
        guard var detail else { return summary }
        guard let summary, summary.id == detail.id, summary.kind == detail.kind else { return detail }
        detail.tmdbID = detail.tmdbID ?? summary.tmdbID
        detail.poster = detail.poster ?? summary.poster
        detail.textlessPoster = detail.textlessPoster ?? summary.textlessPoster
        detail.backdrop = detail.backdrop ?? summary.backdrop
        detail.textlessBackdrop = detail.textlessBackdrop ?? summary.textlessBackdrop
        detail.logo = detail.logo ?? summary.logo
        detail.overview = detail.overview ?? summary.overview
        detail.year = detail.year ?? summary.year
        detail.releaseInfo = detail.releaseInfo ?? summary.releaseInfo
        detail.releaseDate = detail.releaseDate ?? summary.releaseDate
        detail.certification = detail.certification ?? summary.certification
        detail.imdbRating = validRating(detail.imdbRating) ?? validRating(summary.imdbRating)
        detail.genres = detail.genres ?? summary.genres
        detail.runtimeLabel = detail.runtimeLabel ?? summary.runtimeLabel
        detail.castNames = detail.castNames ?? summary.castNames
        detail.people = detail.people ?? summary.people
        detail.networks = detail.networks ?? summary.networks
        detail.seasons = detail.seasons ?? summary.seasons
        detail.episodes = detail.episodes ?? summary.episodes
        return detail
    }
}

public struct CatalogEpisode: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let coordinates: EpisodeCoordinates
    public let name: String
    public let overview: String?
    public let thumbnail: URL?
    public let releaseDate: String?
    public let runtimeLabel: String?
    public let imdbRating: Double?
    public let rating: Double?
    public let ratingSource: RatingSource?

    public enum RatingSource: String, Codable, Sendable {
        case cinemeta = "Cinemeta"
        case tmdb = "TMDB"
    }

    public func applying(_ facts: EpisodeMetadata?) -> Self {
        guard let facts else { return self }
        return Self(id: id, coordinates: coordinates, name: name, overview: overview, thumbnail: thumbnail,
                    releaseDate: releaseDate, runtimeLabel: facts.runtimeLabel ?? runtimeLabel, imdbRating: imdbRating,
                    rating: facts.rating ?? rating, ratingSource: facts.rating == nil ? ratingSource : .tmdb)
    }
}

public struct CatalogEntry: Identifiable, Hashable, Codable, Sendable {
    public var title: CatalogTitle
    public var libraryItemID: String?
    public var id: String { "\(title.kind.rawValue):\(title.id)" }

    public init(title: CatalogTitle, libraryItemID: String? = nil) {
        self.title = title
        self.libraryItemID = libraryItemID
    }
}

public struct CatalogSection: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public var items: [CatalogEntry]

    public init(id: String, name: String, items: [CatalogEntry]) {
        self.id = id
        self.name = name
        self.items = items
    }
}

extension String {
    var nonBlank: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    var isIMDbID: Bool { range(of: #"\Att[0-9]{1,12}\z"#, options: .regularExpression) != nil }
}

func validRating(_ rating: Double?) -> Double? {
    guard let rating, rating > 0, rating <= 10 else { return nil }
    return rating
}

func unique<Element, Key: Hashable>(_ items: [Element], by key: (Element) -> Key) -> [Element] {
    var seen = Set<Key>()
    return items.filter { seen.insert(key($0)).inserted }
}

func metahubArtwork(_ kind: String, size: String = "medium", id: String) -> URL? {
    guard id.isIMDbID else { return nil }
    return URL(string: "https://images.metahub.space/\(kind)/\(size)/\(id)/img")
}
