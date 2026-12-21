import Foundation
import Get
import JellyfinAPI

/// `/UserViews` rows, read loosely: the SDK's collection type enum fails
/// the whole list on a type it does not know.
struct LibraryViewRows: Decodable {
    struct Row: Decodable {
        let id: String?
        let name: String?
        let collectionType: String?

        enum CodingKeys: String, CodingKey {
            case id = "Id"
            case name = "Name"
            case collectionType = "CollectionType"
        }
    }

    let items: [Row]?

    enum CodingKeys: String, CodingKey {
        case items = "Items"
    }
}

/// A count-only `/Items` reply.
struct LibraryCount: Decodable {
    let total: Int?

    enum CodingKeys: String, CodingKey {
        case total = "TotalRecordCount"
    }
}

extension JellyfinService: LibraryBrowseSource {
    /// The chips the Library tab offers: the merged "Movies" and "TV shows"
    /// when there are two or more libraries of a kind, then the movie, show
    /// and mixed libraries in the server's order, then the box set libraries.
    public func libraryViews() async throws -> [LibraryView] {
        let request = Request<LibraryViewRows>(path: "/UserViews", query: [("userId", session.userID)])
        let rows = try await client.send(request).value.items ?? []
        return LibraryView.chips(rows.map { (id: $0.id, name: $0.name, collectionType: $0.collectionType) })
    }

    public func libraryPage(_ query: LibraryQuery, startIndex: Int, limit: Int) async throws -> LibraryPage {
        let items = query.pageQuery(userID: session.userID, startIndex: startIndex, limit: limit)
        let request = Request<BaseItemDtoQueryResult>(path: "/Items", query: items.map { ($0.name, $0.value) })
        let result = try await client.send(request).value
        let rows = (result.items ?? []).compactMap { Self.gridItem($0, layout: query.layout) }
        return LibraryPage(items: rows, total: result.totalRecordCount ?? startIndex + rows.count)
    }

    /// How many titles match `query`.
    public func libraryCount(_ query: LibraryQuery, nameLessThan: String? = nil) async throws -> Int {
        let items = query.countQuery(userID: session.userID, nameLessThan: nameLessThan)
        let request = Request<LibraryCount>(path: "/Items", query: items.map { ($0.name, $0.value) })
        return try await client.send(request).value.total ?? 0
    }

    /// The total and one count per letter, six requests at a time.
    public func libraryLetterIndex(_ query: LibraryQuery) async throws -> LibraryLetterIndex {
        try await libraryLetterIndex(query, first: nil)
    }

    /// The counts, vetted, with `first`'s counts in the first wave of
    /// requests. A server that ignores `nameLessThan` returns one number
    /// for every letter, and one that ignores the title sort returns a page
    /// out of order. Either way a jump would land in the wrong place, so
    /// this throws `LibraryLettersUnavailable`.
    public func libraryLetterIndex(_ query: LibraryQuery, first: String?) async throws -> LibraryLetterIndex {
        // the top of the title sort, read beside the counts so the check adds no wait.
        var ascending = query
        ascending.sort = .title
        ascending.order = .ascending
        async let sample = libraryPage(ascending, startIndex: 0, limit: LibraryLetterIndex.sortSampleMinimum * 3)
        let index = try await letterCounts(query, first: first)
        guard index.honorsNameBounds else { throw LibraryLettersUnavailable("The server ignores name bounds.", total: index.total) }
        guard LibraryLetterIndex.sortsByName(try await sample.items.map(\.sortName)) else {
            throw LibraryLettersUnavailable("The server ignores the title sort.", total: index.total)
        }
        return index
    }

    /// The total and one count per letter, six requests at a time. With
    /// `first`, the total and the two counts that place that letter go
    /// first, so a jump to it waits for one wave, not five.
    private func letterCounts(_ query: LibraryQuery, first: String?) async throws -> LibraryLetterIndex {
        let bounds = LibraryLetterIndex.bounds
        let early = first.map(LibraryLetterIndex.boundPositions(for:)) ?? []
        let order = early + bounds.indices.filter { !early.contains($0) }
        // six at a time: enough to finish fast, few enough to leave room for pages.
        let counts = try await withThrowingTaskGroup(of: (Int, Int).self) { group in
            var next = 0
            var results = [Int](repeating: 0, count: bounds.count)
            var total = 0
            group.addTask { (-1, try await self.libraryCount(query)) }
            func add() {
                guard next < order.count else { return }
                let position = order[next]
                next += 1
                group.addTask { (position, try await self.libraryCount(query, nameLessThan: bounds[position])) }
            }
            for _ in 0..<5 { add() }
            for try await (position, count) in group {
                if position < 0 { total = count } else { results[position] = count }
                add()
            }
            return (total, results)
        }
        return LibraryLetterIndex(total: counts.0, before: counts.1)
    }

    /// Genres, years and age ratings in one library, from the legacy
    /// filters call, which lists all three.
    public func libraryFilterOptions(libraryID: String, content: LibraryContent) async throws -> LibraryFilterOptions {
        let types: [BaseItemKind] = switch content {
        case .titles: [.movie, .series]
        case .movies: [.movie]
        case .shows: [.series]
        case .boxSets: [.boxSet]
        }
        // a merged chip has no library, so its choices come from every one.
        let parent = LibraryView.isMergedID(libraryID) ? nil : libraryID
        let parameters = Paths.GetQueryFiltersLegacyParameters(userID: session.userID, parentID: parent, includeItemTypes: types)
        let filters = try await client.send(Paths.getQueryFiltersLegacy(parameters: parameters)).value
        return LibraryFilterOptions(genres: filters.genres ?? [], years: filters.years ?? [], officialRatings: filters.officialRatings ?? [])
    }

    public func libraryServerVersion() async throws -> String? {
        try await client.send(Paths.getPublicSystemInfo).value.version
    }

    public func libraryImageURL(_ image: ImageRef, maxWidth: Int, quality: Int) -> URL? {
        imageURL(image, maxWidth: maxWidth, quality: quality)
    }

    /// A page row as a grid cell. Landscape art is the thumb, else the
    /// backdrop, else the poster.
    static func gridItem(_ dto: BaseItemDto, layout: LibraryLayout) -> LibraryGridItem? {
        guard let id = dto.id, let name = dto.name?.nonBlank else { return nil }
        // a box set is a cell of its own: it opens a page of its titles, so it takes the movie kind only to have one.
        let boxSet = dto.type == .boxSet
        guard let kind = boxSet ? .movie : dto.catalogKind else { return nil }
        let primary = dto.imageTags?["Primary"].map { ImageRef(itemID: id, kind: .primary, tag: $0) }
        let image: ImageRef? = switch layout {
        case .posters, .list: primary
        case .landscape:
            dto.imageTags?["Thumb"].map { ImageRef(itemID: id, kind: .thumb, tag: $0) }
                ?? dto.backdropImageTags?.first.map { ImageRef(itemID: id, kind: .backdrop, tag: $0) }
                ?? primary
        }
        let user = dto.userData
        let position = user?.playbackPositionTicks ?? 0
        return LibraryGridItem(
            id: id, kind: kind, name: name, sortName: dto.sortName,
            year: dto.productionYear,
            runtimeMinutes: dto.runTimeTicks.map { $0 / 600_000_000 },
            communityRating: dto.communityRating.map(Double.init),
            officialRating: dto.officialRating,
            imdbID: dto.imdbID,
            image: image,
            isPlayed: user?.isPlayed ?? false,
            // a show reports how much of it is watched; only a started movie shows a bar.
            progress: kind == .movie && position > 0 ? user?.playedPercentage.map { $0 / 100 } : nil,
            runTimeTicks: dto.runTimeTicks.map(Int64.init),
            positionTicks: position > 0 ? Int64(position) : nil,
            isBoxSet: boxSet,
            titleCount: boxSet ? dto.childCount : nil
        )
    }

    /// The title page entry for a grid item, as Search builds one for a
    /// library match: the catalog's art by IMDb ID, or the server's own
    /// with Jellyfin as the metadata source or no IMDb ID.
    public func catalogEntry(for item: LibraryGridItem, libraryArtwork: Bool) -> CatalogEntry {
        var title = CatalogTitle(id: item.imdbID ?? item.id, kind: item.kind, name: item.name)
        if let imdb = item.imdbID, !libraryArtwork {
            title.poster = metahubArtwork("poster", size: "small", id: imdb)
            title.backdrop = metahubArtwork("background", id: imdb)
            title.logo = metahubArtwork("logo", id: imdb)
        } else if let image = item.image, image.kind == .primary {
            title.poster = imageURL(image, maxWidth: 780)
        }
        title.year = item.year
        title.releaseInfo = item.year.map(String.init)
        title.certification = item.officialRating
        return CatalogEntry(title: title, libraryItemID: item.id)
    }
}
