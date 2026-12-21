import Foundation

public struct MetadataClient: Sendable {
    public let cinemeta: CinemetaClient
    private let preferences: MetadataPreferences
    private let session: URLSession
    private let http: CatalogHTTP
    private let cache: StartupCache?
    private let details: TitleDetailCache?
    private let cards: CardArtworkCache
    public let titleRevision: Int
    public let tmdbRevision: Int

    /// `details` and `cards` default to the app-wide memory caches only
    /// when a disk cache is given, so tests stay isolated.
    public init(preferences: MetadataPreferences = .init(), session: URLSession? = nil,
                cache: StartupCache? = nil, titleRevision: Int = 0, tmdbRevision: Int = 0,
                details: TitleDetailCache? = nil, cards: CardArtworkCache? = nil) {
        self.preferences = MetadataPreferences(provider: preferences.provider, tmdbToken: preferences.tmdbToken, mdbListKey: preferences.mdbListKey)
        self.session = session ?? CatalogHTTP.providerSession
        self.cache = cache
        self.titleRevision = titleRevision
        self.tmdbRevision = tmdbRevision
        self.details = details ?? (cache == nil ? nil : .shared)
        self.cards = cards ?? (cache == nil ? CardArtworkCache(file: nil) : .shared)
        cinemeta = CinemetaClient(session: session)
        http = CatalogHTTP(session: session ?? CatalogHTTP.providerSession)
    }

    /// Library titles read the server's details and artwork (see
    /// `MetadataPreferences.usesLibraryMetadata`).
    public var usesLibraryMetadata: Bool { preferences.usesLibraryMetadata }

    private var tmdb: TMDBClient? { preferences.tmdbToken.map { TMDBClient(token: $0, session: session) } }
    private var selectedTMDB: TMDBClient? { preferences.provider == .tmdb ? tmdb : nil }

    /// The provider copy already in memory, without waiting, so a view
    /// made again draws it on its first frame.
    public func memoryTitle(kind: CatalogKind, imdbID: String) -> CatalogTitle? {
        details?.cached(kind: kind, id: imdbID, revision: titleRevision)
    }

    public func cachedTitle(kind: CatalogKind, imdbID: String) async -> CatalogTitle? {
        guard imdbID.isIMDbID else { return nil }
        if let memory = memoryTitle(kind: kind, imdbID: imdbID) { return memory }
        let saved = await cache?.title(imdbID: imdbID, kind: kind, titleRevision: titleRevision)
        if let saved { details?.put(saved, revision: titleRevision) }
        return saved
    }

    public func title(kind: CatalogKind, imdbID: String) async throws -> CatalogTitle {
        // a library title with no IMDb ID has nothing to look up in the catalog.
        guard imdbID.isIMDbID else { throw CatalogError.unavailable }
        do {
            let fresh = try await fetchTitle(kind: kind, imdbID: imdbID)
            let cached = await cachedTitle(kind: kind, imdbID: imdbID)
            let title = CatalogTitle.merge(cached, fresh) ?? fresh
            try Task.checkCancellation()
            details?.put(title, revision: titleRevision)
            try? await cache?.saveTitle(title, titleRevision: titleRevision)
            return title
        } catch {
            try Task.checkCancellation()
            if let cached = await cachedTitle(kind: kind, imdbID: imdbID) { return cached }
            throw error
        }
    }

    private func fetchTitle(kind: CatalogKind, imdbID: String) async throws -> CatalogTitle {
        guard let selectedTMDB else { return try await cinemeta.title(kind: kind, imdbID: imdbID) }
        async let publicTitle = try? cinemeta.title(kind: kind, imdbID: imdbID)
        async let tmdbTitle = try? selectedTMDB.title(kind: kind, imdbID: imdbID)
        let (base, detail) = await (publicTitle, tmdbTitle)
        try Task.checkCancellation()
        guard var merged = CatalogTitle.merge(base, detail) else { throw CatalogError.unavailable }
        let names = unique((merged.castNames ?? []) + (base?.castNames ?? []), by: { $0 })
        if !names.isEmpty { merged.castNames = names }
        return merged
    }

    public func search(kind: CatalogKind, query: String, onResults: (@Sendable ([CatalogTitle]) async -> Void)? = nil) async throws -> [CatalogTitle] {
        if let selectedTMDB { return try await selectedTMDB.search(kind: kind, query: query, onResults: onResults) }
        return try await cinemeta.catalog(kind: kind, query: query)
    }

    public func related(to title: CatalogTitle, limit: Int = 12) async throws -> [CatalogTitle] {
        guard limit > 0 else { return [] }
        if let selectedTMDB {
            let results = try? await selectedTMDB.recommendations(for: title, limit: limit)
            try Task.checkCancellation()
            if let results, !results.isEmpty { return results }
        }
        let results = try await cinemeta.catalog(kind: title.kind, limit: .max)
        return Array(results.filter { $0.id != title.id }.prefix(limit))
    }

    /// Whether `cardArtwork(for:)` can find art: it needs a TMDB token.
    public var findsCardArtwork: Bool { tmdb != nil }

    /// A textless poster and logo for a poster card whose title has none,
    /// such as a Cinemeta title. Empty without a TMDB token.
    public func cardArtwork(for title: CatalogTitle) async throws -> CardArtwork {
        guard let tmdb else { return CardArtwork() }
        return try await tmdb.cardArtwork(kind: title.kind, imdbID: title.id, tmdbID: title.tmdbID)
    }

    /// Whether a poster card for `title` looks its art up: TMDB titles
    /// already carry their textless art.
    public static func needsCardArtwork(_ title: CatalogTitle) -> Bool {
        title.artworkComplete != true && title.textlessPoster == nil && title.textlessBackdrop == nil && title.id.isIMDbID
    }

    public func cardArtworkKey(for title: CatalogTitle) -> String {
        CardArtworkCache.key(kind: title.kind, id: title.id, tmdbRevision: tmdbRevision)
    }

    /// The card art already found for `title`, without waiting.
    public func cachedCardArtwork(for title: CatalogTitle) -> CardArtwork? {
        cards.cached(cardArtworkKey(for: title))
    }

    /// The card art for `title`, from the shared cache or one shared lookup.
    public func sharedCardArtwork(for title: CatalogTitle) async -> CardArtwork? {
        guard findsCardArtwork else { return nil }
        return await cards.artwork(key: cardArtworkKey(for: title)) { [self] in try? await cardArtwork(for: title) }
    }

    static let cardArtworkWidth = 8

    /// Looks up the card art of every title that needs it, in order, with
    /// at most eight lookups in flight (TMDB allows about 40 a second, and
    /// each lookup is one or two requests). Titles already found or in
    /// flight are skipped. A lookup this starts finishes even when the
    /// caller stops waiting.
    public func prefetchCardArtwork(_ titles: [CatalogTitle]) async {
        guard findsCardArtwork else { return }
        await cards.restore()
        var seen = Set<String>()
        let wanted = titles.filter {
            Self.needsCardArtwork($0) && seen.insert(cardArtworkKey(for: $0)).inserted && cachedCardArtwork(for: $0) == nil
        }
        guard !wanted.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            var queue = wanted.makeIterator()
            for _ in 0..<Self.cardArtworkWidth {
                guard let title = queue.next() else { break }
                group.addTask { _ = await sharedCardArtwork(for: title) }
            }
            for await _ in group {
                guard !Task.isCancelled, let title = queue.next() else { continue }
                group.addTask { _ = await sharedCardArtwork(for: title) }
            }
        }
    }

    /// Reads the card art saved on disk, once per launch.
    public func restoreCardArtwork() async {
        await cards.restore()
    }

    public func movieCollection(for title: CatalogTitle) async throws -> MovieCollection? {
        try await tmdb?.movieCollection(for: title)
    }

    /// The title's TMDB ID: the one it carries, else a lookup by its IMDb
    /// ID. Nil without a TMDB token or when TMDB does not know the title.
    public func tmdbID(for title: CatalogTitle) async -> Int? {
        if let id = title.tmdbID, id > 0 { return id }
        if title.id.hasPrefix("tmdb:"), let id = Int(title.id.dropFirst(5)), id > 0 { return id }
        guard let tmdb else { return nil }
        return try? await tmdb.numericID(for: title)
    }

    public func seriesCast(tmdbID: Int) async throws -> [TitlePerson] {
        try await selectedTMDB?.seriesCast(tmdbID: tmdbID) ?? []
    }

    public func seasonFacts(tmdbID: Int, season: Int) async throws -> [Int: EpisodeMetadata] {
        try await selectedTMDB?.seasonFacts(tmdbID: tmdbID, season: season) ?? [:]
    }

    public func validateTMDBToken() async throws {
        try await tmdb?.validateToken()
    }

    public func validateMDBListKey() async throws {
        guard let key = preferences.mdbListKey else { return }
        try validateCredential(key)
        do {
            let result = try await mdblist("user", key: key)
            guard result.object != nil, result["error"] == nil || result["error"]?.isNull == true || result["error"]?.boolean == false,
                  result["success"]?.boolean != false else { throw CatalogError.rejectedCredential }
        } catch CatalogError.httpStatus(let status) where [400, 401, 403].contains(status) {
            throw CatalogError.rejectedCredential
        }
    }

    public func rottenTomatoesRating(kind: CatalogKind, imdbID: String) async throws -> Int? {
        guard imdbID.isIMDbID, let key = preferences.mdbListKey else { return nil }
        let type = kind == .movie ? "movie" : "show"
        let result: ProviderJSON
        do {
            result = try await mdblist("imdb/\(type)/\(imdbID)", key: key)
        } catch CatalogError.httpStatus(404) { return nil }
        guard result["type"]?.string == type, result["ids"]?["imdb"]?.string == imdbID else { return nil }
        let score = result["ratings"]?.rows.first { $0["source"]?.string == "tomatoes" }?["value"]?.integer
        return score.flatMap { (0...100).contains($0) ? $0 : nil }
    }

    private func mdblist(_ path: String, key: String) async throws -> ProviderJSON {
        try await http.json(providerURL(base: "https://api.mdblist.com", path: path, query: ["apikey": key]), timeout: 4)
    }

    public func discoverySections() async throws -> [CatalogSection] {
        let sections = await tmdbDiscoverySections()
        try Task.checkCancellation()
        return sections.isEmpty ? try await publicCatalogs(limit: 20) : sections
    }

    private func tmdbDiscoverySections() async -> [CatalogSection] {
        guard let selectedTMDB else { return [] }
        return await withTaskGroup(of: (Int, CatalogSection?).self) { group in
            for (index, feed) in TMDBClient.Feed.allCases.enumerated() {
                group.addTask { (index, try? await selectedTMDB.discovery(feed)) }
            }
            return await group.reduce(into: []) { $0.append($1) }.sorted { $0.0 < $1.0 }.compactMap(\.1)
        }.filter { !$0.items.isEmpty }
    }

    public func searchDiscovery(index: JellyfinLibraryIndex? = nil) async throws -> CatalogSection? {
        if let selectedTMDB {
            let trending = try? await selectedTMDB.discovery(.trendingMovies)
            try Task.checkCancellation()
            if let trending, !trending.items.isEmpty {
                return CatalogSection(id: trending.id, name: trending.name, items: Array(mapToLibrary(trending.items, index: index).prefix(12)))
            }
        }
        let movies = try await cinemeta.catalog(kind: .movie, limit: 12)
        guard !movies.isEmpty else { return nil }
        return CatalogSection(id: "cinemeta-movie", name: "Popular movies", items: movies.map { index?.entry($0) ?? CatalogEntry(title: $0) })
    }

    public func loadPublicHome(today: Date = .now) async throws -> LibraryHomeContent {
        async let catalogs = try? publicCatalogs(limit: .max)
        async let discovery = tmdbDiscoverySections()
        let date = today.ISO8601Format(.iso8601.year().month().day().dateSeparator(.dash))
        var featured: [CatalogEntry] = []
        if let selectedTMDB {
            async let movies = try? selectedTMDB.featured(kind: .movie, today: date)
            async let shows = try? selectedTMDB.featured(kind: .series, today: date)
            featured = Array(await interleave(movies ?? [], shows ?? []).prefix(HomeLayout.heroLimit)).map { CatalogEntry(title: $0) }
        }
        let cinemetaSections = await catalogs ?? []
        if featured.isEmpty { featured = Self.cinemetaFeatured(cinemetaSections, today: date) }
        let sections = await discovery
        let rows = sections.isEmpty ? cinemetaSections.map {
            CatalogSection(id: $0.id, name: $0.name, items: Array($0.items.prefix(20)))
        } : sections
        try Task.checkCancellation()
        if featured.isEmpty && rows.isEmpty { throw CatalogError.unavailable }
        return LibraryHomeContent(featured: featured, sections: rows)
    }

    static func cinemetaFeatured(_ sections: [CatalogSection], today: String) -> [CatalogEntry] {
        let eligible = sections.map { section in
            section.items.compactMap { entry -> CatalogEntry? in
                var entry = entry
                guard entry.title.backdrop != nil, validRating(entry.title.imdbRating) != nil,
                      hasPremiered(entry.title.releaseDate ?? entry.title.releaseInfo, today: today) else { return nil }
                entry.title.logo = entry.title.logo ?? metahubArtwork("logo", id: entry.title.id)
                return entry
            }
        }
        return Array(interleave(eligible[safe: 0] ?? [], eligible[safe: 1] ?? []).prefix(HomeLayout.heroLimit))
    }

    private func publicCatalogs(limit: Int) async throws -> [CatalogSection] {
        async let movies = try? cinemeta.catalog(kind: .movie, limit: limit)
        async let shows = try? cinemeta.catalog(kind: .series, limit: limit)
        let rows = await [
            CatalogSection(id: "cinemeta-movie", name: "Popular movies", items: (movies ?? []).map { CatalogEntry(title: $0) }),
            CatalogSection(id: "cinemeta-series", name: "Popular TV shows", items: (shows ?? []).map { CatalogEntry(title: $0) }),
        ].filter { !$0.items.isEmpty }
        try Task.checkCancellation()
        guard !rows.isEmpty else { throw CatalogError.unavailable }
        return rows
    }
}

func hasPremiered(_ released: String?, today: String) -> Bool {
    guard let date = released.map({ String($0.prefix(10)) }),
          date.range(of: #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z"#, options: .regularExpression) != nil,
          date <= today else { return false }
    let format = Date.ISO8601FormatStyle.iso8601.year().month().day().dateSeparator(.dash)
    guard let parsed = try? format.parse(date) else { return false }
    return parsed.ISO8601Format(format) == date
}

func interleave<Element>(_ first: [Element], _ second: [Element]) -> [Element] {
    (0..<max(first.count, second.count)).flatMap { [first[safe: $0], second[safe: $0]].compactMap { $0 } }
}

func mapToLibrary(_ entries: [CatalogEntry], index: JellyfinLibraryIndex?) -> [CatalogEntry] {
    guard let index else { return entries }
    // the index holds IMDb IDs only; a library title without one keeps its item.
    return entries.map { entry in entry.title.id.isIMDbID ? index.entry(entry.title) : entry }
}
