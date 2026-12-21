import Foundation

public struct EpisodeMetadata: Hashable, Codable, Sendable {
    public let runtimeMinutes: Int?
    public let rating: Double?
    public var runtimeLabel: String? { runtimeMinutes.map { "\($0) min" } }
}

public struct MovieCollection: Hashable, Codable, Sendable {
    public struct Part: Identifiable, Hashable, Codable, Sendable {
        public var id: String { title.id }
        public let title: CatalogTitle
        public let backdrop: URL?
    }

    public let name: String
    public let parts: [Part]
}

/// The art a poster card draws: a textless poster with the logo over it.
public struct CardArtwork: Hashable, Codable, Sendable {
    public var textlessPoster: URL?
    /// A backdrop with no language, for a card when no textless poster exists.
    public var textlessBackdrop: URL?
    public var logo: URL?

    public init(textlessPoster: URL? = nil, textlessBackdrop: URL? = nil, logo: URL? = nil) {
        self.textlessPoster = textlessPoster
        self.textlessBackdrop = textlessBackdrop
        self.logo = logo
    }
}

public struct TMDBClient: Sendable {
    private let token: String
    private let http: CatalogHTTP

    public init(token: String, session: URLSession? = nil) {
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        http = CatalogHTTP(session: session ?? CatalogHTTP.providerSession)
    }

    public func validateToken() async throws {
        try validateCredential(token)
        do {
            let result = try await request("authentication")
            guard result["success"]?.boolean == true else { throw CatalogError.rejectedCredential }
        } catch CatalogError.httpStatus(let status) where [400, 401, 403].contains(status) {
            throw CatalogError.rejectedCredential
        }
    }

    public func title(kind: CatalogKind, imdbID: String) async throws -> CatalogTitle? {
        let start = ContinuousClock.now
        guard let id = try await findID(kind: kind, imdbID: imdbID) else { return nil }
        let ratings = kind == .movie ? "release_dates" : "content_ratings"
        let elapsed = start.duration(to: .now).components
        let remaining = 4 - Double(elapsed.seconds) - Double(elapsed.attoseconds) / 1e18
        guard remaining > 0 else { throw URLError(.timedOut) }
        let result = try await request("\(kind.tmdbPath)/\(id)", [
            "language": "en-US",
            "append_to_response": "credits,images,external_ids,\(ratings)",
            "include_image_language": "en,null",
        ], timeout: remaining)
        let reportedIMDb = result["imdb_id"]?.text ?? result["external_ids"]?["imdb_id"]?.text
        guard result["id"]?.integer == id, reportedIMDb == nil || reportedIMDb == imdbID else { return nil }
        return Self.parseTitle(result, kind: kind, imdbID: imdbID)
    }

    public func search(kind: CatalogKind, query: String, onResults: (@Sendable ([CatalogTitle]) async -> Void)? = nil) async throws -> [CatalogTitle] {
        guard let query = query.nonBlank else { return [] }
        let rows = try await candidates("search/\(kind.tmdbPath)", ["query": query])
        var byID: [Int: ProviderJSON] = [:]
        for row in rows {
            if let id = row["id"]?.positiveInteger { byID[id] = row }
        }
        let ranked = unique(rows, by: { $0["id"]?.integer }).prefix(20).compactMap {
            $0["id"]?.integer.flatMap { byID[$0] }
        }
        return try await resolve(ranked, kind: kind, limit: 20, width: 6, replacingDuplicates: true, onResults: onResults)
    }

    /// A title's English and language-free logos, best first: English
    /// before language-free, then by votes, as TMDB's own logo tab orders
    /// them. Each is the TMDB file path, such as "/abc.png". One request.
    public func logoPaths(kind: CatalogKind, imdbID: String, tmdbID: Int? = nil) async throws -> [String] {
        let id: Int?
        if let tmdbID, tmdbID > 0 { id = tmdbID } else { id = try await findID(kind: kind, imdbID: imdbID) }
        guard let id else { return [] }
        let data = try await request("\(kind.tmdbPath)/\(id)/images", ["include_image_language": "en,null"])
        guard data["id"]?.integer == id else { throw CatalogError.invalidResponse }
        return Self.rankedLogoPaths(data["logos"]?.rows ?? [])
    }

    /// A title's textless poster and logo for a poster card, for a title
    /// from another source (Cinemeta). Two requests at most: the IMDb lookup
    /// (skipped with a TMDB ID) and the images.
    public func cardArtwork(kind: CatalogKind, imdbID: String, tmdbID: Int? = nil) async throws -> CardArtwork {
        let id: Int?
        if let tmdbID, tmdbID > 0 { id = tmdbID } else { id = try await findID(kind: kind, imdbID: imdbID) }
        guard let id else { return CardArtwork() }
        let data = try await request("\(kind.tmdbPath)/\(id)/images", ["include_image_language": "en,null"])
        guard data["id"]?.integer == id else { throw CatalogError.invalidResponse }
        return CardArtwork(textlessPoster: Self.textlessPoster(data["posters"]?.rows ?? []),
                           textlessBackdrop: Self.textless(data["backdrops"]?.rows ?? [], size: "w1280"),
                           logo: Self.logo(data["logos"]?.rows ?? []))
    }

    /// The best voted poster with no language, as TMDB marks textless art.
    static func textlessPoster(_ rows: [ProviderJSON]) -> URL? {
        textless(rows, size: "w500")
    }

    /// The best voted image with no language, at `size`.
    static func textless(_ rows: [ProviderJSON], size: String) -> URL? {
        let candidates = rows.filter { ($0["iso_639_1"] == nil || $0["iso_639_1"]?.isNull == true) && image($0["file_path"], size) != nil }
        let ranked = candidates.enumerated().sorted { lhs, rhs in
            let keys = ["vote_average", "vote_count"]
            let left = keys.map { lhs.element[$0]?.number ?? 0 }, right = keys.map { rhs.element[$0]?.number ?? 0 }
            return left == right ? lhs.offset < rhs.offset : left.lexicographicallyPrecedes(right, by: >)
        }
        return image(ranked.first?.element["file_path"], size)
    }

    // PNG only: an SVG logo (Severance's best voted) cannot be decoded.
    private static func logo(_ rows: [ProviderJSON]) -> URL? {
        rankedLogoPaths(rows).lazy.compactMap { artwork("https://image.tmdb.org/t/p/original\($0)") }.first
    }

    static func rankedLogoPaths(_ rows: [ProviderJSON]) -> [String] {
        let keyed = rows.enumerated().compactMap { index, row -> (path: String, english: Bool, votes: [Double], index: Int)? in
            guard let path = row["file_path"]?.string, path.hasPrefix("/"), path.lowercased().hasSuffix(".png") else { return nil }
            let english = row["iso_639_1"]?.string == "en"
            guard english || row["iso_639_1"] == nil || row["iso_639_1"]?.isNull == true else { return nil }
            return (path, english, [row["vote_average"]?.number ?? 0, row["vote_count"]?.number ?? 0], index)
        }
        return keyed.sorted { lhs, rhs in
            if lhs.english != rhs.english { return lhs.english }
            if lhs.votes != rhs.votes { return lhs.votes.lexicographicallyPrecedes(rhs.votes, by: >) }
            return lhs.index < rhs.index
        }.map(\.path)
    }

    /// A TMDB image URL for a file path at a size such as "w185" or "original".
    public static func imageURL(path: String, size: String) -> URL? {
        guard path.hasPrefix("/") else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/\(size)\(path)")
    }

    public func seriesCast(tmdbID: Int) async throws -> [TitlePerson] {
        guard tmdbID > 0 else { return [] }
        let data = try await request("tv/\(tmdbID)/aggregate_credits", ["language": "en-US"])
        guard data["id"]?.integer == tmdbID, let cast = data["cast"]?.rows else { throw CatalogError.invalidResponse }
        return Self.cast(cast)
    }

    public func seasonFacts(tmdbID: Int, season: Int) async throws -> [Int: EpisodeMetadata] {
        guard tmdbID > 0, season >= 0 else { return [:] }
        let data = try await request("tv/\(tmdbID)/season/\(season)", ["language": "en-US"])
        return try Self.parseSeasonFacts(data, season: season)
    }

    static func parseSeasonFacts(_ data: ProviderJSON, season: Int) throws -> [Int: EpisodeMetadata] {
        guard data["season_number"]?.integer == season, let rows = data["episodes"]?.rows else { throw CatalogError.invalidResponse }
        var facts: [Int: EpisodeMetadata] = [:]
        for row in rows {
            guard row["season_number"]?.integer == season, let number = row["episode_number"]?.positiveInteger else { continue }
            facts[number] = EpisodeMetadata(runtimeMinutes: row["runtime"]?.positiveInteger,
                                            rating: row["vote_count"]?.positiveInteger == nil ? nil : row["vote_average"]?.rating)
        }
        return facts
    }

    public func recommendations(for title: CatalogTitle, limit: Int = 12) async throws -> [CatalogTitle] {
        guard limit > 0, let id = try await numericID(for: title) else { return [] }
        let rows = try await candidates("\(title.kind.tmdbPath)/\(id)/recommendations")
        let ranked = unique(rows.filter { $0["id"]?.integer != id }, by: { $0["id"]?.integer })
        return try await resolve(ranked, kind: title.kind, limit: limit, width: 4, excluding: title.id)
    }

    public func movieCollection(for title: CatalogTitle) async throws -> MovieCollection? {
        guard title.kind == .movie, let id = try await numericID(for: title) else { return nil }
        let movie = try await request("movie/\(id)", ["language": "en-US"])
        guard movie["id"]?.integer == id, let collectionID = movie["belongs_to_collection"]?["id"]?.positiveInteger else { return nil }
        let collection = try await request("collection/\(collectionID)", ["language": "en-US"])
        guard collection["id"]?.integer == collectionID, let name = collection["name"]?.text,
              let rows = collection["parts"]?.rows else { return nil }
        let candidates = unique(rows.filter {
            $0["adult"]?.boolean != true && $0["id"]?.positiveInteger != nil && $0["id"]?.integer != id
        }, by: { $0["id"]?.integer }).sorted { ($0["release_date"]?.text ?? "9999") < ($1["release_date"]?.text ?? "9999") }
        let parts = try await resolve(candidates, kind: .movie, limit: Int.max, width: 4, excluding: title.id)
        var results: [MovieCollection.Part] = []
        for start in stride(from: 0, to: parts.count, by: 4) {
            let batch = parts[start..<min(start + 4, parts.count)]
            let resolved = await withTaskGroup(of: (Int, MovieCollection.Part).self) { group in
                for (index, part) in batch.enumerated() {
                    group.addTask {
                        let images: ProviderJSON? = if let id = part.tmdbID {
                            try? await request("movie/\(id)/images", ["include_image_language": "en,null"])
                        } else { nil }
                        return (index, MovieCollection.Part(title: part, backdrop: Self.englishBackdrop(images)))
                    }
                }
                return await group.reduce(into: []) { $0.append($1) }
            }
            try Task.checkCancellation()
            results += resolved.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return results.isEmpty ? nil : MovieCollection(name: name, parts: results)
    }

    private static func englishBackdrop(_ images: ProviderJSON?) -> URL? {
        let candidates = (images?["backdrops"]?.rows ?? []).filter {
            $0["iso_639_1"]?.string == "en" && image($0["file_path"], "w780") != nil
        }
        let ranked = candidates.sorted { lhs, rhs in
            let keys = ["vote_average", "vote_count", "width"]
            return keys.map { lhs[$0]?.number ?? 0 }.lexicographicallyPrecedes(keys.map { rhs[$0]?.number ?? 0 }, by: >)
        }
        return image(ranked.first?["file_path"], "w780")
    }

    enum Feed: CaseIterable, Sendable {
        case trendingMovies, trendingSeries, netflixMovies, netflixSeries, topMovies, topSeries

        var configuration: (key: String, name: String, path: String, kind: CatalogKind) {
            switch self {
            case .trendingMovies: ("trending-movies", "Trending movies", "trending/movie/week", .movie)
            case .trendingSeries: ("trending-series", "Trending TV shows", "trending/tv/week", .series)
            case .netflixMovies: ("netflix-movies", "Popular on Netflix • Movies • US", "discover/movie", .movie)
            case .netflixSeries: ("netflix-series", "Popular on Netflix • TV Shows • US", "discover/tv", .series)
            case .topMovies: ("top-rated-movies", "Top-rated movies", "movie/top_rated", .movie)
            case .topSeries: ("top-rated-series", "Top-rated TV shows", "tv/top_rated", .series)
            }
        }
    }

    func discovery(_ feed: Feed) async throws -> CatalogSection {
        let (key, name, path, kind) = feed.configuration
        let parameters: [String: String] = path.hasPrefix("discover/") ? [
            "with_watch_providers": "8", "watch_region": "US", "with_watch_monetization_types": "flatrate", "sort_by": "popularity.desc",
        ] : [:]
        let rows = try await candidates(path, parameters)
        let ranked = unique(Array(rows.prefix(20)), by: { $0["id"]?.integer })
        let titles = try await resolve(ranked, kind: kind, limit: 20, width: 2)
        return CatalogSection(id: "tmdb-\(key)", name: name, items: titles.map { CatalogEntry(title: $0) })
    }

    func featured(kind: CatalogKind, today: String) async throws -> [CatalogTitle] {
        let key = kind == .movie ? "primary_release_date.lte" : "first_air_date.lte"
        let date = kind == .movie ? "release_date" : "first_air_date"
        let rows = try await candidates("discover/\(kind.tmdbPath)", [
            "watch_region": "US", "with_watch_monetization_types": "flatrate|free|ads",
            "sort_by": "popularity.desc", "vote_count.gte": "30", key: today,
        ])
        let ranked = unique(rows.filter {
            ($0["vote_count"]?.number ?? 0) >= 30 && hasPremiered($0[date]?.text, today: today) && Self.image($0["backdrop_path"], "w1280") != nil
        }, by: { $0["id"]?.integer })
        return try await resolve(ranked, kind: kind, limit: HomeLayout.heroLimit, width: 3)
    }

    func numericID(for title: CatalogTitle) async throws -> Int? {
        if let id = title.tmdbID, id > 0 { return id }
        return try await findID(kind: title.kind, imdbID: title.id)
    }

    private func findID(kind: CatalogKind, imdbID: String) async throws -> Int? {
        guard imdbID.isIMDbID else { return nil }
        let data = try await request("find/\(imdbID)", ["external_source": "imdb_id"])
        return data["\(kind.tmdbPath)_results"]?.rows.compactMap { $0["id"]?.positiveInteger }.first
    }

    private func candidates(_ path: String, _ additional: [String: String] = [:]) async throws -> [ProviderJSON] {
        let parameters = ["language": "en-US", "include_adult": "false"].merging(additional) { _, new in new }
        let data = try await request(path, parameters)
        guard let rows = data["results"]?.rows else { throw CatalogError.invalidResponse }
        return rows.filter { $0["adult"]?.boolean != true && $0["id"]?.positiveInteger != nil }
    }

    private func resolve(_ rows: [ProviderJSON], kind: CatalogKind, limit: Int, width: Int, excluding: String? = nil,
                         replacingDuplicates: Bool = false, onResults: (@Sendable ([CatalogTitle]) async -> Void)? = nil) async throws -> [CatalogTitle] {
        var items: [CatalogTitle] = []
        var indices: [String: Int] = [:]
        var failures = 0
        for start in stride(from: 0, to: rows.count, by: width) {
            let batch = rows[start..<min(start + width, rows.count)]
            let values = await withTaskGroup(of: (Int, Result<CatalogTitle?, Error>).self) { group in
                for (index, row) in batch.enumerated() {
                    group.addTask {
                        do { return (index, .success(try await resolve(row, kind: kind))) }
                        catch { return (index, .failure(error)) }
                    }
                }
                return await group.reduce(into: []) { $0.append($1) }
            }
            try Task.checkCancellation()
            var changed = false
            for (_, result) in values.sorted(by: { $0.0 < $1.0 }) {
                switch result {
                case .success(let title):
                    guard let title, title.id != excluding else { continue }
                    if let index = indices[title.id] {
                        if replacingDuplicates {
                            items[index] = title
                            changed = true
                        }
                    } else {
                        indices[title.id] = items.count
                        items.append(title)
                        changed = true
                    }
                case .failure:
                    failures += 1
                }
            }
            if changed, let onResults { await onResults(Array(items.prefix(limit))) }
            if items.count >= limit { break }
        }
        if items.isEmpty && failures > 0 { throw CatalogError.unavailable }
        return Array(items.prefix(limit))
    }

    private func resolve(_ row: ProviderJSON, kind: CatalogKind) async throws -> CatalogTitle? {
        guard let id = row["id"]?.positiveInteger else { return nil }
        // One request for the IMDb ID and the images, so a list row also
        // carries the logo and textless poster its card draws.
        let detail = try await request("\(kind.tmdbPath)/\(id)", [
            "language": "en-US", "append_to_response": "external_ids,images", "include_image_language": "en,null",
        ])
        guard detail["id"]?.integer == id, let imdb = detail["external_ids"]?["imdb_id"]?.string, imdb.isIMDbID else { return nil }
        guard var title = Self.parseTitle(row, kind: kind, imdbID: imdb) else { return nil }
        // A list row has only genre IDs; the details name them.
        if title.genres == nil {
            let genres = (detail["genres"]?.rows ?? []).compactMap { $0["name"]?.text }
            if !genres.isEmpty { title.genres = Array(genres.prefix(4)) }
        }
        let images = detail["images"]
        title.logo = title.logo ?? Self.logo(images?["logos"]?.rows ?? [])
        title.textlessPoster = Self.textlessPoster(images?["posters"]?.rows ?? [])
        if title.textlessBackdrop == nil {
            title.textlessBackdrop = images?["backdrops"]?.rows
                .filter { $0["iso_639_1"]?.isNull == true }.compactMap { Self.image($0["file_path"], "w1280") }.first
        }
        return title
    }

    private func request(_ path: String, _ query: [String: String] = [:], timeout: TimeInterval = 4) async throws -> ProviderJSON {
        let url = providerURL(base: "https://api.themoviedb.org/3", path: path, query: query)
        return try await http.json(url, timeout: timeout, token: token)
    }

    static func parseTitle(_ row: ProviderJSON, kind: CatalogKind, imdbID: String) -> CatalogTitle? {
        let movie = kind == .movie
        guard let name = row[movie ? "title" : "name"]?.text ?? row[movie ? "original_title" : "original_name"]?.text else { return nil }
        var title = CatalogTitle(id: imdbID, kind: kind, name: name)
        title.tmdbID = row["id"]?.positiveInteger
        title.poster = image(row["poster_path"], "w500")
        title.backdrop = image(row["backdrop_path"], "w1280")
        title.logo = logo(row["images"]?["logos"]?.rows ?? [])
        title.textlessPoster = textlessPoster(row["images"]?["posters"]?.rows ?? [])
        title.textlessBackdrop = row["images"]?["backdrops"]?.rows
            .filter { $0["iso_639_1"]?.isNull == true }.compactMap { image($0["file_path"], "w1280") }.first
        title.overview = row["overview"]?.text
        let date = row[movie ? "release_date" : "first_air_date"]
        title.releaseDate = date?.text
        title.releaseInfo = date?.text
        title.year = releaseYear(nil, date)
        let runtime = movie ? row["runtime"]?.positiveInteger : row["episode_run_time"]?.array?.compactMap(\.positiveInteger).first
        title.runtimeLabel = runtime.map { "\($0) min" }
        title.certification = certification(row, kind: kind)
        let genres = (row["genres"]?.rows ?? []).compactMap { $0["name"]?.text }
        if !genres.isEmpty { title.genres = Array(genres.prefix(4)) }
        let cast = cast(row["credits"]?["cast"]?.rows ?? [])
        let crew = (row["credits"]?["crew"]?.rows ?? []).compactMap { person -> TitlePerson? in
            guard let name = person["name"]?.text, let job = person["job"]?.text, ["Director", "Writer", "Screenplay"].contains(job) else { return nil }
            let id = person["id"]?.positiveInteger.map(String.init) ?? name
            return TitlePerson(id: "\(job):\(id)", name: name, credit: job, publicImage: image(person["profile_path"], "w185"))
        }
        if !cast.isEmpty { title.castNames = cast.map(\.name) }
        // A series names its creators, not a show-level director.
        let creators = movie ? [] : (row["created_by"]?.rows ?? []).compactMap { person -> TitlePerson? in
            guard let name = person["name"]?.text else { return nil }
            let id = person["id"]?.positiveInteger.map(String.init) ?? name
            return TitlePerson(id: "Creator:\(id)", name: name, credit: "Creator", publicImage: image(person["profile_path"], "w185"))
        }
        let credited = unique(creators + crew, by: \.id)
        if !cast.isEmpty || !credited.isEmpty { title.people = cast + credited }
        if !movie {
            let networks = (row["networks"]?.rows ?? []).compactMap { network -> TitleCompany? in
                guard let id = network["id"]?.positiveInteger, let name = network["name"]?.text else { return nil }
                return TitleCompany(id: String(id), name: name, logo: image(network["logo_path"], "w300"))
            }
            title.networks = distinctCompanies(networks)
        }
        return title
    }

    private static func certification(_ row: ProviderJSON, kind: CatalogKind) -> String? {
        if kind == .series {
            let codes = ["TV-Y", "TV-Y7", "TV-Y7-FV", "TV-G", "TV-PG", "TV-14", "TV-MA"]
            return row["content_ratings"]?["results"]?.rows.filter { $0["iso_3166_1"]?.string == "US" }
                .compactMap { $0["rating"]?.text }.first { codes.contains($0) }
        }
        let codes = ["G", "PG", "PG-13", "R", "NC-17", "X"]
        let order = [3, 2, 1, 4, 5, 6]
        let releases = (row["release_dates"]?["results"]?.rows ?? []).filter { $0["iso_3166_1"]?.string == "US" }
            .flatMap { $0["release_dates"]?.rows ?? [] }
        return releases.sorted {
            (order.firstIndex(of: $0["type"]?.integer ?? 0) ?? order.count) < (order.firstIndex(of: $1["type"]?.integer ?? 0) ?? order.count)
        }.compactMap { $0["certification"]?.text }.first { codes.contains($0) }
    }

    private static func cast(_ rows: [ProviderJSON]) -> [TitlePerson] {
        unique(rows.compactMap { person -> TitlePerson? in
            guard let id = person["id"]?.positiveInteger, let name = person["name"]?.text else { return nil }
            let characters = unique((person["roles"]?.rows ?? []).compactMap { $0["character"]?.text }, by: { $0 })
            let role = characters.isEmpty ? person["character"]?.text : characters.joined(separator: " / ")
            return TitlePerson(id: String(id), name: name, role: role, credit: "Actor", publicImage: image(person["profile_path"], "w185"))
        }, by: \.id)
    }

    private static func image(_ path: ProviderJSON?, _ size: String) -> URL? {
        guard let path = path?.string, path.hasPrefix("/") else { return nil }
        return artwork("https://image.tmdb.org/t/p/\(size)\(path)")
    }
}

func providerURL(base: String, path: String, query: [String: String]) -> URL {
    var components = URLComponents(url: URL(string: base)!.appending(path: path), resolvingAgainstBaseURL: false)!
    if !query.isEmpty {
        components.percentEncodedQueryItems = query.sorted { $0.key < $1.key }.map { key, value in
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            return URLQueryItem(name: key, value: value.addingPercentEncoding(withAllowedCharacters: allowed))
        }
    }
    return components.url!
}

func validateCredential(_ value: String) throws {
    guard (1...2048).contains(value.utf8.count), value.utf8.allSatisfy({ (0x21...0x7e).contains($0) }) else {
        throw CatalogError.invalidCredential
    }
}


extension TMDBClient {
    /// BunoFlix: a catalog title from a TMDB detail response that was asked
    /// for with `append_to_response=external_ids,images`. Nil without an IMDb ID.
    public static func bunoTitle(detail data: Data, kind: CatalogKind) -> CatalogTitle? {
        guard let row = try? JSONDecoder().decode(ProviderJSON.self, from: data),
              let imdb = row["external_ids"]?["imdb_id"]?.string, imdb.isIMDbID else { return nil }
        var title = parseTitle(row, kind: kind, imdbID: imdb)
        title?.artworkComplete = true
        return title
    }
}
