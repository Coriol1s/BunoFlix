import Foundation
import JellyfinAPI

extension JellyfinService {
    // MARK: Playback session

    /// Asks the server how to play an item on the given player, and gathers
    /// what the player shows around the video: streams, external subtitles,
    /// chapters, file versions and the resume point.
    ///
    /// AetherEngine direct plays the original file unless a quality cap
    /// requires HLS. AVPlayer direct plays what Apple decodes and takes the
    /// server's HLS otherwise.
    ///
    /// `mediaSourceID` picks one of the item's versions (see
    /// `mediaVersions(for:)`). Nil, or an ID the server no longer lists,
    /// plays the server's first source, which is its default.
    public func playbackSession(for item: MediaItem, client playerClient: PlaybackClient, mediaSourceID: String? = nil, streamingQuality: StreamingQuality = .original) async throws -> PlaybackSession {
        let body = Self.playbackInfoRequest(client: playerClient, userID: session.userID, streamingQuality: streamingQuality)
        async let infoRequest = client.send(Paths.getPostedPlaybackInfo(itemID: item.id, body)) {
            $0.timeoutInterval = Self.playbackInfoTimeout
        }.value
        async let detailRequest = playbackDetail(itemID: item.id)
        let info = try await infoRequest
        let detail = await detailRequest

        let sources = info.mediaSources ?? []
        guard let source = Self.source(in: sources, id: mediaSourceID), let sourceID = source.id else {
            throw ServiceError.noPlayableSource
        }

        let streams = Self.streams(source)
        let resumeTicks = detail?.userData?.playbackPositionTicks ?? item.playbackPositionTicks
        let duration = PlaybackTicks.seconds(source.runTimeTicks ?? detail?.runTimeTicks)

        let url: URL
        let headers: [String: String]
        let method = try Self.playbackMethod(for: source, client: playerClient, streamingQuality: streamingQuality)
        if method == .directPlay {
            let usesHeader = playerClient == .aether
            url = try Self.staticStreamURL(server: session.server, itemID: item.id, sourceID: sourceID, playSessionID: info.playSessionID, apiKey: usesHeader ? nil : session.accessToken)
            headers = usesHeader ? ["Authorization": authorizationHeader] : [:]
        } else {
            guard let path = source.transcodingURL, let transcode = URL(string: session.server.absoluteString + path) else {
                throw ServiceError.noPlayableSource
            }
            url = transcode
            headers = [:]
        }

        return PlaybackSession(
            itemID: item.id,
            mediaSourceID: sourceID,
            playSessionID: info.playSessionID,
            url: url,
            httpHeaders: headers,
            method: method,
            startSeconds: PlaybackTicks.seconds(resumeTicks),
            durationSeconds: duration > 0 ? duration : nil,
            container: source.container,
            streams: streams,
            externalSubtitles: Self.externalSubtitles(streams, server: session.server, itemID: item.id, sourceID: sourceID, apiKey: session.accessToken),
            secondarySubtitleURLs: SecondarySubtitle.vttURLs(streams, server: session.server, itemID: item.id, sourceID: sourceID, apiKey: session.accessToken),
            chapters: Self.chapters(detail?.chapters ?? [], server: session.server, itemID: item.id),
            versions: Self.versions(sources, itemName: item.name),
            technicalLine: Self.technicalLine(streams),
            hasSegments: source.hasSegments,
            trackDefaults: ServerTrackDefaults(audioIndex: source.defaultAudioStreamIndex, subtitleIndex: source.defaultSubtitleStreamIndex),
            streamingQuality: streamingQuality,
            trickplay: TrickplaySource(item: detail, server: session.server, itemID: item.id,
                                       mediaSourceID: sourceID, authorization: authorizationHeader)
        )
    }

    /// The item's file versions, in the server's order, for a version
    /// picker. Pass a version's `id` to `playbackSession(for:client:mediaSourceID:)`.
    /// An item can have many: a Stremio-backed server lists dozens of
    /// releases for one movie.
    public func mediaVersions(for item: MediaItem) async throws -> [MediaVersion] {
        let info = try await client.send(Paths.getPlaybackInfo(itemID: item.id, userID: session.userID)) {
            $0.timeoutInterval = Self.playbackInfoTimeout
        }.value
        return Self.versions(info.mediaSources ?? [], itemName: item.name)
    }

    static func playbackInfoRequest(client: PlaybackClient, userID: String, streamingQuality: StreamingQuality) -> PlaybackInfoDto {
        PlaybackInfoDto(
            deviceProfile: DeviceProfiles.profile(for: client, streamingQuality: streamingQuality),
            enableDirectPlay: true,
            enableDirectStream: true,
            enableTranscoding: true,
            maxStreamingBitrate: streamingQuality.maxBitrate ?? DeviceProfiles.maxBitrate,
            userID: userID
        )
    }

    /// Honor the server's decision when capped, but keep Aether's original
    /// path unchanged even for formats the server thinks it cannot play.
    static func playbackMethod(for source: MediaSourceInfo, client: PlaybackClient, streamingQuality: StreamingQuality) throws -> PlaybackMethod {
        if client == .aether, streamingQuality == .original, !BunoPlaybackCaps.active { return .directPlay }
        let exceedsCap = streamingQuality.maxBitrate.map { cap in
            source.bitrate.map { $0 > cap } ?? false
        } ?? false
        if source.isSupportsDirectPlay == true, !exceedsCap { return .directPlay }
        guard source.transcodingURL != nil else { throw ServiceError.noPlayableSource }
        // a remux cannot lower the bitrate, so an over-cap file needs a transcode.
        return source.isSupportsDirectStream == true && !exceedsCap ? .directStream : .transcode
    }

    /// How long a playback lookup may wait for the server's first byte.
    // a stremio-backed server gathers every add-on's releases on the first
    // lookup for a title: 6 to 11 s measured, more with many add-ons. the
    // session's 15 s idle timeout made play fail on those titles.
    public static let playbackInfoTimeout: TimeInterval = 60

    /// The requested source, or the server's first when the ID is nil or
    /// gone. Sources without an ID cannot be played and are skipped.
    static func source(in sources: [MediaSourceInfo], id: String?) -> MediaSourceInfo? {
        let playable = sources.filter { $0.id != nil }
        if let id, let match = playable.first(where: { $0.id == id }) { return match }
        return playable.first
    }

    /// The item with chapters and the latest resume point. Playback still
    /// opens without it.
    private func playbackDetail(itemID: String) async -> BaseItemDto? {
        // the single item response already carries trickplay, chapters and user data
        // (checked on jellyfin 12.4), so no field list or second query is needed.
        try? await client.send(Paths.getItem(itemID: itemID, userID: session.userID)).value
    }

    /// The header that signs media requests, in Jellyfin's `MediaBrowser` form.
    public var authorizationHeader: String {
        let configuration = client.configuration
        return Self.authorization(
            client: configuration.client,
            device: configuration.deviceName,
            deviceID: configuration.deviceID,
            version: configuration.version,
            token: session.accessToken
        )
    }

    static func authorization(client: String, device: String, deviceID: String, version: String, token: String?) -> String {
        func quote(_ value: String) -> String {
            "\"" + value.filter { !"\"\\\r\n".contains($0) } + "\""
        }
        var header = "MediaBrowser Client=\(quote(client)), Device=\(quote(device)), DeviceId=\(quote(deviceID)), Version=\(quote(version))"
        if let token { header += ", Token=\(quote(token))" }
        return header
    }

    // MARK: Reporting

    /// Tells the server where playback is, so Continue Watching, other apps
    /// and the dashboard see the position.
    public func reportPlayback(
        _ event: PlaybackReportSchedule.Event,
        session playback: PlaybackSession,
        positionSeconds: Double,
        isPaused: Bool,
        audioStreamIndex: Int? = nil,
        subtitleStreamIndex: Int? = nil,
        failed: Bool = false
    ) async throws {
        let ticks = playback.isLive ? nil : PlaybackTicks.ticks(positionSeconds)
        switch event {
        case .start, .progress:
            let state = PlaybackStateInfo(
                audioStreamIndex: audioStreamIndex,
                canSeek: !playback.isLive,
                isPaused: isPaused,
                itemID: playback.itemID,
                liveStreamID: playback.liveStreamID,
                mediaSourceID: playback.mediaSourceID,
                playMethod: PlayMethod(rawValue: playback.method.rawValue),
                playSessionID: playback.playSessionID,
                positionTicks: ticks,
                subtitleStreamIndex: subtitleStreamIndex
            )
            if event == .start {
                try await client.send(Paths.reportPlaybackStart(state))
            } else {
                try await client.send(Paths.reportPlaybackProgress(state))
            }
        case .stop:
            let stop = PlaybackStopInfo(
                isFailed: failed,
                itemID: playback.itemID,
                liveStreamID: playback.liveStreamID,
                mediaSourceID: playback.mediaSourceID,
                playSessionID: playback.playSessionID,
                positionTicks: ticks
            )
            try await client.send(Paths.reportPlaybackStopped(stop))
        }
    }

    // MARK: Mapping

    static func staticStreamURL(server: URL, itemID: String, sourceID: String, playSessionID: String?, apiKey: String?) throws -> URL {
        var components = URLComponents(url: server.appending(path: "Videos/\(itemID)/stream"), resolvingAgainstBaseURL: false)
        var query = [
            URLQueryItem(name: "static", value: "true"),
            URLQueryItem(name: "mediaSourceId", value: sourceID),
        ]
        if let playSessionID { query.append(URLQueryItem(name: "playSessionId", value: playSessionID)) }
        if let apiKey { query.append(URLQueryItem(name: "ApiKey", value: apiKey)) }
        components?.queryItems = query
        guard let url = components?.url else { throw ServiceError.noPlayableSource }
        return url
    }

    static func streams(_ source: MediaSourceInfo) -> [PlaybackStream] {
        (source.mediaStreams ?? []).compactMap { stream in
            guard let index = stream.index else { return nil }
            let kind: PlaybackStream.Kind
            switch stream.type {
            case .video: kind = .video
            case .audio: kind = .audio
            case .subtitle: kind = .subtitle
            default: return nil
            }
            return PlaybackStream(
                index: index,
                kind: kind,
                codec: stream.codec,
                profile: stream.profile,
                language: stream.language,
                title: stream.title,
                displayTitle: stream.displayTitle,
                channels: stream.channels,
                width: stream.width,
                height: stream.height,
                bitDepth: stream.bitDepth,
                videoRange: stream.videoRangeType?.rawValue,
                isDefault: stream.isDefault == true,
                isForced: stream.isForced == true,
                isHearingImpaired: stream.isHearingImpaired == true,
                isExternal: stream.isExternal == true,
                isTextSubtitle: stream.isTextSubtitleStream == true
            )
        }
    }

    /// Text subtitle files next to the video, served as WebVTT. They load
    /// without custom headers, so the key travels in the URL.
    static func externalSubtitles(_ streams: [PlaybackStream], server: URL, itemID: String, sourceID: String, apiKey: String) -> [ExternalSubtitle] {
        streams
            .filter { $0.kind == .subtitle && $0.isExternal && $0.isTextSubtitle }
            .compactMap { stream in
                var components = URLComponents(url: server.appending(path: "Videos/\(itemID)/\(sourceID)/Subtitles/\(stream.index)/Stream.vtt"), resolvingAgainstBaseURL: false)
                components?.queryItems = [URLQueryItem(name: "ApiKey", value: apiKey)]
                guard let url = components?.url else { return nil }
                return ExternalSubtitle(
                    streamIndex: stream.index,
                    url: url,
                    language: stream.language,
                    title: stream.title ?? stream.displayTitle,
                    codec: stream.codec,
                    isForced: stream.isForced,
                    isDefault: stream.isDefault
                )
            }
    }

    static func chapters(_ chapters: [ChapterInfo], server: URL, itemID: String) -> [PlaybackChapter] {
        chapters.enumerated().compactMap { index, chapter in
            guard let ticks = chapter.startPositionTicks else { return nil }
            var imageURL: URL?
            if let tag = chapter.imageTag {
                var components = URLComponents(url: server.appending(path: "Items/\(itemID)/Images/Chapter/\(index)"), resolvingAgainstBaseURL: false)
                components?.queryItems = [
                    URLQueryItem(name: "tag", value: tag),
                    URLQueryItem(name: "maxWidth", value: "480"),
                    URLQueryItem(name: "quality", value: "85"),
                ]
                imageURL = components?.url
            }
            return PlaybackChapter(name: chapter.name, startSeconds: PlaybackTicks.seconds(ticks), imageURL: imageURL)
        }
        .sorted { $0.startSeconds < $1.startSeconds }
    }

    /// Each file version becomes one choice. A version is named only when the
    /// item has more than one.
    static func versions(_ sources: [MediaSourceInfo], itemName: String) -> [MediaVersion] {
        let playable = sources.filter { $0.id != nil }
        return playable.compactMap { source in
            guard let id = source.id else { return nil }
            let line = technicalLine(streams(source))
            let name = source.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            return MediaVersion(
                id: id,
                title: playable.count > 1 ? (name?.isEmpty == false ? name : itemName) : nil,
                technicalLine: line.isEmpty ? nil : line,
                filename: basename(source.path),
                size: source.size.flatMap { $0 > 0 ? $0 : nil }
            )
        }
    }

    static func basename(_ path: String?) -> String? {
        guard var path, !path.isEmpty else { return nil }
        if let url = URL(string: path), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            path = url.path(percentEncoded: false)
        }
        let name = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
        return name?.isEmpty == false ? name : nil
    }

    // MARK: Technical line

    private static let videoCodecNames = ["hevc": "HEVC", "h265": "HEVC", "h264": "H.264", "avc": "H.264", "av1": "AV1", "vp9": "VP9", "mpeg2video": "MPEG-2"]
    private static let audioCodecNames = ["truehd": "TrueHD", "eac3": "EAC3", "ac3": "AC3", "aac": "AAC", "flac": "FLAC", "opus": "Opus", "mp3": "MP3", "pcm_s16le": "PCM", "pcm_s24le": "PCM"]

    /// A release-style line, such as `2160p DV HDR10 HEVC 10bit TrueHD Atmos 7.1`.
    static func technicalLine(_ streams: [PlaybackStream]) -> String {
        let video = streams.first { $0.kind == .video }
        let audio = streams.first { $0.kind == .audio }
        let codec = video?.codec.map { videoCodecNames[$0.lowercased()] ?? $0.uppercased() }
        let bitDepth = video?.bitDepth.flatMap { $0 > 8 ? "\($0)bit" : nil }
        return [resolution(video), dynamicRange(video), codec, bitDepth, audioLabel(audio)]
            .compactMap { $0 }
            .joined(separator: " ")
    }

    static func resolution(_ video: PlaybackStream?) -> String? {
        let width = video?.width ?? 0
        let height = video?.height ?? 0
        if height >= 1800 || width >= 3400 { return "2160p" }
        if height >= 900 || width >= 1700 { return "1080p" }
        if height >= 650 || width >= 1200 { return "720p" }
        if height >= 540 { return "576p" }
        return height > 0 ? "480p" : nil
    }

    static func dynamicRange(_ video: PlaybackStream?) -> String? {
        let range = video?.videoRange?.uppercased() ?? ""
        if range.hasPrefix("DOVI") { return range.contains("HDR10") ? "DV HDR10" : "DV" }
        switch range {
        case "HDR10PLUS": return "HDR10+"
        case "HDR10": return "HDR10"
        case "HLG": return "HLG"
        default: return nil
        }
    }

    static func audioLabel(_ audio: PlaybackStream?) -> String? {
        guard let codec = audio?.codec?.lowercased() else { return nil }
        let profile = audio?.profile ?? ""
        let name: String
        if codec == "dts" {
            if profile.range(of: #"x\b|dts:x"#, options: [.regularExpression, .caseInsensitive]) != nil {
                name = "DTS:X"
            } else if profile.range(of: "hd|ma", options: [.regularExpression, .caseInsensitive]) != nil {
                name = "DTS-HD"
            } else {
                name = "DTS"
            }
        } else {
            name = audioCodecNames[codec] ?? codec.uppercased()
        }
        let atmos = profile.range(of: "atmos", options: .caseInsensitive) != nil ? " Atmos" : ""
        let channels = switch audio?.channels {
        case 8: " 7.1"
        case 6: " 5.1"
        case 2: " 2.0"
        default: ""
        }
        return name + atmos + channels
    }
}
