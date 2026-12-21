import Foundation
import JellyfinAPI
@testable import NavigatorKit
import Testing

struct DataServiceTests {
    @Test func cardActionsSendTheExpectedJellyfinRequests() async throws {
        let service = mockService()
        #expect(try await service.setPlayed(true, itemID: "movie").isPlayed)
        #expect(try await !service.setPlayed(false, itemID: "movie").isPlayed)
        #expect(try await service.setFavorite(true, itemID: "movie").isFavorite)
        #expect(try await !service.setFavorite(false, itemID: "movie").isFavorite)
        #expect(try await service.setLike(true, itemID: "movie").likes == true)
        #expect(try await service.setLike(false, itemID: "movie").likes == false)
        #expect(try await service.setLike(nil, itemID: "movie").likes == nil)
        #expect(try await service.removeFromContinueWatching(itemID: "movie").positionSeconds == 0)
    }

    @Test func sdkQueriesCarryUserAndResolveEpisodeRanges() async throws {
        let service = mockService()
        let seasons = try await service.loadSeasons(seriesID: "show")
        #expect(seasons.map(\.name) == ["Specials", "Season 2"])
        let code = try #require(EpisodeCoordinates(season: 2, episode: 2))
        let episode = try await service.loadEpisode(seriesID: "show", coordinates: code)
        #expect(episode?.id == "episode")
        #expect(try await service.loadNextUpEpisode(seriesID: "show")?.id == "episode")
        let title = CatalogTitle(id: "tt500", kind: .series, name: "Show")
        #expect(try await service.libraryAvailability(for: title, index: .init()) == .available(itemID: "show"))
        let selection = try await service.loadMediaSources(for: CatalogEntry(title: title, libraryItemID: "show"), episode: code)
        #expect(selection.sources.map(\.id) == ["source-a", "source-b"])
    }

    @Test func catalogPlayResolvesTheLibraryShowAndItsNextUpEpisode() async throws {
        let service = mockService()
        let entry = CatalogEntry(title: CatalogTitle(id: "tt500", kind: .series, name: "Show"))
        let found = try await service.libraryAvailability(for: entry)
        guard case let .available(id) = found else {
            Issue.record("Expected a Jellyfin library match")
            return
        }
        #expect(id == "show")
        let target = try await service.playTarget(for: MediaItem(id: id, kind: .series, name: entry.title.name))
        #expect(target.id == "episode")
        #expect(target.seasonNumber == 2)
    }

    @Test func playUsesTheFileCoveringTheRequestedEpisode() async throws {
        let service = mockService()
        let episodes = try await service.loadEpisodes(seriesID: "show", season: 2)
        let requested = try #require(EpisodeCoordinates(season: 2, episode: 2))
        let special = try #require(EpisodeCoordinates(season: 0, episode: 1))
        let seasons = try await service.loadSeasons(seriesID: "show")
        let season = JellyfinService.selectedSeason(seasons, resume: special)
        #expect(season == 2)
        #expect(JellyfinService.playEpisode(episodes, season: season, requested: requested)?.id == "episode")
        #expect(JellyfinService.playEpisode(episodes, season: season, requested: special)?.id == "episode")
        #expect(JellyfinService.playEpisode([], season: season, requested: requested) == nil)
    }

    @Test @MainActor func homeRefreshRestoresAndKeepsADismissedNextUpEpisodeHidden() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = StartupCache(directory: directory)
        let library = mockService()
        let metadata = MetadataClient(session: mockSession())
        let store = HomeStore(library: library, metadata: metadata, cache: cache)
        await store.load()
        let home = try #require(store.content)
        #expect(store.error == nil)
        #expect(home.featured.map(\.title.id) == ["tt40", "tt500"])
        #expect(home.sections.map(\.id) == ["jellyfin:recent-movies", "jellyfin:recent-shows", "library:cinemeta-movie"])
        #expect(home.sections.last?.items.map(\.libraryItemID) == ["movie-41", "movie-42", "movie-43"])
        #expect(home.continueWatching.map(\.state) == [.resume, .nextUp])
        let next = try #require(home.continueWatching.last)
        try await store.removeFromContinueWatching(next)
        #expect(store.content?.continueWatching.map(\.state) == [.resume])
        let restored = HomeStore(library: library, metadata: metadata, cache: cache)
        await restored.restore()
        #expect(restored.content == store.content)
        await restored.refresh()
        #expect(restored.content?.continueWatching.map(\.state) == [.resume])
        await restored.clear()
        #expect(restored.content == nil)
        #expect(await cache.home(scope: .init(session: library.session)) == nil)
    }

    @Test @MainActor func aNewTitleRevisionSkipsTheOldProvidersHomeAndARetiredStoreStaysQuiet() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = StartupCache(directory: directory)
        let library = mockService()
        let metadata = MetadataClient(session: mockSession())
        let old = HomeStore(library: library, metadata: metadata, titleRevision: 0, cache: cache)
        await old.load()
        #expect(old.content != nil)

        // The provider changed: the next store must not show the old titles.
        let next = HomeStore(library: library, metadata: metadata, titleRevision: 1, cache: cache)
        await next.restore()
        #expect(next.content == nil)

        // A retired store neither publishes nor saves a refresh.
        let retired = HomeStore(library: library, metadata: metadata, titleRevision: 2, cache: cache)
        retired.retire()
        await retired.load(force: true)
        #expect(retired.content == nil)
        #expect(await cache.home(scope: .init(session: library.session), titleRevision: 2) == nil)
    }

    @Test @MainActor func fullCatalogHomeKeepsEveryDiscoveryTitleAndSkipsTheLibraryOnlyCache() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = StartupCache(directory: directory)
        let library = mockService()
        let metadata = MetadataClient(session: mockSession())
        let filtered = HomeStore(library: library, metadata: metadata, cache: cache)
        await filtered.load()
        let libraryRow = try #require(filtered.content?.sections.first { $0.id == "library:cinemeta-movie" })

        // The library-only Home saved above must not stand in for the full one.
        let full = HomeStore(library: library, metadata: metadata, cache: cache, libraryOnly: false)
        await full.restore()
        #expect(full.content == nil)
        await full.refresh()
        let sections = try #require(full.content?.sections)
        #expect(!sections.contains { $0.id.hasPrefix("library:") })
        let row = try #require(sections.first { $0.id == "catalog:cinemeta-movie" })
        // The filter drops titles the recent rails already show; full rows keep them.
        #expect(row.items.count > libraryRow.items.count)
        #expect(row.items.contains { $0.libraryItemID == "movie-41" })
    }

    @Test func credentialValidationChecksProviderResponses() async throws {
        let metadata = MetadataClient(preferences: .init(provider: .tmdb, tmdbToken: "fixture-token", mdbListKey: "fixture-key"),
                                      session: mockSession())
        try await metadata.validateTMDBToken()
        try await metadata.validateMDBListKey()
        let invalid = TMDBClient(token: "wrong-token", session: mockSession())
        await #expect(throws: CatalogError.rejectedCredential) { try await invalid.validateToken() }
    }

    @Test func tmdbResolvesIMDbIDsInRankOrderWithAdultAndInvalidResultsRemoved() async throws {
        let client = TMDBClient(token: "fixture-token", session: mockSession())
        let results = try await client.search(kind: .movie, query: "a+b/c")
        #expect(results.map(\.id) == ["tt40", "tt41"])
        #expect(results.map(\.name) == ["Updated duplicate", "Second"])
        #expect(results.first?.tmdbID == 40)
        // The row's one detail request brings the card art: the textless
        // poster (not the better voted English one) and the logo.
        #expect(results.first?.textlessPoster == URL(string: "https://image.tmdb.org/t/p/w500/plain.jpg"))
        #expect(results.first?.logo == URL(string: "https://image.tmdb.org/t/p/original/logo.png"))
        #expect(results.last?.textlessPoster == nil)
        // List rows carry only genre IDs, so the names come from the details.
        #expect(results.first?.genres == ["Drama", "Thriller"])
    }

    @Test func cardArtworkNeedsATMDBToken() async throws {
        let metadata = MetadataClient(preferences: .init(provider: .cinemeta), session: mockSession())
        #expect(!metadata.findsCardArtwork)
        #expect(try await metadata.cardArtwork(for: CatalogTitle(id: "tt40", kind: .movie, name: "Base")) == CardArtwork())
    }

    @Test func cardArtworkFallsBackToTheBestTextlessBackdrop() async throws {
        let metadata = MetadataClient(preferences: .init(provider: .cinemeta, tmdbToken: "fixture-token"), session: mockSession())
        var title = CatalogTitle(id: "tt41", kind: .movie, name: "Second")
        title.tmdbID = 41
        let artwork = try await metadata.cardArtwork(for: title)
        // Every poster carries text, so the card crops the best voted
        // backdrop with no language.
        #expect(artwork.textlessPoster == nil)
        #expect(artwork.textlessBackdrop == URL(string: "https://image.tmdb.org/t/p/w1280/scene-better.jpg"))
        #expect(artwork.logo == URL(string: "https://image.tmdb.org/t/p/original/logo41.png"))
    }

    @Test func providerFallbackAndSearchLibraryMappingUseTheStoreRules() async throws {
        let metadata = MetadataClient(preferences: .init(provider: .tmdb, tmdbToken: "fixture-token", mdbListKey: "fixture-key"),
                                      session: mockSession())
        let detail = try await metadata.title(kind: .movie, imdbID: "tt40")
        #expect(detail.name == "Enriched")
        #expect(detail.imdbRating == 8.2)
        #expect(try await metadata.rottenTomatoesRating(kind: .movie, imdbID: "tt40") == 88)
        let related = try await metadata.related(to: detail)
        #expect(related.map(\.id) == ["tt41", "tt42", "tt43"])

        let results = try await metadata.searchTitles(query: "a+b/c", index: .init(movies: ["tt40": "jellyfin-movie"]))
        #expect(results.all.map(\.libraryItemID) == ["jellyfin-movie", nil])
        let cinemeta = MetadataClient(session: mockSession())
        let search = try await cinemeta.search(kind: .movie, query: "a+b/c")
        #expect(search.map(\.id) == ["tt42"])
        let discovery = try await cinemeta.searchDiscovery(index: .init(movies: ["tt41": "jellyfin-41"]))
        #expect(discovery?.items.map(\.libraryItemID) == [nil, "jellyfin-41", nil, nil])
    }

    @Test func searchListsLibraryMatchesFirstWithTheCatalogsOtherTitles() async throws {
        let metadata = MetadataClient(preferences: .init(provider: .tmdb, tmdbToken: "fixture-token"), session: mockSession())
        let results = try await metadata.searchTitles(query: "a+b/c", library: mockService(), index: .init())
        let movies = results.items(for: .movie)
        #expect(movies.map(\.title.id) == ["tt41", "home", "tt40"])
        #expect(movies.map(\.libraryItemID) == ["movie", "home", nil])
        // TMDB is the source, so the library's match keeps the catalog's card.
        #expect(movies.first?.title.name == "Second")
        #expect(movies[1].title.poster?.absoluteString.contains("/Items/home/Images/Primary") == true)
        #expect(results.items(for: .series).map(\.libraryItemID) == ["show"])
        // A title with no IMDb ID has nothing to look up in the catalog.
        await #expect(throws: CatalogError.self) { try await metadata.title(kind: .movie, imdbID: "home") }
    }

    @Test func recentRowsAskForTheImagesTheirCardsDraw() async throws {
        let movies = try await mockService().loadRecentlyAdded(kind: .movie, libraryArtwork: true)
        #expect(movies.first?.title.poster?.absoluteString.contains("/Items/movie/Images/Primary") == true)
    }

    private func mockSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DataFixtureProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func mockService() -> JellyfinService {
        let base = URL(string: "https://jellyfin.example.test/instance")!
        let session = StoredSession(server: base, serverName: "Fixture Jellyfin", userID: "test-user", userName: "Fixture",
                                    accessToken: "fixture-token", deviceID: "fixture-device")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DataFixtureProtocol.self]
        let client = JellyfinClient(configuration: .init(url: base, accessToken: session.accessToken, client: "Navigator",
                                                         deviceName: "Tests", deviceID: session.deviceID, version: "1"),
                                    sessionConfiguration: configuration)
        return JellyfinService(session: session, client: client)
    }
}

private final class DataFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, payload) = response()
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: status,
                                                                   httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private func response() -> (Int, String) {
        guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return (422, "{}") }
        let query = components.queryItems ?? []
        func value(_ key: String) -> String? { query.first { $0.name == key }?.value }
        let path = components.percentEncodedPath
        let method = request.httpMethod
        switch components.host {
        case "jellyfin.example.test":
            guard value("userId") == "test-user", path.hasPrefix("/instance/") else { return (422, "{}") }
            switch (method, String(path.dropFirst("/instance".count))) {
            case ("POST", "/UserPlayedItems/movie"): return (200, #"{"Key":"movie","Played":true}"#)
            case ("DELETE", "/UserPlayedItems/movie"): return (200, #"{"Key":"movie","Played":false}"#)
            case ("POST", "/UserFavoriteItems/movie"): return (200, #"{"Key":"movie","IsFavorite":true}"#)
            case ("DELETE", "/UserFavoriteItems/movie"): return (200, #"{"Key":"movie","IsFavorite":false}"#)
            case ("POST", "/UserItems/movie/Rating"):
                guard let likes = value("likes"), ["true", "false"].contains(likes) else { return (422, "{}") }
                return (200, #"{"Key":"movie","Likes":\#(likes)}"#)
            case ("DELETE", "/UserItems/movie/Rating"): return (200, #"{"Key":"movie"}"#)
            case ("POST", "/UserItems/movie/UserData"), ("POST", "/UserItems/episode/UserData"):
                guard resumeResetBody() else { return (422, "{}") }
                return (200, #"{"Key":"updated","PlaybackPositionTicks":0}"#)
            case ("GET", "/Shows/show/Seasons") where value("enableUserData") == "true":
                return (200, #"{"Items":[{"Id":"season","Type":"Season","IndexNumber":2},{"Id":"specials","Type":"Season","IndexNumber":0}]}"#)
            case ("GET", "/Shows/show/Episodes") where value("season") == "2" && value("enableUserData") == "true":
                return (200, episodeResult)
            case ("GET", "/Shows/NextUp") where value("seriesId") == "show" && value("limit") == "1":
                return (200, episodeResult)
            case ("GET", "/Items") where value("anyProviderIdEquals") == "imdb.tt500":
                return (200, #"{"Items":[{"Id":"show","Type":"Series","ProviderIds":{"Imdb":"tt500"}}]}"#)
            case ("GET", "/Items") where value("searchTerm") == "a+b/c" && value("enableImages") == "true":
                return (200, #"{"Items":[{"Id":"movie","Type":"Movie","Name":"Movie","ProviderIds":{"Imdb":"tt41"}},{"Id":"home","Type":"Movie","Name":"Home video","ImageTags":{"Primary":"p"}},{"Id":"show","Type":"Series","Name":"Show","ProviderIds":{"Imdb":"tt500"}}]}"#)
            case ("GET", "/Items") where value("limit") == "24" && value("sortBy") == "DateCreated":
                // Cards draw the server's image tags, which the server leaves out unless asked.
                let tags = value("enableImages") == "true" ? #","ImageTags":{"Primary":"p"},"BackdropImageTags":["b"]"# : ""
                if value("includeItemTypes") == "Movie" {
                    return (200, #"{"Items":[{"Id":"movie","Type":"Movie","Name":"Movie","ProviderIds":{"Imdb":"tt40"}"# + tags + "}]}")
                } else if value("includeItemTypes") == "Series" {
                    return (200, #"{"Items":[{"Id":"show","Type":"Series","Name":"Show","ProviderIds":{"Imdb":"tt500"}"# + tags + "}]}")
                }
                return (422, "{}")
            case ("GET", "/Items") where value("recursive") == "true" && value("enableUserData") == "false":
                return (200, libraryIndexResult)
            case ("GET", "/UserItems/Resume"): return (404, "{}")
            case ("GET", "/Users/test-user/Items/Resume"):
                return (200, #"{"Items":[{"Id":"movie","Type":"Movie","Name":"Movie","ProviderIds":{"Imdb":"tt40"},"UserData":{"Key":"movie","PlaybackPositionTicks":300000000}}]}"#)
            case ("GET", "/Shows/NextUp") where value("enableResumable") == "false":
                return (200, episodeResult)
            case ("GET", "/Items/episode/PlaybackInfo"):
                return (200, #"{"MediaSources":[{"Id":"source-a","Name":"4K"},{"Id":"source-b","Name":"1080p"}]}"#)
            default: return (422, "{}")
            }
        case "api.themoviedb.org":
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token" else { return (401, "{}") }
            switch path {
            case "/3/authentication": return (200, #"{"success":true}"#)
            case "/3/search/movie" where value("query") == "a+b/c" && value("include_adult") == "false":
                return (200, #"{"results":[{"id":40,"title":"First"},{"id":43,"title":"Adult","adult":true},{"id":41,"title":"Second"},{"id":40,"title":"Updated duplicate"},{"id":42,"title":"No match"}]}"#)
            case "/3/search/tv" where value("query") == "a+b/c":
                return (200, #"{"results":[]}"#)
            case "/3/movie/40" where value("append_to_response") == "external_ids,images":
                return (200, #"{"id":40,"genres":[{"id":18,"name":"Drama"},{"id":53,"name":"Thriller"}],"external_ids":{"imdb_id":"tt40"},"images":{"posters":[{"file_path":"/titled.jpg","iso_639_1":"en","vote_average":9},{"file_path":"/plain.jpg","iso_639_1":null,"vote_average":5}],"logos":[{"file_path":"/logo.png","iso_639_1":"en"}]}}"#)
            case "/3/movie/41" where value("append_to_response") == "external_ids,images":
                return (200, #"{"id":41,"external_ids":{"imdb_id":"tt41"}}"#)
            case "/3/movie/42" where value("append_to_response") == "external_ids,images":
                return (200, #"{"id":99,"external_ids":{"imdb_id":"tt42"}}"#)
            case "/3/find/tt40" where value("external_source") == "imdb_id":
                return (200, #"{"movie_results":[{"id":40}]}"#)
            case "/3/movie/40" where value("append_to_response") == "credits,images,external_ids,release_dates":
                return (200, #"{"id":40,"title":"Enriched","external_ids":{"imdb_id":"tt40"}}"#)
            case "/3/movie/40/recommendations": return (503, "{}")
            case "/3/movie/41/images" where value("include_image_language") == "en,null":
                return (200, #"{"id":41,"posters":[{"file_path":"/titled.jpg","iso_639_1":"en"}],"backdrops":[{"file_path":"/scene-en.jpg","iso_639_1":"en","vote_average":9},{"file_path":"/scene.jpg","iso_639_1":null,"vote_average":4},{"file_path":"/scene-better.jpg","iso_639_1":null,"vote_average":6}],"logos":[{"file_path":"/logo41.png","iso_639_1":"en"}]}"#)
            default: return (422, "{}")
            }
        case "v3-cinemeta.strem.io":
            guard request.value(forHTTPHeaderField: "Authorization") == nil else { return (422, "{}") }
            switch path {
            case "/meta/movie/tt40.json": return (200, #"{"meta":{"id":"tt40","type":"movie","name":"Base","imdbRating":"8.2"}}"#)
            case "/catalog/movie/top.json":
                return (200, #"{"metas":[{"id":"tt40","type":"movie","name":"Current"},{"id":"tt41","type":"movie","name":"Next"},{"id":"tt42","type":"movie","name":"Another"},{"id":"tt43","type":"movie","name":"Fourth"}]}"#)
            case "/catalog/movie/top/search=a%2Bb%2Fc.json":
                return (200, #"{"metas":[{"id":"tt42","type":"movie","name":"Another"}]}"#)
            default: return (422, "{}")
            }
        case "cinemeta-catalogs.strem.io":
            return (503, "{}")
        case "api.mdblist.com" where value("apikey") == "fixture-key":
            if path == "/user" { return (200, #"{"user":"fixture"}"#) }
            if path == "/imdb/movie/tt40" {
                return (200, #"{"type":"movie","ids":{"imdb":"tt40"},"ratings":[{"source":"tomatoes","value":88}]}"#)
            }
            return (422, "{}")
        default:
            return (422, "{}")
        }
    }

    private var episodeResult: String {
        #"{"Items":[{"Id":"episode","Type":"Episode","Name":"Double","SeriesId":"show","SeriesName":"Show","ParentIndexNumber":2,"IndexNumber":1,"IndexNumberEnd":2}]}"#
    }

    private let libraryIndexResult = """
    {"Items":[
      {"Id":"movie","Type":"Movie","ProviderIds":{"Imdb":"tt40"}},
      {"Id":"movie-41","Type":"Movie","ProviderIds":{"Imdb":"tt41"}},
      {"Id":"movie-42","Type":"Movie","ProviderIds":{"Imdb":"tt42"}},
      {"Id":"movie-43","Type":"Movie","ProviderIds":{"Imdb":"tt43"}},
      {"Id":"show","Type":"Series","ProviderIds":{"Imdb":"tt500"}}
    ]}
    """

    private func resumeResetBody() -> Bool {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Int]
        return json == ["PlaybackPositionTicks": 0]
    }
}
