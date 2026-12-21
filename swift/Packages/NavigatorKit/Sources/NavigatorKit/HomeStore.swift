import Foundation
import Observation

@MainActor
@Observable
public final class HomeStore {
    public private(set) var content: LibraryHomeContent?
    public private(set) var isRefreshing = false
    public private(set) var error: String?

    /// BunoFlix: rows built outside the library (recommendations, moods,
    /// Trakt). They load after the library rows publish, so Home never waits
    /// on them, and their ids start with `buno:`.
    public static var extraSections: (@MainActor @Sendable (JellyfinService, JellyfinLibraryIndex?) async -> [CatalogSection])?

    /// Asks for the BunoFlix rows again, as after a mood change.
    public func refreshExtraSections() {
        guard let library, let extra = Self.extraSections else { return }
        let request = generation
        let index = content?.index
        Task { [weak self] in
            let rows = await extra(library, index)
            guard let self, self.isActive, self.generation == request, var current = self.content else { return }
            current.sections = rows + current.sections.filter { !$0.id.hasPrefix("buno:") }
            self.content = current
            await self.persist()
        }
    }

    private let cache: StartupCache
    private let library: JellyfinService?
    private let scope: StartupCache.Scope
    private let metadata: MetadataClient
    private let titleRevision: Int
    private let includeNextUp: Bool
    private let libraryOnly: Bool
    private var generation = 0
    private var hiddenEpisodeIDs: [String] = []
    private var updatedAt: Date?
    private var isActive = true

    public init(library: JellyfinService? = nil, metadata: MetadataClient = .init(), titleRevision: Int = 0,
                cache: StartupCache = .shared, includeNextUp: Bool = true, libraryOnly: Bool = true) {
        self.library = library
        self.metadata = metadata
        self.titleRevision = titleRevision
        self.cache = cache
        self.includeNextUp = includeNextUp
        self.libraryOnly = libraryOnly
        scope = library.map { StartupCache.Scope(session: $0.session) } ?? .publicDiscovery
    }

    /// Publishes the disk snapshot before any network work.
    public func restore() async {
        guard isActive, content == nil,
              let cached = await cache.homeRecord(scope: scope, titleRevision: titleRevision),
              // Rows saved under the other catalog setting are not this Home.
              (cached.libraryOnly ?? true) == libraryOnly || library == nil,
              isActive, content == nil else { return }
        var restored = cached.content
        if !includeNextUp { restored.continueWatching.removeAll { $0.state == .nextUp } }
        // the saved card art and provider copies go into memory before the
        // rows publish, so the first frame draws composed posters and the
        // provider's hero art, not the summary's and then a swap.
        await metadata.restoreCardArtwork()
        for title in providerTitles(restored) {
            _ = await metadata.cachedTitle(kind: title.kind, imdbID: title.id)
        }
        guard isActive, content == nil else { return }
        hiddenEpisodeIDs = cached.hiddenEpisodeIDs
        updatedAt = cached.updatedAt
        content = restored
    }

    /// The hero and Continue Watching titles that load the provider's copy
    /// (see `loadHomeDetail`). With Jellyfin as the source, library titles
    /// keep the server's copy.
    private func providerTitles(_ content: LibraryHomeContent) -> [CatalogTitle] {
        let shown = content.featured + content.continueWatching.map(\.entry)
        return shown.filter { !(metadata.usesLibraryMetadata && $0.libraryItemID != nil) }.map(\.title)
    }

    /// Titles whose poster cards look up card art, most visible first: the
    /// first eight of every row, then the rest. Library rows drawn with the
    /// server's art are skipped (HomeView's `showsServerArtwork`).
    nonisolated static func cardArtworkTitles(_ content: LibraryHomeContent, usesLibraryMetadata: Bool,
                                              visible: Int = 8) -> (first: [CatalogTitle], rest: [CatalogTitle]) {
        let rows = content.sections
            .filter { !($0.id.hasPrefix("jellyfin:") && usesLibraryMetadata) }
            .map { $0.items.map(\.title) }
        return (rows.flatMap { $0.prefix(visible) }, rows.flatMap { $0.dropFirst(visible) })
    }

    /// Finds the card art for the new rows before they publish, so cards
    /// draw composed from their first frame. Waits for the visible titles
    /// up to `deadline`; the rest keep loading into the shared cache.
    private func prefetchCardArtwork(_ content: LibraryHomeContent, deadline: Duration) async {
        guard metadata.findsCardArtwork else { return }
        let (first, rest) = Self.cardArtworkTitles(content, usesLibraryMetadata: metadata.usesLibraryMetadata)
        let metadata = metadata
        let visible = Task { await metadata.prefetchCardArtwork(first) }
        // unstructured, so the rows below the fold fill after this returns.
        Task { await visible.value; await metadata.prefetchCardArtwork(rest) }
        await TaskDeadline.wait(for: visible, within: deadline)
    }

    public func load(force: Bool = false) async {
        guard isActive else { return }
        await restore()
        if !force, let updatedAt, updatedAt.timeIntervalSinceNow > (library == nil ? -300 : -60) {
            // a recent snapshot skips the network, but rows saved before
            // their card art was found still fill it in now.
            if let content { Task { await prefetchCardArtwork(content, deadline: .zero) } }
            return
        }
        await refresh()
    }

    public func refresh() async {
        guard isActive, !isRefreshing else { return }
        generation += 1
        let request = generation
        isRefreshing = true
        error = nil
        defer { if generation == request { isRefreshing = false } }
        do {
            var result = if let library {
                try await library.loadLibraryHome(metadata: metadata, cached: content, includeNextUp: includeNextUp,
                                                  libraryOnly: libraryOnly)
            } else {
                try await metadata.loadPublicHome()
            }
            try Task.checkCancellation()
            guard isActive, generation == request else { return }
            // with cached rows on screen there is time to wait; on a first
            // launch the skeleton should not hang on slow lookups.
            await prefetchCardArtwork(result, deadline: content == nil ? .milliseconds(1500) : .seconds(4))
            try Task.checkCancellation()
            guard isActive, generation == request else { return }
            let resumed = Set(result.continueWatching.filter { $0.state == .resume }.map(\.playableItem.id))
            hiddenEpisodeIDs.removeAll { resumed.contains($0) }
            result.continueWatching.removeAll { $0.state == .nextUp && hiddenEpisodeIDs.contains($0.playableItem.id) }
            // the BunoFlix rows on screen stay until their fresh copy arrives.
            result.sections = (content?.sections.filter { $0.id.hasPrefix("buno:") } ?? []) + result.sections
            content = result
            updatedAt = .now
            await persist()
            refreshExtraSections()
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    public func removeFromContinueWatching(_ entry: ContinueWatchingEntry) async throws {
        guard isActive, let library else { return }
        let request = generation
        _ = try await library.removeFromContinueWatching(itemID: entry.playableItem.id)
        guard isActive else { return }
        if entry.playableItem.kind == .episode, !hiddenEpisodeIDs.contains(entry.playableItem.id) {
            hiddenEpisodeIDs = Array((hiddenEpisodeIDs + [entry.playableItem.id]).suffix(96))
        }
        await remove(entry, since: request)
    }

    public func markPlayed(_ entry: ContinueWatchingEntry) async throws {
        guard isActive, let library else { return }
        let request = generation
        try await library.setPlayed(true, itemID: entry.playableItem.id)
        guard isActive else { return }
        await remove(entry, since: request)
    }

    private func remove(_ entry: ContinueWatchingEntry, since request: Int) async {
        // An in-flight refresh may have fetched the old resume list.
        if isRefreshing || generation != request {
            generation += 1
            isRefreshing = false
        }
        content?.continueWatching.removeAll { $0.id == entry.id }
        await persist()
    }

    /// Call when a new store replaces this one. Its cache stays, and an
    /// in-flight refresh cannot publish or save.
    public func retire() {
        isActive = false
        generation += 1
        isRefreshing = false
    }

    /// Call when the account signs out. An in-flight refresh cannot restore its data.
    public func clear() async {
        isActive = false
        generation += 1
        isRefreshing = false
        content = nil
        error = nil
        updatedAt = nil
        hiddenEpisodeIDs = []
        try? await cache.clearHome(scope: scope)
    }

    private func persist() async {
        guard let content else { return }
        try? await cache.saveHomeRecord(.init(scope: scope, revision: titleRevision, updatedAt: updatedAt ?? .now,
                                              content: content, hiddenEpisodeIDs: hiddenEpisodeIDs, libraryOnly: libraryOnly))
    }
}
