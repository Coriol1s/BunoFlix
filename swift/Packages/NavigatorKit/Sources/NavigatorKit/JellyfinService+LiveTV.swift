import Foundation
import Get
import JellyfinAPI

/// Why a channel did not open, in words for the player's error screen.
public enum LiveError: LocalizedError, Sendable {
    case refused(String)
    case noFormat(String)

    public var errorDescription: String? {
        switch self {
        case let .refused(code): "Jellyfin gave no stream (\(code))."
        case let .noFormat(container): "Jellyfin offered no format this app can play (source: \(container))."
        }
    }
}

private struct LiveCategory: Decodable, Sendable {
    let id: String
    let name: String
    let channelCount: Int
}

private struct LiveCategoryPage: Decodable, Sendable {
    struct Item: Decodable, Sendable {
        let id: String
        let name: String?
        enum CodingKeys: String, CodingKey { case id = "Id", name = "Name" }
    }
    let items: [Item]
    enum CodingKeys: String, CodingKey { case items = "Items" }
}

/// When the server last read its channel list and guide.
public struct LiveGuideState: Sendable, Equatable {
    public var taskID: String
    public var updatedAt: Date?
    public var isRunning: Bool
}

extension JellyfinService {
    // MARK: Lists

    /// The Sports tab, from the server's channels and guide, sorted into `groups`.
    public func livePage(groups: [LiveGroupSource], everyChannel: Bool = false, now: Date = Date()) async throws -> LivePage {
        let channelQuery = Paths.GetLiveTvChannelsParameters(
            userID: session.userID, limit: 1000, enableImages: true, fields: [.genres, .overview], isAddCurrentProgram: true
        )
        let programQuery = Paths.GetLiveTvProgramsParameters(
            userID: session.userID, maxStartDate: now.addingTimeInterval(4 * 86_400), minEndDate: now, isSports: true,
            limit: 400, sortBy: [.startDate], enableImages: true, fields: [.genres, .overview], enableTotalRecordCount: false
        )
        let guideRequest = Paths.getLiveTvPrograms(parameters: programQuery)
        async let programRequest = try? client.send(guideRequest).value
        let channels = try await client.send(Paths.getLiveTvChannels(parameters: channelQuery)).value.items ?? []
        // the guide is extra: channels alone can be watched.
        let programs = await programRequest?.items ?? []

        let listed = channels.compactMap { Self.listing(channel: $0, program: $0.currentProgram) }
        let byID = Dictionary(listed.map { ($0.channelID, $0) }, uniquingKeysWith: { first, _ in first })
        let guide = programs.compactMap { program -> LiveListing? in
            guard let id = program.channelID, let channel = byID[id] else { return nil }
            return Self.listing(channel, program: program)
        }
        return await Self.page(listed, guide, groups, everyChannel: everyChannel, now: now)
    }

    /// Reading hundreds of names takes a moment, so off the main thread.
    @concurrent
    private static func page(_ listed: [LiveListing], _ guide: [LiveListing], _ sources: [LiveGroupSource], everyChannel: Bool,
                             now: Date) async -> LivePage {
        var page = LivePage()
        page.board = LiveSportsBoard.build(channels: listed, programs: guide, now: now, everyChannel: everyChannel)
        guard !sources.isEmpty else { return page }
        let all = LiveSportsBoard.build(channels: listed, programs: [], now: now, everyChannel: true)
        let byID = Dictionary((all.live + all.channels).map { ($0.channelID, $0) }, uniquingKeysWith: { first, _ in first })
        page.every = listed.compactMap { byID[$0.channelID] }
        page.groups = LiveGroup.build(channels: page.every, listings: listed, sources: sources)
        return page
    }

    /// The groups from the "Live TV Categories" plugin, or nil without it.
    public func pluginLiveGroups() async -> [LiveGroupSource]? {
        guard let categories = try? await client.send(Request<[LiveCategory]>(path: "/LiveTvCategories", method: "GET")).value,
              !categories.isEmpty else { return nil }
        var out: [LiveGroupSource] = []
        for category in categories.prefix(60) {
            var ids: [LiveGroupSource.Channel] = []
            while ids.count < category.channelCount {
                let request = Request<LiveCategoryPage>(path: "/LiveTvCategories/\(category.id)/Channels", method: "GET", query: [
                    ("startIndex", String(ids.count)), ("limit", "250"), ("addCurrentProgram", "false"),
                ])
                guard let page = try? await client.send(request).value, !page.items.isEmpty else { break }
                ids += page.items.map { LiveGroupSource.Channel(id: $0.id, name: $0.name ?? "") }
            }
            if !ids.isEmpty { out.append(LiveGroupSource(name: category.name, channels: ids)) }
        }
        return out.isEmpty ? nil : out
    }

    static func listing(channel: BaseItemDto, program: BaseItemDto?) -> LiveListing? {
        guard let id = channel.id, let name = channel.name else { return nil }
        let image = channel.imageTags?["Primary"].map { ImageRef(itemID: id, kind: .primary, tag: $0) }
        let bare = LiveListing(channelID: id, channelName: name, channelNumber: channel.channelNumber ?? channel.number, channelImage: image,
                               genres: channel.genres ?? [])
        return program.map { listing(bare, program: $0) } ?? bare
    }

    private static func listing(_ channel: LiveListing, program: BaseItemDto) -> LiveListing {
        var out = channel
        out.programID = program.id
        out.name = program.name
        out.detail = program.episodeTitle
        out.start = program.startDate
        out.end = program.endDate
        out.genres = (program.genres ?? []) + channel.genres
        out.isSports = program.isSports == true
        if let id = program.id, let tag = program.imageTags?["Primary"] { out.image = ImageRef(itemID: id, kind: .primary, tag: tag) }
        else if let id = program.id, let tag = program.imageTags?["Thumb"] { out.image = ImageRef(itemID: id, kind: .thumb, tag: tag) }
        return out
    }

    // MARK: The server's guide

    /// Nil for people who are not administrators of the server.
    public func liveGuideState() async -> LiveGuideState? {
        guard let tasks = try? await client.send(Paths.getTasks()).value,
              let task = tasks.first(where: { $0.key == "RefreshGuide" }), let id = task.id else { return nil }
        return LiveGuideState(taskID: id, updatedAt: task.lastExecutionResult?.endTimeUtc, isRunning: task.state == .running)
    }

    /// Has the server read its channel lists and guide again.
    public func refreshLiveGuide(_ state: LiveGuideState) async throws {
        try await client.send(Paths.startTask(taskID: state.taskID))
    }

    // MARK: Playback

    /// Opens a channel. The server connects to its source and either passes
    /// the stream on as it comes or repackages it, as the player needs.
    public func liveSession(channelID: String, client playerClient: PlaybackClient, streamingQuality: StreamingQuality = .original,
                            fromSource: Bool = false) async throws -> PlaybackSession {
        var body = Self.playbackInfoRequest(client: playerClient, userID: session.userID, streamingQuality: streamingQuality)
        body.deviceProfile = DeviceProfiles.live(for: playerClient, streamingQuality: streamingQuality)
        body.isAutoOpenLiveStream = true
        let capped = streamingQuality != .original || BunoPlaybackCaps.active
        if capped { body.enableDirectPlay = false }
        var info = try await openChannel(channelID, body)
        if fromSource, playerClient == .aether, !capped, let source = info.mediaSources?.first(where: { $0.id != nil }), let sourceID = source.id,
           let address = Self.sourceAddress(source) {
            let streams = Self.streams(source)
            var session = PlaybackSession(
                itemID: channelID, mediaSourceID: sourceID, playSessionID: info.playSessionID, url: address.url, httpHeaders: address.headers,
                method: .directPlay, container: source.container, streams: streams, technicalLine: Self.technicalLine(streams),
                hasSegments: false, streamingQuality: streamingQuality
            )
            session.isLive = true
            session.isFromSource = true
            session.liveStreamID = source.liveStreamID
            return session
        }
        // a stream that can't be handed over as it is, though the server says
        // so: ask again for it repackaged.
        if let first = info.mediaSources?.first, first.transcodingURL == nil, !Self.passesThrough(first) || playerClient != .aether {
            if let id = first.liveStreamID { try? await closeLiveStream(id) }
            body.enableDirectPlay = false
            body.enableDirectStream = false
            info = try await openChannel(channelID, body)
        }
        guard let source = info.mediaSources?.first(where: { $0.id != nil }), let sourceID = source.id else {
            throw LiveError.refused(info.errorCode?.rawValue ?? "no stream")
        }

        let url: URL
        let headers: [String: String]
        let method: PlaybackMethod
        if playerClient == .aether, !capped, Self.passesThrough(source) {
            url = try Self.liveStreamURL(server: session.server, channelID: channelID, sourceID: sourceID,
                                         liveStreamID: source.liveStreamID, playSessionID: info.playSessionID)
            headers = ["Authorization": authorizationHeader]
            method = .directPlay
        } else if let path = source.transcodingURL, path.contains(".m3u8"), let repackaged = URL(string: session.server.absoluteString + path) {
            url = repackaged
            headers = [:]
            method = source.isSupportsDirectStream == true && !capped ? .directStream : .transcode
        } else {
            if let id = source.liveStreamID { try? await closeLiveStream(id) }
            throw LiveError.noFormat(source.container ?? "unknown")
        }

        let streams = Self.streams(source)
        var session = PlaybackSession(
            itemID: channelID, mediaSourceID: sourceID, playSessionID: info.playSessionID, url: url, httpHeaders: headers,
            method: method, container: source.container, streams: streams, technicalLine: Self.technicalLine(streams),
            hasSegments: false, streamingQuality: streamingQuality
        )
        session.isLive = true
        session.liveStreamID = source.liveStreamID
        return session
    }

    private func openChannel(_ id: String, _ body: PlaybackInfoDto) async throws -> PlaybackInfoResponse {
        try await client.send(Paths.getPostedPlaybackInfo(itemID: id, body)) {
            $0.timeoutInterval = Self.playbackInfoTimeout
        }.value
    }

    /// The channel's own address, for an HLS channel this device can reach by
    /// itself. The player reads those better than the server's converter,
    /// which gives up on many of them.
    static func sourceAddress(_ source: MediaSourceInfo) -> (url: URL, headers: [String: String])? {
        guard source.isRemote == true, let path = source.path else { return nil }
        var headers = source.requiredHTTPHeaders ?? [:]
        // playlists for other players put headers after the address: "…m3u8|Referer=…&User-Agent=…".
        let parts = path.split(separator: "|", maxSplits: 1).map(String.init)
        guard let first = parts.first, let url = URL(string: first), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        let container = source.container?.lowercased() ?? ""
        guard url.pathExtension.lowercased() == "m3u8" || container.contains("hls") || first.lowercased().contains(".m3u8") else { return nil }
        if parts.count > 1 {
            for pair in parts[1].split(separator: "&") {
                let field = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard field.count == 2 else { continue }
                headers[field[0]] = field[1].removingPercentEncoding ?? field[1]
            }
        }
        return (url, headers)
    }

    /// The last thing the server's converter complained about, for an
    /// administrator. Without addresses, which can carry keys.
    public func converterProblem(since: Date) async -> String? {
        guard let logs = try? await client.send(Paths.getServerLogs).value else { return nil }
        let newest = logs.filter { $0.name.hasPrefix("FFmpeg.") }
            .max { ($0.dateModified ?? .distantPast) < ($1.dateModified ?? .distantPast) }
        guard let newest, let date = newest.dateModified, date >= since,
              let text = try? await client.send(Paths.getLogFile(name: newest.name)).value else { return nil }
        return Self.converterProblem(in: text)
    }

    /// Whether that complaint is about the channel's source and not about how
    /// it was asked for: gone, broken or not answering.
    public static func isSourceDown(_ problem: String) -> Bool {
        problem.range(of: #"\b(404|410|50\d|5XX)\b|not found|bad gateway|connection refused|timed out|unavailable"#,
                      options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func converterProblem(in log: String) -> String? {
        let lines = log.split(whereSeparator: \.isNewline).suffix(60).map { line in
            String(line)
                .replacingOccurrences(of: #"(https?|file|crypto|hls)[:+]\S+"#, with: "…", options: .regularExpression)
                .replacingOccurrences(of: #"\[[^\]]*@ 0x[0-9a-f]+\]\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
        let signs = #"error|failed|invalid|denied|forbidden|not found|unauthorized|refused|timed out|not in allowed|unsupported|no such|unable"#
        let found = lines.filter { $0.range(of: signs, options: [.regularExpression, .caseInsensitive]) != nil }
        var unique: [String] = []
        for line in found where !unique.contains(line) { unique.append(line) }
        return unique.isEmpty ? nil : unique.prefix(2).map { String($0.prefix(160)) }.joined(separator: " / ")
    }

    /// Whether the server can hand the stream over untouched. It can for one
    /// continuous stream (MPEG-TS), but an HLS channel is a list of addresses
    /// that only make sense at its source, so the server repackages those.
    static func passesThrough(_ source: MediaSourceInfo) -> Bool {
        guard source.isSupportsDirectPlay == true || source.isSupportsDirectStream == true else { return false }
        let container = source.container?.lowercased() ?? ""
        if container.contains("hls") || container.contains("m3u8") || container.contains("dash") { return false }
        let path = source.path?.lowercased() ?? ""
        return !path.contains(".m3u8") && !path.contains(".mpd")
    }

    static func liveStreamURL(server: URL, channelID: String, sourceID: String, liveStreamID: String?, playSessionID: String?) throws -> URL {
        var components = URLComponents(url: server.appending(path: "Videos/\(channelID)/stream.ts"), resolvingAgainstBaseURL: false)
        var query = [URLQueryItem(name: "static", value: "true"), URLQueryItem(name: "mediaSourceId", value: sourceID)]
        if let liveStreamID { query.append(URLQueryItem(name: "liveStreamId", value: liveStreamID)) }
        if let playSessionID { query.append(URLQueryItem(name: "playSessionId", value: playSessionID)) }
        components?.queryItems = query
        guard let url = components?.url else { throw ServiceError.noPlayableSource }
        return url
    }

    /// Lets go of a channel, so the server drops its connection to the source.
    public func closeLiveStream(_ id: String) async throws {
        try await client.send(Paths.closeLiveStream(liveStreamID: id))
    }
}
