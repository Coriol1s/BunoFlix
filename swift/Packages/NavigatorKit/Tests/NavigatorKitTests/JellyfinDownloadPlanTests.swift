import Foundation
import JellyfinAPI
@testable import NavigatorKit
import Testing

struct JellyfinDownloadPlanTests {
    private static let userID = "99999999999999999999999999999999"
    private static let primaryID = "11111111111111111111111111111111"
    private static let alternateID = "22222222222222222222222222222222"
    private static let episodeID = "44444444444444444444444444444444"
    private static let seriesID = "55555555555555555555555555555555"
    private static let token = "fixture-token"
    private static let providerURL = "https://provider.example.test/file?signature=fixture-provider-secret"
    private static let finalURL = "https://cdn.example.test/media.mkv?signature=fixture-cdn-secret"

    private var item: MediaItem {
        MediaItem(
            id: Self.primaryID, kind: .movie, name: "Fixture",
            poster: ImageRef(itemID: Self.primaryID, kind: .primary, tag: "poster-tag")
        )
    }

    @Test func selectedVersionUsesTheAuthorizedDownloadEndpoint() async throws {
        let service = mockService()
        let plan = try await service.downloadPlan(for: item, mediaSourceID: Self.alternateID)
        let base = service.session.server.absoluteString
        #expect(plan.account == service.downloadAccount)
        #expect(plan.item.id == Self.primaryID)
        #expect(plan.mediaSourceID == Self.alternateID)
        #expect(plan.versionTitle == "4K")
        #expect(plan.container == "mkv")
        #expect(plan.expectedBytes == 9_876_543)
        #expect(plan.durationSeconds == 180)
        #expect(plan.item.playbackPositionTicks == 100_000_000)
        #expect(plan.request.url?.absoluteString == "\(base)/Items/\(Self.alternateID)/Download")
        #expect(plan.request.httpMethod == "GET")
        #expect(plan.request.value(forHTTPHeaderField: "Authorization") == service.authorizationHeader)
        #expect(plan.request.value(forHTTPHeaderField: "Accept-Encoding") == "identity")
        #expect(plan.request.url?.query() == nil)
        #expect(plan.item.poster == nil)
        #expect(plan.chapters.map(\.startSeconds) == [0, 60])
        #expect(plan.chapters.allSatisfy { $0.imageURL == nil })

        let poster = try #require(plan.posterRequest)
        #expect(poster.url?.path() == "/enabled/Items/\(Self.primaryID)/Images/Primary")
        #expect(poster.url?.query()?.contains("maxWidth=480") == true)
        #expect(poster.value(forHTTPHeaderField: "Authorization") == service.authorizationHeader)
        #expect(poster.url?.absoluteString.contains(Self.token) == false)
        let subtitle = try #require(plan.subtitleRequests.first)
        #expect(plan.subtitleRequests.count == 1)
        #expect(subtitle.streamIndex == 2)
        #expect(subtitle.codec == "webvtt")
        #expect(subtitle.language == "eng")
        #expect(subtitle.request.url?.absoluteString == "\(base)/Videos/\(Self.primaryID)/\(Self.alternateID)/Subtitles/2/Stream.vtt")
        #expect(subtitle.request.value(forHTTPHeaderField: "Authorization") == service.authorizationHeader)

        // The durable record contains neither request credentials nor source paths.
        let record = DownloadRecord(plan: plan)
        let encoded = try JSONEncoder().encode(record)
        let manifest = String(decoding: encoded, as: UTF8.self)
        #expect(!manifest.contains(Self.token))
        #expect(!manifest.contains("Authorization"))
        #expect(!manifest.contains("server-media-secret"))
        #expect(!manifest.contains("Subtitles"))
        #expect(try JSONDecoder().decode(DownloadRecord.self, from: encoded) == record)
    }

    @Test func defaultUsesPrimaryAndMissingVersionNeverFallsBack() async throws {
        let service = mockService()
        let plan = try await service.downloadPlan(for: item)
        #expect(plan.mediaSourceID == Self.primaryID)
        #expect(plan.request.url?.path().hasSuffix("/Items/\(Self.primaryID)/Download") == true)
        await #expect(throws: DownloadResolutionError.sourceUnavailable) {
            try await service.downloadPlan(for: item, mediaSourceID: "33333333333333333333333333333333")
        }
    }

    @Test func serverAccountAndSelectedItemMustAllowDownload() async throws {
        for mode in ["denied", "missing-policy", "wrong-user"] {
            await #expect(throws: DownloadResolutionError.permissionDenied) {
                try await mockService(mode: mode).downloadPlan(for: item)
            }
        }
        await #expect(throws: DownloadResolutionError.permissionDenied) {
            try await mockService(mode: "item-denied").downloadPlan(for: item)
        }
        await #expect(throws: DownloadResolutionError.permissionDenied) {
            try await mockService(mode: "alternate-denied").downloadPlan(for: item, mediaSourceID: Self.alternateID)
        }
    }

    @Test func resumeMustMatchAccountAndKnownFileSize() async throws {
        let service = mockService()
        let plan = try await service.downloadPlan(for: item, mediaSourceID: Self.alternateID)
        var record = DownloadRecord(plan: plan)
        #expect(try await service.downloadRequest(for: record).url == plan.request.url)
        let differentAccount = mockService(mode: "different-account")
        await #expect(throws: DownloadResolutionError.wrongAccount) {
            try await differentAccount.downloadRequest(for: record)
        }
        record.expectedBytes = 1
        await #expect(throws: DownloadResolutionError.sourceChanged) {
            try await service.downloadRequest(for: record)
        }
    }

    @Test func unsupportedSourcesAreRejected() throws {
        let valid = MediaSourceInfo(protocol: .file, id: Self.primaryID, path: "/media/movie.mkv", videoType: .videoFile)
        var invalid = [MediaSourceInfo]()
        var source = valid
        source.protocol = .http; invalid.append(source)
        source = valid; source.id = "remote-plugin-id"; invalid.append(source)
        source = valid; source.isRemote = true; invalid.append(source)
        source = valid; source.isInfiniteStream = true; invalid.append(source)
        source = valid; source.requiresOpening = true; invalid.append(source)
        source = valid; source.requiresClosing = true; invalid.append(source)
        source = valid; source.requiresLooping = true; invalid.append(source)
        source = valid; source.liveStreamID = "live"; invalid.append(source)
        source = valid; source.type = .placeholder; invalid.append(source)
        source = valid; source.videoType = .bluRay; invalid.append(source)
        source = valid; source.videoType = .dvd; invalid.append(source)
        source = valid; source.path = "/media/movie.strm"; invalid.append(source)
        source = valid; source.path = "/media/movie.iso"; invalid.append(source)
        source = valid; source.path = "https://example.test/movie.mp4"; invalid.append(source)
        source = valid; source.requiredHTTPHeaders = ["test": "value"]; invalid.append(source)
        for rejected in invalid {
            #expect(throws: DownloadResolutionError.unsupportedSource) {
                try JellyfinService.downloadSource(in: [rejected, valid], id: nil)
            }
        }
        #expect(try JellyfinService.downloadSource(in: [valid], id: "11111111-1111-1111-1111-111111111111") == valid)
        #expect(JellyfinService.downloadUUID("../../Download") == nil)
    }

    @Test func authorizedRemoteDownloadUsesSeparateCredentialFreeHEADAndActualSize() async throws {
        let service = mockService(mode: "remote-allowed")
        let plan = try await service.downloadPlan(for: item, mediaSourceID: Self.alternateID,
                                                 head: remoteHead())
        #expect(plan.delivery == .authorizedRemote)
        #expect(plan.expectedBytes == 12_345_678)
        #expect(plan.container == "mkv")
        #expect(plan.mediaSourceID == Self.alternateID)
        #expect(plan.request.url?.absoluteString == Self.finalURL)
        #expect(plan.request.httpMethod == "GET")
        #expect(plan.request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(plan.request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(!plan.request.httpShouldHandleCookies)
        #expect(plan.versionTitle == nil) // A provider URL is not a release label.
        let record = DownloadRecord(plan: plan)
        let manifest = try String(decoding: JSONEncoder().encode(record), as: UTF8.self)
        #expect(!manifest.contains("fixture-provider-secret"))
        #expect(!manifest.contains("fixture-cdn-secret"))
        #expect(!manifest.contains(Self.token))
        #expect(record.delivery == .authorizedRemote)
        #expect(try await service.downloadRequest(for: record, head: remoteHead()).url == plan.request.url)
        await #expect(throws: DownloadResolutionError.sourceChanged) {
            try await service.downloadRequest(for: record, head: remoteHead(length: "42"))
        }
    }

    @Test func remoteDownloadRequiresExplicitItemAndEndpointPermission() async throws {
        await #expect(throws: DownloadResolutionError.permissionDenied) {
            try await mockService(mode: "remote-item-denied").downloadPlan(for: item, mediaSourceID: Self.alternateID,
                                                                           head: { _ in throw DownloadResolutionError.unsupportedSource })
        }
        let service = mockService(mode: "remote-allowed")
        await #expect(throws: DownloadResolutionError.unsupportedSource) {
            try await mockService(mode: "remote-token").downloadPlan(for: item, mediaSourceID: Self.alternateID,
                                                                     head: { _ in throw DownloadResolutionError.sourceUnavailable })
        }
        await #expect(throws: DownloadResolutionError.permissionDenied) {
            try await service.downloadPlan(for: item, mediaSourceID: Self.alternateID,
                                           head: remoteHead(authorizationStatus: 403))
        }
        await #expect(throws: DownloadResolutionError.unsupportedSource) {
            try await service.downloadPlan(for: item, mediaSourceID: Self.alternateID,
                                           head: remoteHead(authorizedLocation: "https://provider.example.test/wrong"))
        }
        await #expect(throws: DownloadResolutionError.sourceUnavailable) {
            try await service.downloadPlan(for: item, mediaSourceID: "33333333333333333333333333333333",
                                           head: { _ in throw DownloadResolutionError.unsupportedSource })
        }
    }

    @Test func remoteDownloadRejectsUnsafeOrNonFiniteUpstreamResponses() async throws {
        let service = mockService(mode: "remote-allowed")
        for length in [nil, "", "0", "-1", "invalid"] as [String?] {
            await #expect(throws: DownloadResolutionError.unsupportedSource) {
                try await service.downloadPlan(for: item, mediaSourceID: Self.alternateID,
                                               head: remoteHead(length: length))
            }
        }
        for mime in ["text/html", "application/json", "application/vnd.apple.mpegurl", "video/mpegurl"] {
            await #expect(throws: DownloadResolutionError.unsupportedSource) {
                try await service.downloadPlan(for: item, mediaSourceID: Self.alternateID,
                                               head: remoteHead(mime: mime))
            }
        }
        await #expect(throws: DownloadResolutionError.unsupportedSource) {
            try await service.downloadPlan(for: item, mediaSourceID: Self.alternateID,
                                           head: remoteHead(providerLocation: "http://cdn.example.test/video.mkv"))
        }
        await #expect(throws: DownloadResolutionError.unsupportedSource) {
            try await service.downloadPlan(for: item, mediaSourceID: Self.alternateID,
                                           head: remoteHead(providerLocation: "https://cdn.example.test/video.mkv?key=fixture%2Dtoken"))
        }
    }

    @Test func movieDownloadPlanMergesProviderMetadataAndPublicArtwork() async throws {
        let service = mockService()
        let metadata = mockMetadataClient(provider: .tmdb, tmdbToken: "tmdb-token", protocolClass: ProviderMetadataProtocol.self)
        let movieItem = MediaItem(
            id: Self.primaryID, kind: .movie, name: "Jellyfin Movie",
            overview: "Jellyfin overview", year: 1998,
            officialRating: "G", communityRating: 5.0, genres: ["Jellyfin Genre"],
            backdrop: ImageRef(itemID: Self.primaryID, kind: .backdrop, tag: "jf-backdrop"),
            poster: ImageRef(itemID: Self.primaryID, kind: .primary, tag: "jf-poster"),
            logo: ImageRef(itemID: Self.primaryID, kind: .logo, tag: "jf-logo")
        )
        let plan = try await service.downloadPlan(for: movieItem, mediaSourceID: Self.primaryID, metadata: metadata)
        #expect(plan.item.name == "Provider Matrix")
        #expect(plan.item.overview == "Provider movie synopsis")
        #expect(plan.item.year == 1999)
        #expect(plan.item.genres == ["Action", "Sci-Fi"])
        #expect(plan.item.officialRating == "R")
        #expect(plan.item.communityRating == 8.7)

        let poster = try #require(plan.artworkRequests[.poster])
        #expect(poster.url?.absoluteString == "https://image.tmdb.org/t/p/w500/textless-poster.jpg")
        #expect(poster.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(!poster.httpShouldHandleCookies)

        let backdrop = try #require(plan.artworkRequests[.backdrop])
        #expect(backdrop.url?.absoluteString == "https://image.tmdb.org/t/p/original/movie-backdrop.jpg")
        #expect(backdrop.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(!backdrop.httpShouldHandleCookies)

        let logo = try #require(plan.artworkRequests[.logo])
        #expect(logo.url?.absoluteString == "https://image.tmdb.org/t/p/original/movie-logo.png")
        #expect(logo.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(!logo.httpShouldHandleCookies)
    }

    @Test func episodeDownloadPlanMergesProviderSeriesAndEpisodeMetadataAndSeasonFacts() async throws {
        let service = mockService()
        let metadata = mockMetadataClient(provider: .tmdb, tmdbToken: "tmdb-token", protocolClass: ProviderMetadataProtocol.self)
        let episodeItem = MediaItem(
            id: Self.episodeID, kind: .episode, name: "Jellyfin Episode",
            overview: "Jellyfin ep overview",
            genres: ["Jellyfin Drama"],
            seriesID: Self.seriesID, seriesName: "Jellyfin Show",
            seasonNumber: 1, episodeNumber: 2,
            backdrop: ImageRef(itemID: Self.seriesID, kind: .backdrop, tag: "jf-series-backdrop"),
            poster: ImageRef(itemID: Self.seriesID, kind: .primary, tag: "jf-series-poster"),
            logo: ImageRef(itemID: Self.seriesID, kind: .logo, tag: "jf-series-logo")
        )
        let plan = try await service.downloadPlan(for: episodeItem, mediaSourceID: Self.episodeID, metadata: metadata)
        #expect(plan.item.seriesName == "Provider Show")
        #expect(plan.item.genres == ["Crime", "Drama"])
        #expect(plan.item.name == "Cat's in the Bag...")
        #expect(plan.item.overview == "Provider episode overview")
        // TMDB season fact rating (8.4) overrides Cinemeta episode rating (7.9).
        #expect(plan.item.communityRating == 8.4)
        // Missing Jellyfin runtime is filled from TMDB season facts (48 min -> 2880 s).
        #expect(plan.item.runtimeMinutes == 48)
        #expect(plan.durationSeconds == 2880)

        let still = try #require(plan.artworkRequests[.still])
        #expect(still.url?.absoluteString == "https://episodes.metahub.space/tt0903747/1/2/w1280.jpg")
        #expect(still.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(!still.httpShouldHandleCookies)

        let poster = try #require(plan.artworkRequests[.poster])
        #expect(poster.url?.absoluteString == "https://image.tmdb.org/t/p/w500/show-poster.jpg")
        #expect(poster.value(forHTTPHeaderField: "Authorization") == nil)

        let backdrop = try #require(plan.artworkRequests[.backdrop])
        #expect(backdrop.url?.absoluteString == "https://image.tmdb.org/t/p/original/show-backdrop.jpg")
        #expect(backdrop.value(forHTTPHeaderField: "Authorization") == nil)

        // Show fixture has no provider logo, so Jellyfin logo remains as fallback.
        let logo = try #require(plan.artworkRequests[.logo])
        #expect(logo.url?.host() == "jellyfin.example.test")
        #expect(logo.value(forHTTPHeaderField: "Authorization") == service.authorizationHeader)
    }

    @Test func libraryMetadataPreferenceSkipsProviderAndKeepsJellyfinMetadata() async throws {
        let service = mockService()
        let jellyfinMetadata = mockMetadataClient(provider: .jellyfin, tmdbToken: "tmdb-token",
                                                  protocolClass: RejectAllMetadataProtocol.self)
        let plan = try await service.downloadPlan(for: item, mediaSourceID: Self.primaryID, metadata: jellyfinMetadata)
        #expect(plan.item.name == "Fixture")
        let poster = try #require(plan.artworkRequests[.poster])
        #expect(poster.url?.host() == "jellyfin.example.test")
        #expect(poster.value(forHTTPHeaderField: "Authorization") == service.authorizationHeader)
    }

    @Test func unreachableProviderFallsBackToJellyfinWithoutFailingDownload() async throws {
        let service = mockService()
        let failingMetadata = mockMetadataClient(provider: .cinemeta, tmdbToken: nil,
                                                 protocolClass: FailingMetadataProtocol.self)
        let plan = try await service.downloadPlan(for: item, mediaSourceID: Self.primaryID, metadata: failingMetadata)
        #expect(plan.item.name == "Fixture")
        let poster = try #require(plan.artworkRequests[.poster])
        #expect(poster.url?.host() == "jellyfin.example.test")
        #expect(poster.value(forHTTPHeaderField: "Authorization") == service.authorizationHeader)
    }

    private func mockMetadataClient(provider: MetadataProvider, tmdbToken: String?,
                                    protocolClass: AnyClass) -> MetadataClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [protocolClass]
        let session = URLSession(configuration: config)
        return MetadataClient(preferences: MetadataPreferences(provider: provider, tmdbToken: tmdbToken),
                              session: session, cache: nil)
    }

    private func remoteHead(authorizationStatus: Int = 302, authorizedLocation: String = Self.providerURL,
                            providerLocation: String = Self.finalURL, length: String? = "12345678",
                            mime: String = "application/octet-stream") -> JellyfinService.DownloadHead {
        { request in
            let url = try #require(request.url)
            #expect(request.httpMethod == "HEAD")
            #expect(!request.httpShouldHandleCookies)
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(request.value(forHTTPHeaderField: "Accept-Encoding") == "identity")
            let status: Int
            var headers = [String: String]()
            switch url.host() {
            case "jellyfin.example.test":
                #expect(url.path() == "/remote-allowed/Items/\(Self.primaryID)/Download")
                #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems == [
                    URLQueryItem(name: "MediaSourceId", value: Self.alternateID)
                ])
                #expect(request.value(forHTTPHeaderField: "Authorization")?.contains(Self.token) == true)
                status = authorizationStatus
                headers["Location"] = authorizedLocation
            case "provider.example.test":
                #expect(url.absoluteString == Self.providerURL)
                #expect(authorizationStatus == 302)
                #expect(authorizedLocation == Self.providerURL)
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                status = 302
                headers["Location"] = providerLocation
            case "cdn.example.test":
                #expect(url.absoluteString == Self.finalURL)
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                status = 200
                headers["Content-Length"] = length
                headers["Content-Type"] = mime
            default:
                throw DownloadResolutionError.unsupportedSource
            }
            return try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers))
        }
    }

    private func mockService(mode: String = "enabled") -> JellyfinService {
        let base = URL(string: "https://jellyfin.example.test/\(mode)")!
        let session = StoredSession(server: base, serverName: "Fixture Jellyfin", userID: Self.userID,
                                    userName: "Fixture", accessToken: Self.token, deviceID: "fixture-device")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DownloadFixtureProtocol.self]
        let client = JellyfinClient(configuration: .init(url: base, accessToken: session.accessToken, client: "Navigator",
                                                         deviceName: "Tests", deviceID: session.deviceID, version: "1"),
                                    sessionConfiguration: configuration)
        return JellyfinService(session: session, client: client)
    }

    private final class DownloadFixtureProtocol: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            do {
                let (status, data) = try fixture()
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                            headerFields: ["Content-Type": "application/json"]))
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        private func fixture() throws -> (Int, Data) {
            let url = try #require(request.url)
            let parts = url.path().split(separator: "/").map(String.init)
            guard parts.count >= 3, request.httpMethod == "GET" else { return (500, Data()) }
            let mode = parts[0]
            let route = Array(parts.dropFirst())
            let encoder = JSONEncoder()
            if route == ["Users", userID] {
                return (200, try encoder.encode(UserDto(
                    id: mode == "wrong-user" ? "77777777777777777777777777777777" : userID,
                    policy: mode == "missing-policy" ? nil : UserPolicy(authenticationProviderID: "fixture", enableContentDownloading: mode != "denied", passwordResetProviderID: "fixture")
                )))
            }
            // Denied accounts must never reach these metadata requests.
            guard !["denied", "missing-policy", "wrong-user"].contains(mode),
                  URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(
                    URLQueryItem(name: "userId", value: userID)
                  ) == true else { return (500, Data()) }
            if route == ["Items", primaryID, "PlaybackInfo"] {
                var sources = [
                    MediaSourceInfo(protocol: .file, container: "mp4", id: primaryID, name: "1080p",
                                    path: "/server-media-secret/primary.mp4", size: 1_234_567, videoType: .videoFile),
                    MediaSourceInfo(protocol: .file, container: "mkv", id: alternateID,
                                    mediaStreams: [
                                        MediaStream(codec: "hevc", height: 2160, index: 0, type: .video),
                                        MediaStream(codec: "aac", index: 1, type: .audio),
                                        MediaStream(codec: "subrip", index: 2, isExternal: true,
                                                    isTextSubtitleStream: true, language: "eng", type: .subtitle),
                                        MediaStream(codec: "pgs", index: 3, isExternal: true,
                                                    isTextSubtitleStream: false, type: .subtitle),
                                        MediaStream(codec: "ass", index: 4, isExternal: false,
                                                    isTextSubtitleStream: true, type: .subtitle),
                                    ],
                                    name: "4K", path: "/server-media-secret/alternate.mkv",
                                    runTimeTicks: 1_800_000_000, size: 9_876_543, videoType: .videoFile),
                ]
                if mode.hasPrefix("remote-") {
                    sources[1].protocol = .http
                    sources[1].isRemote = true
                    let path = mode == "remote-token" ? "https://provider.example.test/file?key=fixture%2Dtoken" : providerURL
                    sources[1].path = path
                    sources[1].name = path
                    sources[1].container = nil
                }
                return (200, try encoder.encode(PlaybackInfoResponse(mediaSources: sources)))
            }
            if route == ["Items", primaryID] || route == ["Items", alternateID] {
                let id = route[1]
                if mode.hasPrefix("remote-"), id == alternateID { return (500, Data()) }
                let denied = ((mode == "item-denied" || mode == "remote-item-denied") && id == primaryID)
                    || (mode == "alternate-denied" && id == alternateID)
                return (200, try encoder.encode(BaseItemDto(
                    canDownload: !denied,
                    chapters: [
                        ChapterInfo(imageTag: "chapter-tag", name: "Second", startPositionTicks: 600_000_000),
                        ChapterInfo(name: "First", startPositionTicks: 0),
                    ],
                    id: id, locationType: .fileSystem, name: "Fixture",
                    providerIDs: ["Imdb": "tt0133093"],
                    type: .movie,
                    userData: UserItemDataDto(key: "fixture", playbackPositionTicks: 100_000_000), videoType: .videoFile
                )))
            }
            if route == ["Items", episodeID, "PlaybackInfo"] {
                let sources = [
                    MediaSourceInfo(protocol: .file, container: "mkv", id: episodeID, name: "1080p",
                                    path: "/server-media-secret/s01e02.mkv", size: 5_000_000, videoType: .videoFile),
                ]
                return (200, try encoder.encode(PlaybackInfoResponse(mediaSources: sources)))
            }
            if route == ["Items", episodeID] {
                return (200, try encoder.encode(BaseItemDto(
                    canDownload: true,
                    id: episodeID,
                    imageTags: ["Primary": "ep-still-tag"],
                    indexNumber: 2,
                    locationType: .fileSystem,
                    name: "Jellyfin Episode",
                    parentIndexNumber: 1,
                    seriesID: seriesID,
                    seriesName: "Jellyfin Show",
                    type: .episode,
                    videoType: .videoFile
                )))
            }
            if route == ["Items", seriesID] {
                return (200, try encoder.encode(BaseItemDto(
                    genres: ["Jellyfin Drama"],
                    id: seriesID,
                    name: "Jellyfin Show",
                    providerIDs: ["Imdb": "tt0903747", "Tmdb": "1396"],
                    type: .series
                )))
            }
            return (500, Data())
        }
    }

    private final class ProviderMetadataProtocol: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            guard let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let payload: String?
            let path = url.path()
            switch (url.host(), path) {
            case ("v3-cinemeta.strem.io", "/meta/movie/tt0133093.json"):
                payload = """
                {"meta":{"id":"tt0133093","type":"movie","name":"Cinemeta Matrix","description":"Cinemeta overview","imdbRating":"8.7","genres":["Action"]}}
                """
            case ("api.themoviedb.org", "/3/find/tt0133093"):
                payload = """
                {"movie_results":[{"id":603}]}
                """
            case ("api.themoviedb.org", "/3/movie/603"):
                payload = """
                {
                  "id":603,
                  "imdb_id":"tt0133093",
                  "title":"Provider Matrix",
                  "overview":"Provider movie synopsis",
                  "release_date":"1999-03-31",
                  "genres":[{"id":28,"name":"Action"},{"id":878,"name":"Sci-Fi"}],
                  "poster_path":"/movie-poster.jpg",
                  "backdrop_path":"/movie-backdrop.jpg",
                  "images":{
                    "posters":[{"iso_639_1":null,"file_path":"/textless-poster.jpg","vote_average":8.0,"vote_count":10}],
                    "logos":[{"iso_639_1":"en","file_path":"/movie-logo.png","vote_average":9.0,"vote_count":5}]
                  },
                  "release_dates":{"results":[{"iso_3166_1":"US","release_dates":[{"type":3,"certification":"R"}]}]}
                }
                """
            case ("v3-cinemeta.strem.io", "/meta/series/tt0903747.json"):
                payload = """
                {
                  "meta":{
                    "id":"tt0903747",
                    "type":"series",
                    "name":"Cinemeta Show",
                    "genres":["Drama"],
                    "videos":[
                      {"season":1,"episode":2,"title":"Cat's in the Bag...","overview":"Provider episode overview","imdbRating":"7.9","thumbnail":"https://episodes.metahub.space/tt0903747/1/2/w500.jpg"}
                    ]
                  }
                }
                """
            case ("api.themoviedb.org", "/3/find/tt0903747"):
                payload = """
                {"tv_results":[{"id":1396}]}
                """
            case ("api.themoviedb.org", "/3/tv/1396"):
                payload = """
                {
                  "id":1396,
                  "external_ids":{"imdb_id":"tt0903747"},
                  "name":"Provider Show",
                  "genres":[{"id":80,"name":"Crime"},{"id":18,"name":"Drama"}],
                  "poster_path":"/show-poster.jpg",
                  "backdrop_path":"/show-backdrop.jpg"
                }
                """
            case ("api.themoviedb.org", "/3/tv/1396/season/1"):
                payload = """
                {
                  "season_number":1,
                  "episodes":[
                    {"season_number":1,"episode_number":2,"runtime":48,"vote_count":50,"vote_average":8.4}
                  ]
                }
                """
            default:
                payload = nil
            }
            let status = payload == nil ? 404 : 200
            let data = Data((payload ?? "{}").utf8)
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private final class FailingMetadataProtocol: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
        }
    }

    private final class RejectAllMetadataProtocol: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            Issue.record("Provider metadata should not be requested when usesLibraryMetadata is true: \(request.url?.absoluteString ?? "")")
            client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
        }
    }
}
