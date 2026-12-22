import Foundation
import JellyfinAPI

/// The Jellyfin calls the prototype makes, on top of the official Swift SDK.
public final class JellyfinService: Sendable {
    public struct ClientInfo: Sendable {
        public var name: String
        public var version: String
        public var deviceName: String

        public init(name: String, version: String, deviceName: String) {
            self.name = name
            self.version = version
            self.deviceName = deviceName
        }
    }

    public enum ServiceError: LocalizedError, Equatable {
        case invalidAddress
        case serverUnreachable
        case signInRejected
        case noPlayableSource

        public var errorDescription: String? {
            switch self {
            case .invalidAddress: "Enter a server address."
            case .serverUnreachable: "Navigator could not reach a Jellyfin server at that address."
            case .signInRejected: "The server did not accept that username and password."
            case .noPlayableSource: "This title has no source the player can open."
            }
        }
    }

    public let session: StoredSession
    let client: JellyfinClient
    /// The client's own URLSession, for `ConnectionReset`.
    let connection: SessionHolder
    let libraryIndexMemory = LibraryIndexMemory()
    let seriesProviderIDMemory = SeriesProviderIDMemory()
    let userConfigurationWriter = UserConfigurationWriter()

    public init(session: StoredSession, clientInfo: ClientInfo) {
        self.session = session
        let connection = SessionHolder()
        self.connection = connection
        self.client = Self.makeClient(url: session.server, token: session.accessToken, deviceID: session.deviceID, info: clientInfo,
                                      connection: connection)
    }

    init(session: StoredSession, client: JellyfinClient) {
        self.session = session
        self.client = client
        self.connection = SessionHolder()
    }

    static func makeClient(url: URL, token: String?, deviceID: String, info: ClientInfo,
                           connection: SessionHolder? = nil) -> JellyfinClient {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        return JellyfinClient(
            configuration: .init(url: url, accessToken: token, client: info.name, deviceName: info.deviceName, deviceID: deviceID, version: info.version),
            sessionConfiguration: configuration,
            sessionDelegate: connection
        )
    }

    // MARK: Sign-in

    /// Finds the server behind what the user typed, then signs in.
    public static func signIn(address: String, username: String, password: String, deviceID: String, clientInfo: ClientInfo) async throws -> StoredSession {
        let found = try await resolveServer(address: address, deviceID: deviceID, clientInfo: clientInfo)
        let client = makeClient(url: found.url, token: nil, deviceID: deviceID, info: clientInfo)
        let result: AuthenticationResult
        do {
            result = try await client.signIn(username: username, password: password)
        } catch {
            throw ServiceError.signInRejected
        }
        guard let token = result.accessToken, let user = result.user, let userID = user.id else {
            throw ServiceError.signInRejected
        }
        return StoredSession(
            server: found.url,
            serverName: found.name,
            userID: userID,
            userName: user.name ?? username,
            accessToken: token,
            deviceID: deviceID
        )
    }

    /// Ends the session on the server. The caller clears the Keychain either way.
    public func signOut() async {
        try? await client.signOut()
    }

    // MARK: Home

    static let listFields: [ItemFields] = [.overview, .genres, .primaryImageAspectRatio]

    public func loadHome() async throws -> HomeContent {
        async let resume = loadContinueWatching()
        async let movies = loadRecent(.movie)
        async let shows = loadRecent(.series)
        let (resumeItems, movieItems, showItems) = try await (resume, movies, shows)
        return HomeContent(
            featured: HomeLayout.featured(movies: movieItems, shows: showItems),
            continueWatching: resumeItems,
            recentMovies: movieItems,
            recentShows: showItems
        )
    }

    func loadContinueWatching() async throws -> [MediaItem] {
        var parameters = Paths.GetResumeItemsParameters()
        parameters.userID = session.userID
        parameters.limit = 12
        parameters.mediaTypes = [.video]
        parameters.includeItemTypes = [.movie, .episode]
        parameters.fields = Self.listFields
        parameters.enableUserData = true
        let result = try await client.send(Paths.getResumeItems(parameters: parameters)).value
        return (result.items ?? []).compactMap(Self.mediaItem)
    }

    func loadRecent(_ kind: BaseItemKind) async throws -> [MediaItem] {
        var parameters = Paths.GetItemsParameters()
        parameters.userID = session.userID
        parameters.includeItemTypes = [kind]
        parameters.isRecursive = true
        parameters.sortBy = [.dateCreated]
        parameters.sortOrder = [.descending]
        parameters.limit = 20
        parameters.fields = Self.listFields
        parameters.enableUserData = true
        let result = try await client.send(Paths.getItems(parameters: parameters)).value
        return (result.items ?? []).compactMap(Self.mediaItem)
    }

    // MARK: Title page

    public func loadItem(id: String) async throws -> MediaItem {
        let dto = try await client.send(Paths.getItem(itemID: id, userID: session.userID)).value
        guard let item = Self.mediaItem(dto) else { throw ServiceError.noPlayableSource }
        return item
    }

    /// Resolves the title page's default Play target without opening the page.
    public func playTarget(for item: MediaItem) async throws -> MediaItem {
        guard item.kind == .series else { return item }
        async let seasonList = try? loadSeasons(seriesID: item.id)
        async let nextUp = try? loadNextUpEpisode(seriesID: item.id)
        let (seasons, next) = await (seasonList, nextUp)
        try Task.checkCancellation()
        // use the title page's season and episode rules, including multi-episode files.
        let season = Self.selectedSeason(seasons ?? [], resume: next?.coordinates)
        let episodes = try await loadEpisodes(seriesID: item.id, season: season)
        guard let target = Self.playEpisode(episodes, season: season, requested: next?.coordinates) else {
            throw ServiceError.noPlayableSource
        }
        return target.item
    }

    // MARK: Playback

    public struct PlaybackSource: Sendable {
        public var url: URL
        public var isDirectPlay: Bool
        public var startSeconds: Double
    }

    /// Asks the server how to play the item on AVPlayer. Direct play when the
    /// file is MP4 or MOV with codecs AVPlayer decodes; otherwise the server's
    /// HLS transcode.
    public func playbackSource(for item: MediaItem) async throws -> PlaybackSource {
        let body = PlaybackInfoDto(
            deviceProfile: Self.avPlayerProfile,
            enableDirectPlay: true,
            enableDirectStream: true,
            enableTranscoding: true,
            maxStreamingBitrate: 120_000_000,
            userID: session.userID
        )
        let info = try await client.send(Paths.getPostedPlaybackInfo(itemID: item.id, body)).value
        guard let source = info.mediaSources?.first, let sourceID = source.id else { throw ServiceError.noPlayableSource }
        let start = Double(item.playbackPositionTicks ?? 0) / 10_000_000

        if source.isSupportsDirectPlay == true {
            var components = URLComponents(url: session.server.appending(path: "Videos/\(item.id)/stream"), resolvingAgainstBaseURL: false)
            var query = [
                URLQueryItem(name: "static", value: "true"),
                URLQueryItem(name: "mediaSourceId", value: sourceID),
                URLQueryItem(name: "ApiKey", value: session.accessToken),
            ]
            if let tag = source.eTag { query.append(URLQueryItem(name: "Tag", value: tag)) }
            if let container = source.container { query.append(URLQueryItem(name: "Container", value: container)) }
            components?.queryItems = query
            guard let url = components?.url else { throw ServiceError.noPlayableSource }
            return PlaybackSource(url: url, isDirectPlay: true, startSeconds: start)
        }
        if let path = source.transcodingURL, let url = URL(string: session.server.absoluteString + path) {
            return PlaybackSource(url: url, isDirectPlay: false, startSeconds: start)
        }
        throw ServiceError.noPlayableSource
    }

    static let avPlayerProfile = DeviceProfile(
        directPlayProfiles: [
            DirectPlayProfile(audioCodec: "aac,ac3,eac3,mp3,alac,flac", container: "mp4,m4v,mov", type: .video, videoCodec: "h264,hevc"),
        ],
        maxStreamingBitrate: 120_000_000,
        name: "Navigator AVPlayer prototype",
        transcodingProfiles: [
            TranscodingProfile(
                protocol: .hls,
                audioCodec: "aac,ac3,eac3",
                container: "mp4",
                context: .streaming,
                maxAudioChannels: "6",
                minSegments: 2,
                type: .video,
                videoCodec: "hevc,h264"
            ),
        ]
    )

    // MARK: Images

    /// A sized image URL. Image requests need no token. `quality` is the
    /// server's JPEG quality: 90 for large art, about 75 for small grid
    /// cells, where it saves a third of the bytes with no visible loss.
    public func imageURL(_ image: ImageRef, maxWidth: Int, quality: Int = 90) -> URL? {
        var components = URLComponents(url: session.server.appending(path: "Items/\(image.itemID)/Images/\(image.kind.rawValue)"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "tag", value: image.tag),
            URLQueryItem(name: "maxWidth", value: String(maxWidth)),
            URLQueryItem(name: "quality", value: String(quality)),
        ]
        return components?.url
    }

    /// The signed-in user's profile picture, or nil when they have none.
    public func userImageURL(tag: String?, maxWidth: Int) -> URL? {
        guard let tag = tag?.nonBlank else { return nil }
        var components = URLComponents(url: session.server.appending(path: "Users/\(session.userID)/Images/Primary"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "tag", value: tag),
            URLQueryItem(name: "maxWidth", value: String(maxWidth)),
            URLQueryItem(name: "quality", value: "90"),
        ]
        return components?.url
    }

    /// The signed-in user's name and picture tag, read once after sign-in.
    public func loadAccountProfile() async throws -> AccountProfile {
        let user = try await client.send(Paths.getCurrentUser).value
        return AccountProfile(userID: user.id ?? session.userID, name: user.name?.nonBlank ?? session.userName,
                              imageTag: user.primaryImageTag?.nonBlank)
    }

    // MARK: Mapping

    static func mediaItem(_ dto: BaseItemDto) -> MediaItem? {
        guard let id = dto.id, let name = dto.name else { return nil }
        let kind: MediaKind
        switch dto.type {
        case .movie: kind = .movie
        case .series: kind = .series
        case .episode: kind = .episode
        default: return nil
        }

        // Episodes use the show's backdrop and logo, as the mobile app does.
        let backdrop: ImageRef? = if let tag = dto.backdropImageTags?.first {
            ImageRef(itemID: id, kind: .backdrop, tag: tag)
        } else if let parent = dto.parentBackdropItemID, let tag = dto.parentBackdropImageTags?.first {
            ImageRef(itemID: parent, kind: .backdrop, tag: tag)
        } else {
            nil
        }
        let preferredBackdrop: ImageRef? = if kind == .episode, let parent = dto.parentBackdropItemID, let tag = dto.parentBackdropImageTags?.first {
            ImageRef(itemID: parent, kind: .backdrop, tag: tag)
        } else {
            backdrop
        }
        let poster: ImageRef? = if kind == .episode, let series = dto.seriesID, let tag = dto.seriesPrimaryImageTag {
            ImageRef(itemID: series, kind: .primary, tag: tag)
        } else if let tag = dto.imageTags?["Primary"] {
            ImageRef(itemID: id, kind: .primary, tag: tag)
        } else {
            nil
        }
        let logo: ImageRef? = if let tag = dto.imageTags?["Logo"] {
            ImageRef(itemID: id, kind: .logo, tag: tag)
        } else if let parent = dto.parentLogoItemID, let tag = dto.parentLogoImageTag {
            ImageRef(itemID: parent, kind: .logo, tag: tag)
        } else {
            nil
        }

        return MediaItem(
            id: id,
            kind: kind,
            name: name,
            overview: dto.overview,
            year: dto.productionYear,
            runtimeMinutes: dto.runTimeTicks.map { Int(($0 / 600_000_000)) },
            officialRating: dto.officialRating,
            communityRating: dto.communityRating.map(Double.init),
            genres: dto.genres ?? [],
            seriesID: dto.seriesID,
            seriesName: dto.seriesName,
            seasonNumber: dto.parentIndexNumber,
            episodeNumber: dto.indexNumber,
            progress: dto.userData?.playedPercentage.map { $0 / 100 },
            playbackPositionTicks: dto.userData?.playbackPositionTicks,
            backdrop: preferredBackdrop,
            poster: poster,
            logo: logo
        )
    }
}
