import Foundation
import NavigatorKit
import Testing

@Suite(.enabled(if: ProcessInfo.processInfo.environment["NAVIGATOR_LIVE_DEMO"] == "1"))
struct LiveDataTests {
    @Test func readsLibraryDetailsSeriesAndVersions() async throws {
        let session = try await JellyfinService.signIn(address: "demo.jellyfin.org/stable", username: "demo", password: "",
                                                     deviceID: "navigator-live-data-tests", clientInfo: liveClient)
        let service = JellyfinService(session: session, clientInfo: liveClient)
        let index = try await service.loadLibraryIndex()
        let resume = try await service.loadContinueWatching(index: index)
        #expect(resume.count <= 24)

        let home = try await service.loadHome()
        let movie = try #require(home.recentMovies.first)
        let details = try await service.loadTitleDetails(id: movie.id)
        #expect(details.item.kind == .movie)
        let media = try await service.loadMediaSources(for: details.item)
        #expect(!media.sources.isEmpty)
        #expect(media.sources.allSatisfy { $0.itemID == movie.id })
        _ = try await service.loadRelatedItems(id: movie.id)

        let series = try #require(home.recentShows.first)
        let seasons = try await service.loadSeasons(seriesID: series.id)
        let season = try #require(seasons.first)
        let episodes = try await service.loadEpisodes(seriesID: series.id, season: season.number)
        #expect(!episodes.isEmpty)
        #expect(episodes.allSatisfy { $0.coordinates.season == season.number })
        _ = try await service.loadNextUpEpisode(seriesID: series.id)
    }

    /// The Continue Watching card's Remove action, end to end on the demo
    /// server only: it saves a position if the demo user has none, then
    /// removes the first resume card and checks the server no longer lists it.
    @MainActor
    @Test func continueWatchingRemoveClearsTheResumeCard() async throws {
        let session = try await JellyfinService.signIn(address: "demo.jellyfin.org/stable", username: "demo", password: "",
                                                     deviceID: "navigator-live-data-tests", clientInfo: liveClient)
        let service = JellyfinService(session: session, clientInfo: liveClient)
        let directory = FileManager.default.temporaryDirectory.appending(path: "navigator-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HomeStore(library: service, cache: StartupCache(directory: directory), includeNextUp: false)
        await store.load(force: true)
        var resume = store.content?.continueWatching.filter { $0.state == .resume } ?? []
        if resume.isEmpty {
            let featured = try #require(store.content?.featured.first { $0.title.kind == .movie && $0.libraryItemID != nil })
            let item = MediaItem(id: try #require(featured.libraryItemID), kind: .movie, name: featured.title.name)
            let playback = try await service.playbackSession(for: item, client: .avPlayer)
            try await service.reportPlayback(.start, session: playback, positionSeconds: 300, isPaused: true)
            try await service.reportPlayback(.stop, session: playback, positionSeconds: 300, isPaused: true)
            await store.refresh()
            resume = store.content?.continueWatching.filter { $0.state == .resume } ?? []
        }
        let entry = try #require(resume.first)
        try await store.removeFromContinueWatching(entry)
        #expect(store.content?.continueWatching.contains { $0.id == entry.id } == false)
        let index = try await service.loadLibraryIndex()
        let server = try await service.loadContinueWatching(index: index, includeNextUp: false)
        #expect(!server.contains { $0.playableItem.id == entry.playableItem.id })
    }
}

/// Reads the owner's test server. Set NAVIGATOR_LIVE_OWNER=1 and pass the
/// server in NAVIGATOR_OWNER_ADDRESS, NAVIGATOR_OWNER_USER and
/// NAVIGATOR_OWNER_PASSWORD_FILE. Keep these values out of the repository.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NAVIGATOR_LIVE_OWNER"] == "1" &&
    ProcessInfo.processInfo.environment["NAVIGATOR_OWNER_ADDRESS"] != nil &&
    ProcessInfo.processInfo.environment["NAVIGATOR_OWNER_USER"] != nil &&
    ProcessInfo.processInfo.environment["NAVIGATOR_OWNER_PASSWORD_FILE"] != nil))
struct LiveOwnerDataTests {
    @Test func readsF1VersionsAndSeveranceEpisodes() async throws {
        let file = try #require(ProcessInfo.processInfo.environment["NAVIGATOR_OWNER_PASSWORD_FILE"])
        let password = try String(contentsOf: URL(filePath: file), encoding: .utf8).trimmingCharacters(in: .newlines)
        let environment = ProcessInfo.processInfo.environment
        let address = try #require(environment["NAVIGATOR_OWNER_ADDRESS"])
        let user = try #require(environment["NAVIGATOR_OWNER_USER"])
        let session = try await JellyfinService.signIn(address: address,
                                                     username: user, password: password, deviceID: "navigator-owner-data-tests", clientInfo: liveClient)
        let service = JellyfinService(session: session, clientInfo: liveClient)
        let index = try await service.loadLibraryIndex()
        let movieID = try #require(try await service.findLibraryItem(kind: .movie, imdbID: "tt16311594", index: index))
        let movie = try await service.loadTitleDetails(id: movieID)
        let versions = try await service.loadMediaSources(for: movie.item)
        #expect(versions.sources.count > 1)
        print("F1 versions:", versions.sources.count)
        #expect(versions.sources.contains { $0.resolution != nil })
        let seriesID = try #require(try await service.findLibraryItem(kind: .series, imdbID: "tt11280740", index: index))
        let seasons = try await service.loadSeasons(seriesID: seriesID)
        let season = try #require(seasons.first { $0.number > 0 })
        let episodes = try await service.loadEpisodes(seriesID: seriesID, season: season.number)
        #expect(!episodes.isEmpty)
    }
}

private let liveClient = JellyfinService.ClientInfo(name: "Navigator", version: "0.1.0", deviceName: "Swift data tests")
