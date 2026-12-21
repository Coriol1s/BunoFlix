import Foundation
import JellyfinAPI
@testable import NavigatorKit
import Testing

struct SegmentMappingTests {
    @Test func mapsJellyfinSegmentTypesAndTicks() {
        let segments = JellyfinService.skipSegments([
            MediaSegmentDto(endTicks: 1_342_100_000_0, startTicks: 1_263_000_000_0, type: .outro),
            MediaSegmentDto(endTicks: 900_000_000, startTicks: 300_000_000, type: .intro),
            MediaSegmentDto(endTicks: 200_000_000, startTicks: 0, type: .recap),
            MediaSegmentDto(endTicks: 1_400_000_000_0, startTicks: 1_350_000_000_0, type: .preview),
            MediaSegmentDto(endTicks: 6_000_000_000, startTicks: 5_400_000_000, type: .commercial),
            MediaSegmentDto(endTicks: 100_000_000, startTicks: 0, type: .unknown),
            MediaSegmentDto(endTicks: 100_000_000, startTicks: 0, type: nil),
            MediaSegmentDto(endTicks: nil, startTicks: 0, type: .intro),
            MediaSegmentDto(endTicks: 10, startTicks: 10, type: .intro),
        ])
        #expect(segments.map(\.kind) == [.recap, .intro, .commercial, .credits, .preview])
        #expect(segments.map(\.start) == [0, 30, 540, 1263, 1350])
        #expect(segments.map(\.end) == [20, 90, 600, 1342.1, 1400])
        #expect(segments.allSatisfy { $0.source == .jellyfin && $0.trust == .exact && $0.confidence == nil })
    }
}

struct NextEpisodeSelectionTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func episode(_ id: String, season: Int = 1, number: Int, location: LocationType? = .fileSystem,
                 sources: Int? = nil, placeholder: Bool? = nil, premiere: Date? = nil) -> BaseItemDto {
        BaseItemDto(id: id, indexNumber: number, isPlaceHolder: placeholder, locationType: location, mediaSourceCount: sources,
                    name: "Episode \(number)", parentIndexNumber: season, premiereDate: premiere, seriesID: "show", type: .episode)
    }

    @Test func takesTheItemAfterTheCurrentOne() {
        let items = [episode("e1", number: 1), episode("e2", number: 2), episode("e3", number: 3)]
        #expect(JellyfinService.followingEpisode(items, after: "e1", now: now)?.id == "e2")
        #expect(JellyfinService.followingEpisode(items, after: "e2", now: now)?.id == "e3")
    }

    @Test func skipsVirtualUnairedAndEmptyEpisodes() {
        let items = [
            episode("e1", number: 1),
            episode("e2", number: 2, location: .virtual),
            episode("e3", number: 3, sources: 0),
            episode("e4", number: 4, placeholder: true),
            episode("e5", number: 5, premiere: now.addingTimeInterval(86_400)),
            episode("e6", number: 6, premiere: now.addingTimeInterval(-86_400)),
        ]
        #expect(JellyfinService.followingEpisode(items, after: "e1", now: now)?.id == "e6")
        #expect(JellyfinService.followingEpisode(Array(items.prefix(5)), after: "e1", now: now) == nil, "Nothing playable has aired yet")
    }

    @Test func endOfSeriesIsNil() {
        #expect(JellyfinService.followingEpisode([episode("e9", number: 9)], after: "e9", now: now) == nil)
        #expect(JellyfinService.followingEpisode([], after: "e9", now: now) == nil)
    }

    @Test func followsTheServerOrderAcrossSeasonsAndSpecials() {
        let items = [episode("s1e10", season: 1, number: 10), episode("special", season: 0, number: 3), episode("s2e1", season: 2, number: 1)]
        #expect(JellyfinService.followingEpisode(items, after: "s1e10", now: now)?.id == "special")
        let next = JellyfinService.followingEpisode(items, after: "special", now: now).flatMap(JellyfinService.mediaItem)
        #expect(next?.id == "s2e1")
        #expect(next?.kind == .episode)
        #expect(next?.seasonNumber == 2)
    }

    @Test func listWithoutTheCurrentEpisodeStillSkipsIt() {
        let items = [episode("e2", number: 2), episode("e3", number: 3)]
        #expect(JellyfinService.followingEpisode(items, after: "e1", now: now)?.id == "e2")
    }
}

struct SkipTimingQueryTests {
    @Test func episodeQueryUsesTheShowIDsAndTheEpisodeTVDBID() {
        let query = JellyfinService.skipTimingQuery(
            kind: .episode, ids: ProviderIDs(["Imdb": "tt1442437", "Tmdb": "1421", "Tvdb": "95011"]),
            episodeIDs: ProviderIDs(["Tvdb": "5800000", "Imdb": "tt9"]), season: 8, episode: 16, durationSeconds: 1342.1)
        #expect(query == SkipTimingQuery(kind: .episode, imdbID: "tt1442437", tmdbID: 1421, tvdbID: 95011, tvdbEpisodeID: 5_800_000,
                                         season: 8, episode: 16, durationSeconds: 1342.1))
    }

    @Test func noIDsOrNoEpisodeNumbersMeanNoQuery() {
        #expect(JellyfinService.skipTimingQuery(kind: .movie, ids: ProviderIDs(["Imdb": "bad", "Tmdb": "0"]), durationSeconds: 100) == nil)
        #expect(JellyfinService.skipTimingQuery(kind: .episode, ids: ProviderIDs(["Tmdb": "1"]), season: nil, episode: 1, durationSeconds: 100) == nil)
        #expect(JellyfinService.skipTimingQuery(kind: .movie, ids: ProviderIDs(["tmdb": "603"]), durationSeconds: 0) == nil)
        #expect(JellyfinService.skipTimingQuery(kind: .movie, ids: ProviderIDs(["tmdb": "603"]), durationSeconds: 8160)?.tmdbID == 603)
    }
}

struct SegmentServiceTests {
    let service: JellyfinService = {
        let base = URL(string: "https://segments.example.test/jf")!
        let session = StoredSession(server: base, serverName: "Fixture", userID: "test-user", userName: "Fixture",
                                    accessToken: "fixture-token", deviceID: "fixture-device")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SegmentFixtureProtocol.self]
        let client = JellyfinClient(configuration: .init(url: base, accessToken: session.accessToken, client: "Navigator",
                                                         deviceName: "Tests", deviceID: session.deviceID, version: "1"),
                                    sessionConfiguration: configuration)
        return JellyfinService(session: session, client: client)
    }()

    func item(_ id: String, kind: MediaKind) -> MediaItem {
        MediaItem(id: id, kind: kind, name: id, seriesID: kind == .episode ? "show" : nil,
                  seasonNumber: kind == .episode ? 8 : nil, episodeNumber: kind == .episode ? 16 : nil)
    }

    @Test func loadsJellyfinSegments() async throws {
        let segments = try await service.jellyfinSegments(itemID: "ep16")
        #expect(segments.map(\.kind) == [.intro, .credits])
        #expect(segments.first?.end == 90)
    }

    @Test func loadsTheNextEpisode() async throws {
        let next = try await service.nextEpisode(after: item("ep16", kind: .episode))
        #expect(next?.id == "ep18")
        #expect(try await service.nextEpisode(after: item("movie", kind: .movie)) == nil)
    }

    @Test func readsAndWritesTheAutoplaySetting() async throws {
        #expect(try await service.nextEpisodeAutoplay() == false)
        // The fixture accepts the post only when every other field survives.
        try await service.setNextEpisodeAutoplay(true)
    }

    @Test func buildsSkipTimingQueries() async {
        let episode = await service.skipTimingQuery(for: item("ep16", kind: .episode), durationSeconds: 1342.1)
        #expect(episode == SkipTimingQuery(kind: .episode, imdbID: "tt1442437", tmdbID: 1421, tvdbID: 95011, tvdbEpisodeID: 5_800_000,
                                           season: 8, episode: 16, durationSeconds: 1342.1))
        let movie = await service.skipTimingQuery(for: item("movie", kind: .movie), durationSeconds: 8160)
        #expect(movie == SkipTimingQuery(kind: .movie, imdbID: "tt0133093", tmdbID: 603, durationSeconds: 8160))
        #expect(await service.skipTimingQuery(for: item("missing", kind: .movie), durationSeconds: 8160) == nil)
    }
}

private final class SegmentFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let (status, payload) = response()
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                                   headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func response() -> (Int, String) {
        guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.host == "segments.example.test" else { return (422, "{}") }
        let query = components.queryItems ?? []
        func value(_ key: String) -> String? { query.first { $0.name == key }?.value }
        switch (request.httpMethod ?? "GET", String(components.path.dropFirst("/jf".count))) {
        case ("GET", "/MediaSegments/ep16"):
            return (200, #"{"Items":[{"Type":"Outro","StartTicks":12630000000,"EndTicks":13421000000},{"Type":"Intro","StartTicks":300000000,"EndTicks":900000000},{"Type":"Unknown","StartTicks":0,"EndTicks":10000000}]}"#)
        case ("GET", "/Shows/show/Episodes")
            where value("startItemId") == "ep16" && value("isMissing") == "false" && value("userId") == "test-user":
            return (200, #"{"Items":[{"Id":"ep16","Type":"Episode","Name":"16","ParentIndexNumber":8,"IndexNumber":16,"LocationType":"FileSystem"},{"Id":"ep17","Type":"Episode","Name":"17","ParentIndexNumber":8,"IndexNumber":17,"LocationType":"Virtual"},{"Id":"ep18","Type":"Episode","Name":"18","ParentIndexNumber":8,"IndexNumber":18,"LocationType":"FileSystem","SeriesId":"show"}]}"#)
        case ("GET", "/Users/Me"):
            return (200, #"{"Id":"test-user","Name":"Fixture","Configuration":{"EnableNextEpisodeAutoPlay":false,"PlayDefaultAudioTrack":false,"AudioLanguagePreference":"jpn"}}"#)
        case ("POST", "/Users/Configuration") where value("userId") == "test-user":
            let body = (try? JSONSerialization.jsonObject(with: requestBody())) as? [String: Any]
            let kept = body?["EnableNextEpisodeAutoPlay"] as? Bool == true && body?["PlayDefaultAudioTrack"] as? Bool == false
                && body?["AudioLanguagePreference"] as? String == "jpn"
            return kept ? (204, "") : (422, "{}")
        case ("GET", "/Items/ep16"):
            return (200, #"{"Id":"ep16","Type":"Episode","Name":"16","ProviderIds":{"Tvdb":"5800000"}}"#)
        case ("GET", "/Items/show"):
            return (200, #"{"Id":"show","Type":"Series","Name":"Show","ProviderIds":{"Imdb":"tt1442437","Tmdb":"1421","Tvdb":"95011"}}"#)
        case ("GET", "/Items/movie"):
            return (200, #"{"Id":"movie","Type":"Movie","Name":"Movie","ProviderIds":{"Imdb":"tt0133093","Tmdb":"603"}}"#)
        case ("GET", "/Items/missing"):
            return (200, #"{"Id":"missing","Type":"Movie","Name":"Missing"}"#)
        default:
            return (404, "{}")
        }
    }

    private func requestBody() -> Data {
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
        return body
    }
}
