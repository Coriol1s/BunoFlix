import Foundation
import JellyfinAPI

public struct TitlePerson: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public var role: String?
    public let credit: String?
    public var image: ImageRef?
    public var publicImage: URL?

    public init(id: String, name: String, role: String? = nil, credit: String? = nil, image: ImageRef? = nil, publicImage: URL? = nil) {
        self.id = id
        self.name = name
        self.role = role
        self.credit = credit
        self.image = image
        self.publicImage = publicImage
    }

    public static func mergeCast(aggregate: [Self] = [], regular: [Self] = [], names: [String] = []) -> [Self] {
        var ids: [String: Int] = [:]
        var people: [Self] = []
        for person in aggregate + regular {
            if let index = ids[person.id] {
                people[index].role = people[index].role ?? person.role
                people[index].publicImage = people[index].publicImage ?? person.publicImage
                people[index].image = people[index].image ?? person.image
            } else {
                ids[person.id] = people.count
                people.append(person)
            }
        }
        var seen = Set(people.map { $0.name.nonBlank?.lowercased() ?? "" })
        for value in names {
            guard let name = value.nonBlank, seen.insert(name.lowercased()).inserted else { continue }
            people.append(Self(id: "name:\(name.lowercased())", name: name))
        }
        return people
    }
}

public struct TitleCompany: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let logo: URL?
    public var logoMark: String? { Self.logoMark(for: name) }
    public var networkLogo: NetworkLogo? { NetworkLogo.matching(name) }

    public init(id: String, name: String, logo: URL? = nil) {
        self.id = id
        self.name = name
        self.logo = logo
    }

    /// The bundled mark key for a credited network name. Hand-picked
    /// aliases win; otherwise the names listed in `NetworkMarks.json` match.
    public static func logoMark(for name: String) -> String? {
        let key = matchKey(for: name)
        guard !key.isEmpty else { return nil }
        return aliases[key] ?? NetworkLogo.markKey(matching: key)
    }

    /// The comparable form of a network name: no case, accents, spaces or
    /// punctuation except `+`. "Ici Radio-Canada Télé" becomes
    /// "iciradiocanadatele".
    static func matchKey(for name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .replacingOccurrences(of: #"[^a-z0-9+]"#, with: "", options: .regularExpression)
    }

    private static let aliases: [String: String] = [
        "netflix": "netflix", "appletv": "appletvcurrent", "appletvplus": "appletv", "appletv+": "appletv",
        "primevideo": "primevideo", "amazonprimevideo": "primevideo", "amazonvideo": "primevideo", "amazon": "primevideo",
        "hulu": "hulu", "disney+": "disneyplus", "disneyplus": "disneyplus", "hbo": "hbo", "hbomax": "hbomaxwordmark", "max": "hbomax",
        "paramount+": "paramountwordmark", "paramountplus": "paramountwordmark", "peacock": "peacockcurrent", "peacockpremium": "peacockcurrent",
        "abc": "abc", "americanbroadcastingcompany": "abc", "cbs": "cbs", "nbc": "nbc", "fox": "fox",
        "amc": "amc", "fx": "fx", "showtime": "showtime", "starz": "starz", "thecw": "cw", "cw": "cw",
        "tnt": "tnt", "mtv": "mtv", "aande": "aande", "ae": "aande",
        "bbc": "bbc", "bbcone": "bbc", "bbc1": "bbc",
        "pbs": "pbs", "usanetwork": "usa", "adultswim": "adultswim", "cartoonnetwork": "cartoonnetwork",
        "channel4": "channel4", "itvx": "itvx", "sky": "sky", "crunchyroll": "crunchyroll", "roku": "roku",
        "therokuchannel": "roku", "youtube": "youtube", "youtubetv": "youtubetv",
    ]
}

public struct TitleChapter: Identifiable, Hashable, Codable, Sendable {
    public var id: Int { index }
    public let index: Int
    public let name: String
    public let positionSeconds: Double
    public let imageTag: String?
}

public struct TitleDetails: Hashable, Codable, Sendable {
    public let item: MediaItem
    public let imdbID: String?
    public let tmdbID: Int?
    public let releaseDate: Date?
    public let endDate: Date?
    public let status: String?
    public let durationSeconds: Double
    public let criticRating: Int?
    public let taglines: [String]
    public let studios: [TitleCompany]
    public let people: [TitlePerson]
    public let chapters: [TitleChapter]
    public let userData: LibraryUserData
    public let isPlayable: Bool
    public var metadata: CatalogTitle?
    public var rottenTomatoesRating: Int?

    public var certification: String? { metadata?.certification ?? item.officialRating }
    public var runtimeLabel: String? { metadata?.runtimeLabel ?? item.runtimeMinutes.map { "\($0) min" } }
    public var overview: String? { metadata?.overview ?? item.overview }
    public var genres: [String] { metadata?.genres ?? item.genres }
    public var communityRating: Double? { metadata?.imdbRating ?? item.communityRating }
    public var networks: [TitleCompany] { metadata?.networks ?? (item.kind == .series ? studios : []) }
    public var cast: [TitlePerson] {
        let libraryCast = people.filter { $0.credit == "Actor" || $0.credit == "GuestStar" }
        let providerCast = metadata?.people?.filter { $0.credit == nil || $0.credit == "Actor" } ?? []
        let libraryByName = Dictionary(libraryCast.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let preferred = providerCast.map { person in
            var person = person
            let fallback = libraryByName[person.name.lowercased()]
            person.role = person.role ?? fallback?.role
            person.image = person.image ?? fallback?.image
            return person
        }
        let providerNames = Set(preferred.map { $0.name.lowercased() })
        return TitlePerson.mergeCast(regular: preferred + libraryCast.filter { !providerNames.contains($0.name.lowercased()) },
                                     names: metadata?.castNames ?? [])
    }
    public var crew: [TitlePerson] {
        let libraryCrew = people.filter { $0.credit != "Actor" && $0.credit != "GuestStar" }
        return (metadata?.people ?? []).filter { $0.credit != nil && $0.credit != "Actor" } + libraryCrew
    }

    init?(_ dto: BaseItemDto) {
        guard let item = JellyfinService.mediaItem(dto) else { return nil }
        self.item = item
        imdbID = dto.imdbID
        tmdbID = dto.providerIDs?.first { $0.key.lowercased() == "tmdb" }.flatMap { Int($0.value) }
        releaseDate = dto.premiereDate
        endDate = dto.endDate
        status = dto.status
        durationSeconds = secondsFromTicks(dto.runTimeTicks)
        criticRating = dto.criticRating.flatMap { value in
            (0...100).contains(value) ? Int(value.rounded()) : nil
        }
        taglines = (dto.taglines ?? []).compactMap(\.nonBlank)
        studios = unique((dto.studios ?? []).compactMap { studio -> TitleCompany? in
            guard let name = studio.name?.nonBlank else { return nil }
            return TitleCompany(id: studio.id ?? "name:\(name.lowercased())", name: name)
        }, by: { $0.name.lowercased() })
        people = (dto.people ?? []).compactMap { person in
            guard let name = person.name?.nonBlank else { return nil }
            let art: ImageRef? = if let id = person.id, let tag = person.primaryImageTag {
                ImageRef(itemID: id, kind: .primary, tag: tag)
            } else { nil }
            return TitlePerson(id: person.id ?? "name:\(name.lowercased())", name: name, role: person.role?.nonBlank,
                               credit: person.type?.rawValue, image: art)
        }
        chapters = (dto.chapters ?? []).enumerated().compactMap { index, chapter in
            guard let ticks = chapter.startPositionTicks, ticks >= 0 else { return nil }
            return TitleChapter(index: index, name: chapter.name?.nonBlank ?? "Chapter \(index + 1)",
                                positionSeconds: secondsFromTicks(ticks), imageTag: chapter.imageTag)
        }.sorted { $0.positionSeconds < $1.positionSeconds }
        userData = LibraryUserData(dto.userData)
        isPlayable = dto.locationType != .virtual && item.kind != .series
    }
}

extension BaseItemDto {
    var imdbID: String? {
        providerIDs?.first { $0.key.lowercased() == "imdb" && $0.value.isIMDbID }?.value
    }

    var catalogKind: CatalogKind? {
        switch type {
        case .movie: .movie
        case .series: .series
        default: nil
        }
    }
}

extension JellyfinService {
    public func loadTitleDetails(id: String, metadata: MetadataClient? = nil) async throws -> TitleDetails {
        let dto = try await client.send(Paths.getItem(itemID: id, userID: session.userID)).value
        guard var details = TitleDetails(dto) else { throw ServiceError.noPlayableSource }
        guard let metadata, let imdb = details.imdbID, let kind = dto.catalogKind else { return details }
        async let title = try? metadata.title(kind: kind, imdbID: imdb)
        async let rating = try? metadata.rottenTomatoesRating(kind: kind, imdbID: imdb)
        details.metadata = await title
        details.rottenTomatoesRating = await rating
        if kind == .series, var title = details.metadata,
           let tmdbID = title.tmdbID,
           let aggregate = try? await metadata.seriesCast(tmdbID: tmdbID), !aggregate.isEmpty {
            let regular = title.people ?? []
            title.people = TitlePerson.mergeCast(aggregate: aggregate, regular: regular.filter { $0.credit == "Actor" },
                                                 names: title.castNames ?? []) + regular.filter { $0.credit != "Actor" }
            details.metadata = title
        }
        try Task.checkCancellation()
        return details
    }

    public func loadTitleDetails(for entry: CatalogEntry, metadata: MetadataClient? = nil,
                                 index: JellyfinLibraryIndex? = nil) async throws -> TitleDetails? {
        let id: String?
        if let mapped = entry.libraryItemID { id = mapped }
        else { id = try await findLibraryItem(kind: entry.title.kind, imdbID: entry.title.id, index: index) }
        guard let id else { return nil }
        var details = try await loadTitleDetails(id: id, metadata: metadata)
        details.metadata = CatalogTitle.merge(entry.title, details.metadata)
        return details
    }

    public func loadRelatedItems(id: String, limit: Int = 12) async throws -> [MediaItem] {
        guard limit > 0 else { return [] }
        let parameters = Paths.GetSimilarItemsParameters(userID: session.userID, limit: limit, fields: Self.listFields)
        let result = try await client.send(Paths.getSimilarItems(itemID: id, parameters: parameters)).value
        return unique((result.items ?? []).compactMap(Self.mediaItem).filter { $0.id != id }, by: \.id)
    }

    public func chapterImageURL(itemID: String, chapter: TitleChapter, maxWidth: Int) -> URL? {
        guard let tag = chapter.imageTag else { return nil }
        var components = URLComponents(url: session.server.appending(path: "Items/\(itemID)/Images/Chapter/\(chapter.index)"),
                                       resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "tag", value: tag), URLQueryItem(name: "maxWidth", value: String(maxWidth))]
        return components?.url
    }

    @discardableResult
    public func setPlayed(_ played: Bool, itemID: String) async throws -> LibraryUserData {
        let request = played ? Paths.markPlayedItem(itemID: itemID, userID: session.userID)
            : Paths.markUnplayedItem(itemID: itemID, userID: session.userID)
        return LibraryUserData(try await client.send(request).value)
    }

    @discardableResult
    public func setFavorite(_ favorite: Bool, itemID: String) async throws -> LibraryUserData {
        let request = favorite ? Paths.markFavoriteItem(itemID: itemID, userID: session.userID)
            : Paths.unmarkFavoriteItem(itemID: itemID, userID: session.userID)
        return LibraryUserData(try await client.send(request).value)
    }

    @discardableResult
    public func setLike(_ likes: Bool?, itemID: String) async throws -> LibraryUserData {
        let request = if let likes { Paths.updateUserItemRating(itemID: itemID, userID: session.userID, isLikes: likes) }
            else { Paths.deleteUserItemRating(itemID: itemID, userID: session.userID) }
        return LibraryUserData(try await client.send(request).value)
    }

    /// Mirrors the store build's server-side reset of the saved resume point.
    @discardableResult
    public func removeFromContinueWatching(itemID: String) async throws -> LibraryUserData {
        let request = Paths.updateItemUserData(itemID: itemID, userID: session.userID, .init(playbackPositionTicks: 0))
        return LibraryUserData(try await client.send(request).value)
    }
}
