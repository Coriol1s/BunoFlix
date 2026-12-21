import Foundation
@testable import NavigatorKit
import Testing

struct StartupCacheTests {
    @Test func homeRoundTripExpiresAndDoesNotCrossAccountsOrProviderRevisions() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = StartupCache(directory: directory)
        let url = try #require(URL(string: "https://library.example.test/jellyfin"))
        func scope(_ user: String) -> StartupCache.Scope {
            StartupCache.Scope(session: StoredSession(server: url, serverName: nil, userID: user, userName: user,
                                                      accessToken: "secret-must-not-be-persisted", deviceID: "device"))
        }
        let time = Date(timeIntervalSince1970: 100_000)
        let title = CatalogTitle(id: "tt1", kind: .movie, name: "Title")
        let entry = CatalogEntry(title: title, libraryItemID: "library-id")
        let item = MediaItem(id: "library-id", kind: .movie, name: "Title", playbackPositionTicks: 1_000_000_000,
                             backdrop: ImageRef(itemID: "library-id", kind: .backdrop, tag: "art"))
        let resume = ContinueWatchingEntry(entry: entry, playableItem: item, coordinates: nil, state: .resume,
                                           positionSeconds: 100, durationSeconds: 600)
        let index = JellyfinLibraryIndex(movies: ["tt1": "library-id"], updatedAt: time)
        let content = LibraryHomeContent(featured: [entry], continueWatching: [resume], index: index)
        try await cache.saveHome(content, scope: scope("A"), titleRevision: 2, now: time)
        let reopened = StartupCache(directory: directory)
        #expect(await reopened.home(scope: scope("A"), titleRevision: 2, now: time) == content)
        #expect(await reopened.home(scope: scope("B"), titleRevision: 2, now: time) == nil)
        #expect(await reopened.home(scope: .publicDiscovery, titleRevision: 2, now: time) == nil)
        #expect(await reopened.home(scope: scope("A"), titleRevision: 1, now: time) == nil)
        #expect(await reopened.home(scope: scope("A"), titleRevision: 2, now: time + StartupCache.maxAge) == nil)
        #expect(await reopened.home(scope: scope("A"), titleRevision: 2, now: time - 61) == nil)
        let file = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        let saved = try String(contentsOf: file, encoding: .utf8)
        #expect(!saved.contains("secret-must-not-be-persisted"))
        try Data("broken JSON".utf8).write(to: file)
        #expect(await reopened.home(scope: scope("A"), titleRevision: 2, now: time) == nil)
        try await cache.clearHome(scope: scope("A"))
        #expect(!FileManager.default.fileExists(atPath: file.path()))
    }

    @Test func titleRoundTripMergesSummaryAndBoundsRetention() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = StartupCache(directory: directory)
        let time = Date(timeIntervalSince1970: 100_000)
        var summary = CatalogTitle(id: "tt0", kind: .movie, name: "Initial")
        summary.logo = metahubArtwork("logo", id: summary.id)
        try await cache.saveTitle(summary, titleRevision: 5, now: time)
        let detail = CatalogTitle(id: summary.id, kind: .movie, name: "Updated")
        try await cache.saveTitle(detail, titleRevision: 5, now: time + 1)
        let restored = await cache.title(imdbID: "tt0", kind: .movie, titleRevision: 5, now: time + 2)
        #expect(restored?.name == "Updated")
        #expect(restored?.logo == summary.logo)
        #expect(await cache.title(imdbID: "tt0", kind: .movie, titleRevision: 6, now: time + 2) == nil)
        // a fresh instance reads what the first one wrote, not only its memory copy.
        let reopened = StartupCache(directory: directory)
        #expect(await reopened.title(imdbID: "tt0", kind: .movie, titleRevision: 5, now: time + 2)?.name == "Updated")
        for number in 1...StartupCache.maxTitles {
            try await cache.saveTitle(.init(id: "tt\(number)", kind: .movie, name: "Movie"), titleRevision: 5, now: time + 2)
        }
        #expect(await cache.title(imdbID: "tt0", kind: .movie, titleRevision: 5, now: time + 2) == nil)
        #expect(await cache.title(imdbID: "tt\(StartupCache.maxTitles)", kind: .movie, titleRevision: 5, now: time + 2) != nil)
    }

    @Test func libraryTitleRoundTripStaysInItsAccountAndRevision() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = StartupCache(directory: directory)
        let url = try #require(URL(string: "https://library.example.test/jellyfin"))
        func scope(_ user: String) -> StartupCache.Scope {
            StartupCache.Scope(session: StoredSession(server: url, serverName: nil, userID: user, userName: user,
                                                      accessToken: "secret-must-not-be-persisted", deviceID: "device"))
        }
        let time = Date(timeIntervalSince1970: 100_000)
        let item = MediaItem(id: "show-id", kind: .series, name: "Show")
        let details = TitleDetails(catalog: CatalogTitle(id: "tt1", kind: .series, name: "Show"), item: item)
        let snapshot = LibraryTitleSnapshot(details: details)
        try await cache.saveLibraryTitle(snapshot, id: "show-id", scope: scope("A"), titleRevision: 3, now: time)
        let reopened = StartupCache(directory: directory)
        #expect(await reopened.libraryTitle(id: "show-id", scope: scope("A"), titleRevision: 3, now: time) == snapshot)
        #expect(await reopened.libraryTitle(id: "other-id", scope: scope("A"), titleRevision: 3, now: time) == nil)
        #expect(await reopened.libraryTitle(id: "show-id", scope: scope("B"), titleRevision: 3, now: time) == nil)
        #expect(await reopened.libraryTitle(id: "show-id", scope: scope("A"), titleRevision: 2, now: time) == nil)
        #expect(await reopened.libraryTitle(id: "show-id", scope: scope("A"), titleRevision: 3,
                                            now: time + StartupCache.maxAge) == nil)
        let file = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        #expect(!(try String(contentsOf: file, encoding: .utf8)).contains("secret-must-not-be-persisted"))
    }
}
