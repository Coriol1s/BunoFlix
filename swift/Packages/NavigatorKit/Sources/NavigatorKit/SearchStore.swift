import Foundation
import Observation

public enum SearchFilter: String, CaseIterable, Codable, Sendable {
    case all
    case movie
    case series
}

public struct SearchResults: Equatable, Sendable {
    public let term: String
    public let all: [CatalogEntry]
    public var movieCount: Int { all.count { $0.title.kind == .movie } }
    public var seriesCount: Int { all.count { $0.title.kind == .series } }

    public init(term: String, movies: [CatalogEntry] = [], series: [CatalogEntry] = []) {
        self.term = term
        let normalized = Self.normalized(term)
        let mixed = interleave(movies, series)
        // library titles lead: on a Jellyfin client, Search is mostly for
        // finding your own titles. Exact name matches lead within each group.
        func exactFirst(_ entries: [CatalogEntry]) -> [CatalogEntry] {
            guard !normalized.isEmpty else { return entries }
            return entries.filter { Self.normalized($0.title.name) == normalized }
                + entries.filter { Self.normalized($0.title.name) != normalized }
        }
        all = exactFirst(mixed.filter { $0.libraryItemID != nil }) + exactFirst(mixed.filter { $0.libraryItemID == nil })
    }

    public func items(for filter: SearchFilter) -> [CatalogEntry] {
        switch filter {
        case .all: all
        case .movie: all.filter { $0.title.kind == .movie }
        case .series: all.filter { $0.title.kind == .series }
        }
    }

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCompatibilityMapping.lowercased()
    }
}

extension SearchResults {
    /// One kind's Search list: the library's matches first, then the
    /// catalog's other titles. A title on both lists keeps its library item.
    /// It keeps the catalog's card unless Jellyfin is the metadata source,
    /// so its art matches the other cards.
    static func merged(library: [CatalogEntry], catalog: [CatalogEntry], preferLibrary: Bool) -> [CatalogEntry] {
        var catalogByID: [String: CatalogEntry] = [:]
        for entry in catalog where catalogByID[entry.id] == nil { catalogByID[entry.id] = entry }
        let front = library.map { hit -> CatalogEntry in
            guard !preferLibrary, var match = catalogByID[hit.id] else { return hit }
            match.libraryItemID = hit.libraryItemID
            return match
        }
        let shown = Set(front.map(\.id))
        return unique(front + catalog.filter { !shown.contains($0.id) }, by: \.id)
    }
}

/// The Search results so far from the catalog and the library. Each answer
/// publishes the merged list for its kind, so neither side waits on the other.
private actor SearchMerge {
    private let preferLibrary: Bool
    private let onResults: (@Sendable (CatalogKind, [CatalogEntry]) async -> Void)?
    private var library: [CatalogEntry] = []
    private var catalog: [CatalogKind: [CatalogEntry]] = [:]

    init(preferLibrary: Bool, onResults: (@Sendable (CatalogKind, [CatalogEntry]) async -> Void)?) {
        self.preferLibrary = preferLibrary
        self.onResults = onResults
    }

    func setLibrary(_ hits: [CatalogEntry]) async {
        library = hits
        for kind in CatalogKind.allCases { await publish(kind) }
    }

    func setCatalog(_ kind: CatalogKind, _ entries: [CatalogEntry]) async {
        catalog[kind] = entries
        await publish(kind)
    }

    private func publish(_ kind: CatalogKind) async {
        guard let onResults, !Task.isCancelled else { return }
        let merged = SearchResults.merged(library: library.filter { $0.title.kind == kind }, catalog: catalog[kind] ?? [],
                                          preferLibrary: preferLibrary)
        guard !merged.isEmpty else { return }
        await onResults(kind, merged)
    }
}

extension MetadataClient {
    /// Searches the catalog and, when signed in, the Jellyfin library. The
    /// library's matches come first. Search still answers from the library
    /// when the catalog cannot be reached.
    public func searchTitles(query: String, library: JellyfinService? = nil, index: JellyfinLibraryIndex? = nil,
                             onResults: (@Sendable (CatalogKind, [CatalogEntry]) async -> Void)? = nil) async throws -> SearchResults {
        guard let term = query.nonBlank else { return SearchResults(term: "") }
        let preferLibrary = usesLibraryMetadata
        let merge = SearchMerge(preferLibrary: preferLibrary, onResults: onResults)
        async let movies = try? searchKind(.movie, term: term, index: index, merge: merge)
        async let series = try? searchKind(.series, term: term, index: index, merge: merge)
        async let libraryHits: [CatalogEntry]? = {
            guard let library, let hits = try? await library.searchLibrary(term: term, libraryArtwork: preferLibrary) else { return nil }
            await merge.setLibrary(hits)
            return hits
        }()
        async let libraryIndex = index == nil ? try? library?.loadLibraryIndex() : nil
        let (movieTitles, seriesTitles, hits, fetchedIndex) = await (movies, series, libraryHits, libraryIndex)
        try Task.checkCancellation()
        let found = hits ?? []
        guard movieTitles != nil || seriesTitles != nil || !found.isEmpty else { throw CatalogError.unavailable }
        let known = index ?? fetchedIndex
        func list(_ kind: CatalogKind, _ catalog: [CatalogEntry]?) -> [CatalogEntry] {
            SearchResults.merged(library: found.filter { $0.title.kind == kind }, catalog: mapToLibrary(catalog ?? [], index: known),
                                 preferLibrary: preferLibrary)
        }
        return SearchResults(term: term, movies: list(.movie, movieTitles), series: list(.series, seriesTitles))
    }

    private func searchKind(_ kind: CatalogKind, term: String, index: JellyfinLibraryIndex?, merge: SearchMerge) async throws -> [CatalogEntry] {
        let titles = try await search(kind: kind, query: term) { titles in
            guard !Task.isCancelled else { return }
            await merge.setCatalog(kind, titles.map { index?.entry($0) ?? CatalogEntry(title: $0) })
        }
        let entries = titles.map { index?.entry($0) ?? CatalogEntry(title: $0) }
        try Task.checkCancellation()
        if !entries.isEmpty { await merge.setCatalog(kind, entries) }
        return entries
    }
}

@MainActor
@Observable
public final class SearchStore {
    public enum Phase: Equatable, Sendable {
        case idle, loading, results, empty, filteredEmpty, failed
    }

    public private(set) var results = SearchResults(term: "")
    public private(set) var filter: SearchFilter = .all
    public private(set) var phase: Phase = .idle
    public private(set) var error: String?
    public private(set) var discovery: CatalogSection?
    public var items: [CatalogEntry] { phase == .idle ? discovery?.items ?? [] : results.items(for: filter) }

    private var generation = 0
    private var partial: [CatalogKind: [CatalogEntry]] = [:]
    public private(set) var isSearching = false

    public init() {}

    public func loadDiscovery(metadata: MetadataClient = .init(), index: JellyfinLibraryIndex? = nil) async throws {
        let section = try await metadata.searchDiscovery(index: index)
        try Task.checkCancellation()
        discovery = section
    }

    public func selectFilter(_ filter: SearchFilter) {
        self.filter = filter
        if isSearching {
            phase = results.items(for: filter).isEmpty ? .loading : .results
        } else {
            switch phase {
            case .empty, .filteredEmpty, .results: updateResultPhase()
            default: break
            }
        }
    }

    public func search(_ query: String, metadata: MetadataClient = .init(), library: JellyfinService? = nil,
                       index: JellyfinLibraryIndex? = nil) async {
        generation += 1
        let request = generation
        filter = .all
        error = nil
        partial = [:]
        let term = query.nonBlank ?? ""
        results = SearchResults(term: term)
        isSearching = !term.isEmpty
        phase = term.isEmpty ? .idle : .loading
        guard !term.isEmpty else { return }
        defer { if request == generation { isSearching = false } }
        do {
            try await Task.sleep(for: .milliseconds(300))
            guard request == generation else { return }
            let response = try await metadata.searchTitles(query: term, library: library, index: index) { [weak self] kind, entries in
                await self?.publishPartial(kind, entries: entries, term: term, request: request)
            }
            guard request == generation else { return }
            results = response
            updateResultPhase()
        } catch {
            guard request == generation else { return }
            if Task.isCancelled { phase = .idle }
            else {
                self.error = error.localizedDescription
                phase = .failed
            }
        }
    }

    private func publishPartial(_ kind: CatalogKind, entries: [CatalogEntry], term: String, request: Int) {
        guard request == generation else { return }
        partial[kind] = entries
        results = SearchResults(term: term, movies: partial[.movie] ?? [], series: partial[.series] ?? [])
        phase = results.items(for: filter).isEmpty ? .loading : .results
    }

    private func updateResultPhase() {
        phase = results.all.isEmpty ? .empty : results.items(for: filter).isEmpty ? .filteredEmpty : .results
    }
}
