import Foundation
import JellyfinAPI

/// The authorized requests and offline metadata for one original media file.
/// Requests contain credentials and must never be included in the download manifest.
public struct JellyfinDownloadPlan: Sendable {
    public let account: DownloadAccount
    public let item: MediaItem
    public let mediaSourceID: String
    public let delivery: DownloadDelivery
    public let container: String?
    public let technicalLine: String?
    public let versionTitle: String?
    public let expectedBytes: Int64?
    public let durationSeconds: Double?
    public let streams: [PlaybackStream]
    public let chapters: [PlaybackChapter]
    public let request: URLRequest
    /// Optional artwork sidecars: poster, episode still, backdrop and logo.
    public let artworkRequests: [DownloadArtwork: URLRequest]
    public let subtitleRequests: [DownloadSubtitlePlan]
    /// The metadata provider's title, so the Downloads card draws the same
    /// textless poster and logo as Home's cards while online.
    public let artworkTitle: CatalogTitle?

    public var posterRequest: URLRequest? { artworkRequests[.poster] }

    public init(account: DownloadAccount, item: MediaItem, mediaSourceID: String, container: String?,
                technicalLine: String?, versionTitle: String? = nil, expectedBytes: Int64?,
                durationSeconds: Double?, streams: [PlaybackStream], chapters: [PlaybackChapter],
                request: URLRequest, posterRequest: URLRequest? = nil,
                artworkRequests: [DownloadArtwork: URLRequest] = [:], subtitleRequests: [DownloadSubtitlePlan] = [],
                delivery: DownloadDelivery = .serverFile, artworkTitle: CatalogTitle? = nil) {
        self.account = account
        self.item = item
        self.mediaSourceID = mediaSourceID
        self.delivery = delivery
        self.container = container
        self.technicalLine = technicalLine
        self.versionTitle = versionTitle
        self.expectedBytes = expectedBytes
        self.durationSeconds = durationSeconds
        self.streams = streams
        self.chapters = chapters
        self.request = request
        var artwork = artworkRequests
        if let posterRequest, artwork[.poster] == nil { artwork[.poster] = posterRequest }
        self.artworkRequests = artwork
        self.subtitleRequests = subtitleRequests
        self.artworkTitle = artworkTitle?.cardArt
    }
}

public struct DownloadSubtitlePlan: Sendable {
    public let streamIndex: Int
    public let language: String?
    public let title: String?
    public let codec: String?
    public let isForced: Bool
    public let isDefault: Bool
    public let request: URLRequest

    public init(streamIndex: Int, language: String?, title: String?, codec: String?,
                isForced: Bool, isDefault: Bool, request: URLRequest) {
        self.streamIndex = streamIndex
        self.language = language
        self.title = title
        self.codec = codec
        self.isForced = isForced
        self.isDefault = isDefault
        self.request = request
    }
}

public enum DownloadResolutionError: LocalizedError, Equatable, Sendable {
    case permissionDenied
    case unsupportedItem
    case sourceUnavailable
    case unsupportedSource
    case wrongAccount
    case sourceChanged

    public var errorDescription: String? {
        switch self {
        case .permissionDenied: "Your Jellyfin account or this title does not allow downloads."
        case .unsupportedItem: "You can download movies and individual episodes."
        case .sourceUnavailable: "This file version is no longer available."
        case .unsupportedSource: "This file is not available for offline downloads."
        case .wrongAccount: "Sign in to the account that started this download."
        case .sourceChanged: "The file on the server has changed. Remove this download and start again."
        }
    }
}

extension JellyfinService {
    public var downloadAccount: DownloadAccount {
        DownloadAccount(server: session.server, userID: session.userID)
    }

    typealias DownloadHead = @Sendable (URLRequest) async throws -> HTTPURLResponse

    /// Resolve an original file without creating a streaming or transcoding session.
    /// An explicit version must still be present and downloadable. Never substitute
    /// another version or use a playback endpoint to bypass download permission.
    public func downloadPlan(for item: MediaItem, mediaSourceID: String? = nil,
                             metadata: MetadataClient? = nil) async throws -> JellyfinDownloadPlan {
        try await downloadPlan(for: item, mediaSourceID: mediaSourceID, metadata: metadata, head: Self.downloadHead)
    }

    // Inject only the HEAD transport so metadata requests still use the same SDK.
    /// The artwork saved with a download. A movie saves its own poster,
    /// backdrop and logo. An episode saves its own still, and the series
    /// poster, backdrop and logo, so Downloads can show the show offline.
    static func downloadArtwork(for item: MediaItem, detail: BaseItemDto) -> [DownloadArtwork: ImageRef] {
        let mapped = mediaItem(detail)
        var artwork: [DownloadArtwork: ImageRef] = [:]
        artwork[.poster] = item.poster ?? mapped?.poster
        artwork[.backdrop] = item.backdrop ?? mapped?.backdrop
        artwork[.logo] = item.logo ?? mapped?.logo
        if item.kind == .episode, let tag = detail.imageTags?["Primary"] {
            artwork[.still] = ImageRef(itemID: item.id, kind: .primary, tag: tag)
        }
        return artwork
    }

    func downloadPlan(for item: MediaItem, mediaSourceID: String?,
                      metadata: MetadataClient? = nil, head: DownloadHead) async throws -> JellyfinDownloadPlan {
        guard item.kind == .movie || item.kind == .episode,
              Self.downloadUUID(item.id) != nil else { throw DownloadResolutionError.unsupportedItem }
        // All media requests stay on the signed-in server. Do not persist
        // an account address with secret query data or URL credentials.
        guard let address = URLComponents(url: session.server, resolvingAgainstBaseURL: false),
              ["https", "http"].contains(address.scheme?.lowercased() ?? ""),
              address.host != nil, address.user == nil, address.password == nil,
              address.query == nil, address.fragment == nil else {
            throw DownloadResolutionError.unsupportedSource
        }
        guard let userID = Self.downloadUUID(session.userID) else {
            throw DownloadResolutionError.permissionDenied
        }
        let user = try await client.send(Paths.getUserByID(userID: session.userID)).value
        guard user.id.flatMap(Self.downloadUUID) == userID,
              user.policy?.enableContentDownloading == true else {
            throw DownloadResolutionError.permissionDenied
        }

        async let infoRequest = client.send(Paths.getPlaybackInfo(itemID: item.id, userID: session.userID)).value
        async let detailRequest = client.send(Paths.getItem(itemID: item.id, userID: session.userID)).value
        let (info, detail) = try await (infoRequest, detailRequest)
        guard Self.isDownloadItem(detail, id: item.id) else {
            throw DownloadResolutionError.unsupportedItem
        }

        let sources = info.mediaSources ?? []
        let source = try Self.downloadSource(in: sources, id: mediaSourceID)
        guard let sourceID = source.id else { throw DownloadResolutionError.unsupportedSource }

        // A grouped movie's CanDownload field refers to its primary file.
        // Check the selected file's own item, then let /Download enforce the
        // server's permission again at transfer time.
        let selectedDetail: BaseItemDto
        let delivery: DownloadDelivery
        var container: String? = source.container.flatMap { Self.downloadLabel($0, sourcePath: source.path) }
        let mediaRequest: URLRequest
        let expectedBytes: Int64?
        if source.protocol == .file {
            if Self.downloadUUID(sourceID) == Self.downloadUUID(item.id) {
                selectedDetail = detail
            } else {
                selectedDetail = try await client.send(Paths.getItem(itemID: sourceID, userID: session.userID)).value
            }
            guard Self.isDownloadItem(selectedDetail, id: sourceID),
                  selectedDetail.videoType == nil || selectedDetail.videoType == .videoFile else {
                throw DownloadResolutionError.unsupportedSource
            }
            guard selectedDetail.canDownload != false else { throw DownloadResolutionError.permissionDenied }
            delivery = .serverFile
            mediaRequest = downloadMediaRequest(session.server.appending(path: "Items/\(sourceID)/Download"))
            expectedBytes = source.size.flatMap { $0 > 0 ? Int64($0) : nil }
        } else {
            // A remote provider's PlaybackInfo path is not download authority.
            // Only the official, authorized endpoint can confirm that exact
            // version as downloadable, and it must explicitly redirect to it.
            guard detail.canDownload == true else { throw DownloadResolutionError.permissionDenied }
            guard detail.locationType == .fileSystem,
                  detail.videoType == nil || detail.videoType == .videoFile,
                  let path = source.path, let remoteURL = credentialFreeRemoteURL(path) else {
                throw DownloadResolutionError.unsupportedSource
            }
            let remote = try await authorizedRemoteFile(itemID: item.id, sourceID: sourceID, selectedURL: remoteURL, head: head)
            selectedDetail = detail
            delivery = .authorizedRemote
            mediaRequest = remote.request
            expectedBytes = remote.size
            if container == nil || container?.isEmpty == true { container = remote.container }
        }

        let streams = Self.streams(source).map { original in
            // Never retain provider URLs or file paths in stream labels.
            var stream = original
            stream.title = stream.title.flatMap { Self.downloadLabel($0, sourcePath: source.path) }
            stream.displayTitle = stream.displayTitle.flatMap { Self.downloadLabel($0, sourcePath: source.path) }
            stream.language = stream.language.flatMap { Self.downloadLabel($0, sourcePath: source.path) }
            stream.codec = stream.codec.flatMap { Self.downloadLabel($0, sourcePath: source.path) }
            stream.profile = stream.profile.flatMap { Self.downloadLabel($0, sourcePath: source.path) }
            stream.videoRange = stream.videoRange.flatMap { Self.downloadLabel($0, sourcePath: source.path) }
            return stream
        }
        let versions = Self.versions(sources, itemName: item.name)
        let version = versions.first { $0.id == sourceID }
        let versionTitle = version?.title.flatMap { Self.downloadLabel($0, sourcePath: source.path) }
        let technicalLine = version?.technicalLine.flatMap { Self.downloadLabel($0, sourcePath: source.path) }
        var duration = PlaybackTicks.seconds(source.runTimeTicks ?? selectedDetail.runTimeTicks)
        var snapshot = item
        if let resumeTicks = detail.userData?.playbackPositionTicks {
            snapshot.playbackPositionTicks = resumeTicks
        }
        // Jellyfin keeps genres and external IDs on the series, not its
        // episodes. Fetch the series item when genres are missing or when the
        // selected metadata provider needs the show's IMDb ID.
        let usesProviderMetadata = metadata.map { !$0.usesLibraryMetadata } ?? false
        let seriesID = snapshot.seriesID ?? detail.seriesID
        if snapshot.seriesID == nil { snapshot.seriesID = seriesID }
        var seriesDetail: BaseItemDto?
        if snapshot.kind == .episode, let seriesID, snapshot.genres.isEmpty || usesProviderMetadata {
            seriesDetail = try? await client.send(Paths.getItem(itemID: seriesID, userID: session.userID)).value
            if snapshot.genres.isEmpty, let genres = seriesDetail?.genres {
                snapshot.genres = genres
            }
        }
        var providerTitle: CatalogTitle?
        var providerEpisode: CatalogEpisode?
        if let metadata, !metadata.usesLibraryMetadata {
            let catalogKind: CatalogKind? = switch snapshot.kind {
            case .movie: .movie
            case .episode: .series
            case .series: nil
            }
            let imdbID = snapshot.kind == .movie ? detail.imdbID : seriesDetail?.imdbID
            if let catalogKind, let imdbID {
                providerTitle = try? await metadata.title(kind: catalogKind, imdbID: imdbID)
                try Task.checkCancellation()
            }
            if let providerTitle {
                if snapshot.kind == .movie {
                    if let name = providerTitle.name.nonBlank { snapshot.name = name }
                    if let overview = providerTitle.overview?.nonBlank { snapshot.overview = overview }
                    if let year = providerTitle.year { snapshot.year = year }
                    if let genres = providerTitle.genres?.compactMap(\.nonBlank), !genres.isEmpty {
                        snapshot.genres = genres
                    }
                    if let certification = providerTitle.certification?.nonBlank {
                        snapshot.officialRating = certification
                    }
                    if let rating = providerTitle.imdbRating { snapshot.communityRating = rating }
                    if let minutes = providerTitle.runtimeLabel.flatMap(Self.parseRuntimeMinutes) {
                        if snapshot.runtimeMinutes == nil { snapshot.runtimeMinutes = minutes }
                        if duration <= 0 { duration = Double(minutes * 60) }
                    }
                } else if snapshot.kind == .episode {
                    if let seriesName = providerTitle.name.nonBlank { snapshot.seriesName = seriesName }
                    if let genres = providerTitle.genres?.compactMap(\.nonBlank), !genres.isEmpty {
                        snapshot.genres = genres
                    }
                    let seasonNumber = snapshot.seasonNumber ?? detail.parentIndexNumber
                    let episodeNumber = snapshot.episodeNumber ?? detail.indexNumber
                    let coordinates = seasonNumber.flatMap { season in
                        episodeNumber.flatMap { EpisodeCoordinates(season: season, episode: $0) }
                    }
                    let episodeMeta = coordinates.flatMap { coords in
                        providerTitle.episodes?.first { $0.coordinates == coords }
                    }
                    providerEpisode = episodeMeta
                    let tmdbID = providerTitle.tmdbID
                        ?? seriesDetail?.providerIDs?.first { $0.key.lowercased() == "tmdb" }.flatMap { Int($0.value) }
                    var seasonFact: EpisodeMetadata?
                    if let tmdbID, let seasonNumber, let episodeNumber {
                        seasonFact = (try? await metadata.seasonFacts(tmdbID: tmdbID, season: seasonNumber))?[episodeNumber]
                        try Task.checkCancellation()
                    }
                    if let name = episodeMeta?.name.nonBlank { snapshot.name = name }
                    if let overview = episodeMeta?.overview?.nonBlank { snapshot.overview = overview }
                    if let rating = seasonFact?.rating ?? episodeMeta?.imdbRating ?? episodeMeta?.rating {
                        snapshot.communityRating = rating
                    }
                    let episodeMinutes = seasonFact?.runtimeMinutes
                        ?? episodeMeta?.runtimeLabel.flatMap(Self.parseRuntimeMinutes)
                    if let episodeMinutes {
                        if snapshot.runtimeMinutes == nil { snapshot.runtimeMinutes = episodeMinutes }
                        if duration <= 0 { duration = Double(episodeMinutes * 60) }
                    }
                }
            }
        }
        // Artwork is saved as a local sidecar. Do not retain online image refs
        // in records that must work without a server.
        var artworkRequests: [DownloadArtwork: URLRequest] = [:]
        for (kind, image) in Self.downloadArtwork(for: item, detail: detail) {
            guard Self.downloadUUID(image.itemID) != nil,
                  let url = imageURL(image, maxWidth: kind.maxWidth) else { continue }
            artworkRequests[kind] = downloadMediaRequest(url)
        }
        if let providerTitle {
            let posterURL = ArtworkURL.candidates([providerTitle.textlessPoster, providerTitle.poster],
                                                  usage: .poster,
                                                  pixelWidth: Double(DownloadArtwork.poster.maxWidth)).first
            let backdropURL = ArtworkURL.hero(providerTitle).first
            let logoURL = providerTitle.logo
            let stillURL = snapshot.kind == .episode
                ? ArtworkURL.candidates([providerEpisode?.thumbnail], usage: .episode).first
                : nil
            let providerArtwork: [(DownloadArtwork, URL?)] = [
                (.poster, posterURL),
                (.backdrop, backdropURL),
                (.logo, logoURL),
                (.still, stillURL),
            ]
            for (kind, url) in providerArtwork {
                if let url, let request = Self.publicArtworkRequest(url) {
                    artworkRequests[kind] = request
                }
            }
        }
        snapshot.poster = nil
        snapshot.backdrop = nil
        snapshot.logo = nil
        if delivery == .authorizedRemote {
            // Do not persist either the signed source link or its final
            // redirected URL even if a provider included one in display text.
            let privateLinks = [source.path, mediaRequest.url?.absoluteString].compactMap { $0 }.filter { !$0.isEmpty }
            func safeText(_ text: String?) -> String? {
                text.flatMap { value in
                    privateLinks.contains(where: { value.contains($0) }) ? nil : value
                }
            }
            snapshot.name = safeText(snapshot.name) ?? "Video"
            snapshot.overview = safeText(snapshot.overview)
            snapshot.officialRating = safeText(snapshot.officialRating)
            snapshot.genres = snapshot.genres.compactMap { safeText($0) }
            snapshot.seriesID = safeText(snapshot.seriesID)
            snapshot.seriesName = safeText(snapshot.seriesName)
        }

        // Store chapter markers without network image URLs.
        let chapters = (selectedDetail.chapters ?? detail.chapters ?? []).compactMap { chapter -> PlaybackChapter? in
            guard let ticks = chapter.startPositionTicks, ticks >= 0 else { return nil }
            return PlaybackChapter(name: chapter.name.flatMap { Self.downloadLabel($0, sourcePath: source.path) },
                                   startSeconds: PlaybackTicks.seconds(ticks))
        }.sorted { $0.startSeconds < $1.startSeconds }

        let subtitles = streams
            .filter { $0.kind == .subtitle && $0.isExternal && $0.isTextSubtitle && $0.index >= 0 }
            .map { stream in
                let url = session.server.appending(path: "Videos/\(item.id)/\(sourceID)/Subtitles/\(stream.index)/Stream.vtt")
                return DownloadSubtitlePlan(streamIndex: stream.index, language: stream.language,
                                            title: stream.title ?? stream.displayTitle, codec: "webvtt",
                                            isForced: stream.isForced, isDefault: stream.isDefault,
                                            request: downloadMediaRequest(url))
            }
        return JellyfinDownloadPlan(
            account: downloadAccount, item: snapshot, mediaSourceID: sourceID,
            container: container, technicalLine: technicalLine, versionTitle: versionTitle,
            expectedBytes: expectedBytes,
            durationSeconds: duration > 0 ? duration : nil, streams: streams, chapters: chapters,
            request: mediaRequest, artworkRequests: artworkRequests, subtitleRequests: subtitles, delivery: delivery,
            artworkTitle: providerTitle
        )
    }

    /// Resolve fresh authorization for the same file, including policy checks.
    /// A changed known file size requires a new download instead of mixing bytes.
    public func downloadRequest(for record: DownloadRecord) async throws -> URLRequest {
        try await downloadRequest(for: record, head: Self.downloadHead)
    }

    func downloadRequest(for record: DownloadRecord, head: DownloadHead) async throws -> URLRequest {
        guard record.account == downloadAccount else { throw DownloadResolutionError.wrongAccount }
        let plan = try await downloadPlan(for: record.item, mediaSourceID: record.mediaSourceID, head: head)
        guard plan.delivery == record.delivery else { throw DownloadResolutionError.sourceChanged }
        if let previousSize = record.expectedBytes, let newSize = plan.expectedBytes, previousSize != newSize {
            throw DownloadResolutionError.sourceChanged
        }
        return plan.request
    }

    private func downloadMediaRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpMethod = "GET"
        request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return request
    }

    private static func publicArtworkRequest(_ url: URL) -> URLRequest? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.host?.isEmpty == false,
              components.user == nil, components.password == nil, components.fragment == nil,
              let cleanURL = components.url else { return nil }
        var request = URLRequest(url: cleanURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        return request
    }

    private static func parseRuntimeMinutes(_ label: String) -> Int? {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.wholeMatch(of: /(?i)(\d+)\s*(?:m|min|mins|minutes)?\.?/),
              let minutes = Int(match.1), minutes > 0 else { return nil }
        return minutes
    }

    private func authorizedRemoteFile(itemID: String, sourceID: String, selectedURL: URL,
                                      head: DownloadHead) async throws -> (request: URLRequest, size: Int64, container: String?) {
        var endpoint = URLComponents(url: session.server.appending(path: "Items/\(itemID)/Download"),
                                     resolvingAgainstBaseURL: false)
        endpoint?.queryItems = [URLQueryItem(name: "MediaSourceId", value: sourceID)]
        guard let downloadURL = endpoint?.url else { throw DownloadResolutionError.unsupportedSource }
        var request = downloadMediaRequest(downloadURL)
        request.httpMethod = "HEAD"
        request.httpShouldHandleCookies = false

        // Do not let the authenticated request follow a redirect. Only verify it.
        let authorized = try await Self.performDownloadHead(request, head: head)
        guard authorized.statusCode != 401, authorized.statusCode != 403 else {
            throw DownloadResolutionError.permissionDenied
        }
        guard Self.isDownloadRedirect(authorized.statusCode),
              let location = authorized.value(forHTTPHeaderField: "Location"),
              let redirected = credentialFreeRemoteURL(location),
              redirected.absoluteString == selectedURL.absoluteString else {
            throw DownloadResolutionError.unsupportedSource
        }

        // Probe remote origin independently. Follow redirects explicitly so that
        // every hop uses a new credential-free HTTPS HEAD request. Never copy
        // Jellyfin headers, cookies or a provider response into a request.
        var current = redirected
        for _ in 0..<6 {
            var probe = Self.remoteFileRequest(current)
            probe.httpMethod = "HEAD"
            let response = try await Self.performDownloadHead(probe, head: head)
            if Self.isDownloadRedirect(response.statusCode) {
                guard let location = response.value(forHTTPHeaderField: "Location"),
                      let resolved = URL(string: location, relativeTo: current)?.absoluteURL,
                      let next = credentialFreeRemoteURL(resolved.absoluteString) else {
                    throw DownloadResolutionError.unsupportedSource
                }
                current = next
                continue
            }
            guard response.statusCode == 200,
                  let length = response.value(forHTTPHeaderField: "Content-Length"),
                  let size = Int64(length), size > 0,
                  Self.downloadBinaryMIME(response.value(forHTTPHeaderField: "Content-Type")),
                  response.value(forHTTPHeaderField: "Content-Encoding").map({ $0.lowercased() == "identity" }) ?? true else {
                throw DownloadResolutionError.unsupportedSource
            }
            // The HEAD response is authoritative. Providers' metadata sizes
            // can be approximate or refer to a different package of files.
            return (Self.remoteFileRequest(current), size, Self.remoteContainer(url: current, mime: response.value(forHTTPHeaderField: "Content-Type")))
        }
        throw DownloadResolutionError.unsupportedSource
    }

    private static func performDownloadHead(_ request: URLRequest, head: DownloadHead) async throws -> HTTPURLResponse {
        do {
            let response = try await head(request)
            guard response.url?.absoluteString == request.url?.absoluteString else {
                throw DownloadResolutionError.unsupportedSource
            }
            return response
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as DownloadResolutionError {
            throw error
        } catch {
            if Task.isCancelled { throw CancellationError() }
            // A provider URL can contain a signed query. Do not surface URL
            // session errors that could include it in UI or durable records.
            throw DownloadResolutionError.sourceUnavailable
        }
    }

    private static func remoteFileRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return request
    }

    private static func isDownloadRedirect(_ status: Int) -> Bool {
        [301, 302, 303, 307, 308].contains(status)
    }

    /// A signed provider query is valid, but it must not carry the active
    /// Jellyfin token even if the server supplied that URL itself.
    private func credentialFreeRemoteURL(_ value: String) -> URL? {
        guard let url = Self.httpsFileURL(value) else { return nil }
        let token = session.accessToken
        guard !token.isEmpty else { return url }
        var text = url.absoluteString
        for _ in 0..<3 {
            guard !text.contains(token) else { return nil }
            guard let decoded = text.removingPercentEncoding, decoded != text else { break }
            text = decoded
        }
        return url
    }

    private static func httpsFileURL(_ value: String) -> URL? {
        guard let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              components.host?.isEmpty == false, components.user == nil,
              components.password == nil, components.fragment == nil,
              let url = components.url else { return nil }
        guard !["strm", "iso", "m3u", "m3u8", "mpd"].contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    private static func downloadBinaryMIME(_ mime: String?) -> Bool {
        guard let type = mime?.split(separator: ";").first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !type.contains("mpegurl"), !type.contains("playlist") else { return false }
        return type.hasPrefix("video/") ||
            ["application/octet-stream", "binary/octet-stream", "application/x-matroska", "application/mp4"].contains(type)
    }

    private static func remoteContainer(url: URL, mime: String?) -> String? {
        let pathExtension = url.pathExtension.lowercased()
        let known = ["mkv", "mp4", "m4v", "mov", "avi", "webm", "ts", "m2ts", "mpg", "mpeg", "wmv", "flv", "ogv"]
        if known.contains(pathExtension) { return pathExtension }
        let type = mime?.split(separator: ";").first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch type {
        case "video/x-matroska", "application/x-matroska": return "mkv"
        case "video/mp4", "application/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "video/webm": return "webm"
        case "video/mp2t": return "ts"
        case "video/mpeg": return "mpeg"
        default: return nil
        }
    }

    private static func downloadLabel(_ value: String, sourcePath: String?) -> String? {
        guard !value.lowercased().contains("://"),
              sourcePath.map({ $0.isEmpty || !value.contains($0) }) ?? true else { return nil }
        return value
    }

    private static func downloadHead(_ request: URLRequest) async throws -> HTTPURLResponse {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration, delegate: DownloadNoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DownloadResolutionError.unsupportedSource }
        return http
    }

    private final class DownloadNoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func isDownloadItem(_ detail: BaseItemDto, id: String) -> Bool {
        guard let expectedID = downloadUUID(id) else { return false }
        return detail.id.flatMap(downloadUUID) == expectedID
            && (detail.type == .movie || detail.type == .episode)
            && detail.isFolder != true
            && detail.isPlaceHolder != true
            && (detail.locationType == nil || detail.locationType == .fileSystem)
    }

    static func downloadSource(in sources: [MediaSourceInfo], id: String?) throws -> MediaSourceInfo {
        let source: MediaSourceInfo
        if let id {
            guard let requestedUUID = downloadUUID(id),
                  let match = sources.first(where: { $0.id.flatMap(downloadUUID) == requestedUUID }) else {
                throw DownloadResolutionError.sourceUnavailable
            }
            source = match
        } else {
            guard let first = sources.first else { throw DownloadResolutionError.sourceUnavailable }
            source = first
        }
        guard source.id.flatMap(downloadUUID) != nil,
              (source.protocol == .file && source.isRemote != true) ||
                (source.protocol == .http && source.isRemote == true),
              source.isInfiniteStream != true,
              source.requiresOpening != true,
              source.requiresClosing != true,
              source.requiresLooping != true,
              source.liveStreamID?.isEmpty != false,
              source.openToken?.isEmpty != false,
              source.requiredHTTPHeaders?.isEmpty != false,
              source.type != .placeholder,
              source.videoType == nil || source.videoType == .videoFile,
              source.isoType == nil else {
            throw DownloadResolutionError.unsupportedSource
        }
        if let container = source.container,
           container.lowercased().split(separator: ",").contains(where: {
               ["hls", "m3u", "m3u8", "dash", "mpd", "strm", "iso"].contains($0.trimmingCharacters(in: .whitespacesAndNewlines))
           }) {
            throw DownloadResolutionError.unsupportedSource
        }
        if source.protocol == .http {
            guard let path = source.path, httpsFileURL(path) != nil else {
                throw DownloadResolutionError.unsupportedSource
            }
        } else if let path = source.path {
            let lower = path.lowercased()
            let extensionName = (path as NSString).pathExtension.lowercased()
            guard !lower.contains("://"),
                  !["strm", "iso", "m3u", "m3u8", "mpd"].contains(extensionName) else {
                throw DownloadResolutionError.unsupportedSource
            }
        }
        return source
    }

    /// Jellyfin returns GUIDs both with and without dashes. Parsing prevents
    /// malformed, remote-plugin and path-like IDs from becoming URL segments.
    static func downloadUUID(_ value: String) -> UUID? {
        if let uuid = UUID(uuidString: value) { return uuid }
        guard value.utf8.count == 32, value.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { return nil }
        let digits = Array(value)
        let formatted = [String(digits[0..<8]), String(digits[8..<12]), String(digits[12..<16]),
                         String(digits[16..<20]), String(digits[20..<32])].joined(separator: "-")
        return UUID(uuidString: formatted)
    }
}
