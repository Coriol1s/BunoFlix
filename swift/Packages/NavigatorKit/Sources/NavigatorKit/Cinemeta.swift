import Foundation

// Decode at the boundary because public catalogs can mix strings, numbers and
// objects in the same field. Invalid rows do not discard the rest of a catalog.
struct ProviderJSON: Decodable, Sendable {
    let object: [String: ProviderJSON]?
    let array: [ProviderJSON]?
    let string: String?
    let number: Double?
    let boolean: Bool?
    let isNull: Bool

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        object = try? container.decode([String: ProviderJSON].self)
        array = object == nil ? try? container.decode([ProviderJSON].self) : nil
        string = object == nil && array == nil ? try? container.decode(String.self) : nil
        number = string == nil && object == nil && array == nil ? try? container.decode(Double.self) : nil
        boolean = string == nil && object == nil && array == nil && number == nil ? try? container.decode(Bool.self) : nil
        isNull = container.decodeNil()
    }

    subscript(_ key: String) -> ProviderJSON? { object?[key] }
    var text: String? { string?.nonBlank }
    var integer: Int? { number.flatMap(Int.init(exactly:)) }
    var positiveInteger: Int? { integer.flatMap { $0 > 0 ? $0 : nil } }
    var rows: [ProviderJSON] { (array ?? []).filter { $0.object != nil } }
    var texts: [String]? { array?.compactMap(\.text) }
    var rating: Double? { validRating(number ?? text.flatMap(Double.init)) }

    static func decode(_ data: Data) throws -> Self { try JSONDecoder().decode(Self.self, from: data) }
}

public enum CatalogError: LocalizedError, Equatable {
    case unavailable
    case invalidResponse
    case invalidCredential
    case rejectedCredential
    case httpStatus(Int)

    public var errorDescription: String? {
        switch self {
        case .unavailable, .httpStatus: "The metadata service could not complete this request."
        case .invalidResponse: "The metadata service returned an unexpected response."
        case .invalidCredential: "Enter a valid access token or API key."
        case .rejectedCredential: "The metadata service rejected this credential."
        }
    }
}

struct CatalogHTTP: Sendable {
    static let providerSession = URLSession(configuration: .ephemeral)
    let session: URLSession

    func json(_ url: URL, timeout: TimeInterval, token: String? = nil, requireJSON: Bool = false) async throws -> ProviderJSON {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        if token != nil || url.host() == "api.mdblist.com" { request.setValue("no-store", forHTTPHeaderField: "Cache-Control") }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: NoRedirects())
        } catch {
            try Task.checkCancellation()
            throw CatalogError.unavailable
        }
        guard let response = response as? HTTPURLResponse else { throw CatalogError.invalidResponse }
        guard (200..<300).contains(response.statusCode) else { throw CatalogError.httpStatus(response.statusCode) }
        guard !requireJSON || response.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("json") == true else {
            throw CatalogError.invalidResponse
        }
        return try ProviderJSON.decode(data)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}

public struct CinemetaClient: Sendable {
    private static let base = URL(string: "https://v3-cinemeta.strem.io")!
    private static let catalogs = URL(string: "https://cinemeta-catalogs.strem.io/top")!
    private let http: CatalogHTTP

    public init(session: URLSession? = nil) { http = CatalogHTTP(session: session ?? CatalogHTTP.providerSession) }

    public func catalog(kind: CatalogKind, query: String? = nil, limit: Int = 20) async throws -> [CatalogTitle] {
        guard limit > 0 else { return [] }
        let basePath = "catalog/\(kind.rawValue)/top"
        let data: ProviderJSON
        if let query {
            guard let query = query.nonBlank else { return [] }
            var components = URLComponents(url: Self.base.appending(path: basePath), resolvingAgainstBaseURL: false)!
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
            guard let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) else { throw CatalogError.invalidResponse }
            components.percentEncodedPath += "/search=\(encoded).json"
            guard let url = components.url else { throw CatalogError.invalidResponse }
            data = try await http.json(url, timeout: 8, requireJSON: true)
        } else {
            do {
                data = try await http.json(Self.catalogs.appending(path: basePath + ".json"), timeout: 8, requireJSON: true)
            } catch {
                try Task.checkCancellation()
                data = try await http.json(Self.base.appending(path: basePath + ".json"), timeout: 8, requireJSON: true)
            }
        }
        return try Self.parseCatalog(data, kind: kind, limit: limit)
    }

    public func title(kind: CatalogKind, imdbID: String) async throws -> CatalogTitle {
        guard imdbID.isIMDbID else { throw CatalogError.invalidResponse }
        let data = try await http.json(Self.base.appending(path: "meta/\(kind.rawValue)/\(imdbID).json"), timeout: 8, requireJSON: true)
        guard let row = data["meta"], let title = Self.parseTitle(row, kind: kind), title.id == imdbID else {
            throw CatalogError.invalidResponse
        }
        return title
    }

    static func parseCatalog(_ data: ProviderJSON, kind: CatalogKind, limit: Int) throws -> [CatalogTitle] {
        guard let rows = data["metas"]?.array else { throw CatalogError.invalidResponse }
        return Array(unique(rows.compactMap { parseTitle($0, kind: kind) }, by: \.id).prefix(limit))
    }

    /// `open` reads any addon's title: IDs other than IMDb's, and artwork
    /// from any host.
    static func parseTitle(_ row: ProviderJSON, kind: CatalogKind, open: Bool = false) -> CatalogTitle? {
        guard let type = row["type"]?.string,
              type == kind.rawValue || open && kind == .series && ["anime", "tv", "show"].contains(type),
              let own = row["id"]?.text, open || own.isIMDbID, let name = row["name"]?.text else { return nil }
        // stream addons know a TMDB-numbered title by its IMDb ID. other IDs,
        // such as Kitsu's, count episodes their own way and stay.
        let imdb = open && own.hasPrefix("tmdb:") ? (row["imdb_id"]?.text ?? row["imdbId"]?.text).flatMap { $0.isIMDbID ? $0 : nil } : nil
        let id = imdb ?? own
        func art(_ value: String?) -> URL? { open ? openArtwork(value) : artwork(value) }
        var title = CatalogTitle(id: id, kind: kind, name: name)
        if open {
            title.tmdbID = (row["moviedb_id"] ?? row["tmdb_id"]).flatMap { $0.positiveInteger ?? $0.text.flatMap(Int.init) }
                ?? (own.hasPrefix("tmdb:") ? Int(own.dropFirst(5)) : nil)
        }
        title.poster = art(row["poster"]?.string)
        title.backdrop = art(row["background"]?.string)
        title.logo = art(row["logo"]?.string)
        title.overview = row["description"]?.text
        title.year = releaseYear(row["year"], row["releaseInfo"])
        title.releaseInfo = row["releaseInfo"]?.text
        title.releaseDate = row["released"]?.text
        title.certification = row["contentRating"]?.text ?? row["contentRating"]?["value"]?.text ?? row["certification"]?.text
        title.imdbRating = row["imdbRating"]?.rating
        title.genres = row["genres"]?.texts.map { Array($0.prefix(4)) }
        title.runtimeLabel = row["runtime"]?.text
        title.castNames = row["cast"]?.texts
        let actors = row["castMembers"]?.array?.compactMap { person -> TitlePerson? in
            guard let id = person["id"]?.text, let name = person["name"]?.text else { return nil }
            return TitlePerson(id: id, name: name, role: person["role"]?.text, credit: "Actor", publicImage: art(person["image"]?.string))
        }
        let directors = credits(row["director"]?.texts ?? [], credit: "Director")
        let writers = credits(row["writer"]?.texts ?? [], credit: "Writer")
        if actors != nil || !directors.isEmpty || !writers.isEmpty { title.people = (actors ?? []) + directors + writers }
        if kind == .series {
            let videos = row["videos"]
            let episodes = parseEpisodes(videos?.isNull == false ? videos : row["episodes"], id: id, open: open)
            title.episodes = episodes
            title.seasons = parseSeasons(row["seasons"], videos: videos, id: id)
            if open, title.seasons?.isEmpty != false, !episodes.isEmpty {
                title.seasons = Dictionary(grouping: episodes, by: \.coordinates.season).sorted { $0.key < $1.key }.map {
                    SeriesSeason(id: "\(id):\($0.key)", number: $0.key, name: nil, episodeCount: $0.value.count)
                }
            }
            title.networks = companies(row["networks"])
        }
        return title
    }

    private static func credits(_ names: [String], credit: String) -> [TitlePerson] {
        unique(names, by: { $0 }).map { TitlePerson(id: "\(credit):\($0)", name: $0, credit: credit) }
    }

    private static func parseEpisodes(_ value: ProviderJSON?, id: String, open: Bool) -> [CatalogEpisode] {
        func art(_ value: String?) -> URL? { open ? openArtwork(value) : artwork(value) }
        let episodes = (value?.rows ?? []).compactMap { row -> CatalogEpisode? in
            guard let season = row["season"]?.integer ?? (open ? 1 : nil), let number = (row["episode"]?.isNull == false ? row["episode"] : row["number"])?.integer,
                  let coordinates = EpisodeCoordinates(season: season, episode: number) else { return nil }
            let duration = row["runtime"]?.number.flatMap { number in
                number > 0 ? number.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never)) + " min" : nil
            }
            let rating = row["rating"]?.rating
            return CatalogEpisode(id: open && !id.isIMDbID ? row["id"]?.text ?? "\(id):\(season):\(number)" : "\(id):\(season):\(number)", coordinates: coordinates,
                                  name: row["title"]?.text ?? row["name"]?.text ?? "Episode \(number)",
                                  overview: row["description"]?.text ?? row["overview"]?.text,
                                  thumbnail: art(row["thumbnail"]?.string), releaseDate: row["released"]?.text,
                                  runtimeLabel: row["runtime"]?.text ?? duration, imdbRating: row["imdbRating"]?.rating,
                                  rating: rating, ratingSource: rating == nil ? nil : .cinemeta)
        }
        return unique(episodes, by: \.id).sorted { $0.coordinates < $1.coordinates }
    }

    private static func parseSeasons(_ value: ProviderJSON?, videos: ProviderJSON?, id: String) -> [SeriesSeason]? {
        if let rows = value?.array {
            return rows.compactMap { row -> SeriesSeason? in
                guard let number = row["number"]?.integer, (0...10_000).contains(number),
                      let count = row["episodeCount"]?.positiveInteger else { return nil }
                return SeriesSeason(id: "\(id):\(number)", number: number, name: row["name"]?.text, episodeCount: count)
            }.sorted { $0.number < $1.number }
        }
        guard let videos = videos?.rows else { return nil }
        var grouped: [Int: Set<Int>] = [:]
        for row in videos {
            guard let season = row["season"]?.integer, (0...10_000).contains(season),
                  let episode = row["episode"]?.positiveInteger else { continue }
            grouped[season, default: []].insert(episode)
        }
        return grouped.keys.sorted().map { number in
            SeriesSeason(id: "\(id):\(number)", number: number, name: nil, episodeCount: grouped[number]?.count)
        }
    }

    private static func companies(_ value: ProviderJSON?) -> [TitleCompany]? {
        let rows = (value?.array ?? []).compactMap { row -> TitleCompany? in
            guard let name = row.text ?? row["name"]?.text else { return nil }
            let id = row["id"]?.positiveInteger.map(String.init) ?? row["id"]?.text ?? "name:\(name.lowercased())"
            return TitleCompany(id: id, name: name, logo: artwork(row["logo"]?.string))
        }
        return distinctCompanies(rows)
    }
}

func distinctCompanies(_ values: [TitleCompany]) -> [TitleCompany]? {
    var ids = Set<String>()
    var names = Set<String>()
    let selected = values.filter { company in
        let name = company.name.lowercased()
        guard !ids.contains(company.id), !names.contains(name) else { return false }
        ids.insert(company.id)
        names.insert(name)
        return true
    }
    return selected.isEmpty ? nil : Array(selected.prefix(30))
}

func releaseYear(_ year: ProviderJSON?, _ info: ProviderJSON?) -> Int? {
    let candidates = [year, info].compactMap { row -> Int? in
        if let text = row?.text, let prefix = text.range(of: #"\A[0-9]{4}"#, options: .regularExpression) {
            return Int(text[prefix])
        }
        return row?.integer
    }
    let maximum = Calendar.current.component(.year, from: .now) + 1
    return candidates.first.flatMap { (1888...maximum).contains($0) ? $0 : nil }
}

/// Artwork an addon the person added points to, from any web address.
func openArtwork(_ value: String?) -> URL? {
    guard let value, let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil else { return nil }
    return url
}

func artwork(_ value: String?) -> URL? {
    guard let value else { return nil }
    let accepted = [
        #"\Ahttps://image\.tmdb\.org/t/p/(?:w[0-9]+|original)/[\w.-]+\.(?:jpg|jpeg|png|webp|svg)\z"#,
        #"\Ahttps://episodes\.metahub\.space/tt[0-9]+/[0-9]+/[0-9]+/(?:w[0-9]+|original)\.(?:jpg|jpeg|png|webp)\z"#,
        #"\Ahttps://images\.metahub\.space/(?:poster|background|logo)/(?:small|medium|large|original)/tt[0-9]+/img\z"#,
        #"\Ahttps://bingecat\.com/ui/artwork-cache/(?:(?!\.{1,2}(?:/|$))[\w.-]+/)+(?!\.{1,2}$)[\w.-]+\z"#,
    ]
    guard accepted.contains(where: { value.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }) else { return nil }
    return URL(string: value)
}
