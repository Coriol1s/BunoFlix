import Foundation

// parity: player.subtitle-secondary
/// A text subtitle the viewer can show as the second line, with the file
/// the host fetches its cues from.
public struct SecondarySubtitleOption: Identifiable, Hashable, Sendable {
    public var streamIndex: Int
    public var url: URL
    public var language: String?
    public var title: String?
    public var codec: String?
    public var isForced: Bool

    public var id: Int { streamIndex }

    public init(streamIndex: Int, url: URL, language: String?, title: String?, codec: String? = nil, isForced: Bool = false) {
        self.streamIndex = streamIndex
        self.url = url
        self.language = language
        self.title = title
        self.codec = codec
        self.isForced = isForced
    }
}

/// The second subtitle track is fetched as WebVTT and drawn by the host, so
/// it works the same on every engine, which only decode one subtitle track.
public enum SecondarySubtitle {
    /// WebVTT for every text subtitle stream, embedded or external. Jellyfin
    /// converts any text stream on request. The key travels in the URL
    /// because these files load without custom headers. Picture subtitles
    /// (PGS, DVD, DVB) are left out: they are images, not text.
    public static func vttURLs(_ streams: [PlaybackStream], server: URL, itemID: String, sourceID: String, apiKey: String) -> [Int: URL] {
        var urls: [Int: URL] = [:]
        for stream in streams where stream.kind == .subtitle && stream.isTextSubtitle {
            var components = URLComponents(url: server.appending(path: "Videos/\(itemID)/\(sourceID)/Subtitles/\(stream.index)/0/Stream.vtt"), resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "ApiKey", value: apiKey)]
            if let url = components?.url { urls[stream.index] = url }
        }
        return urls
    }

    /// Saved subtitle files of a download, keyed by stream index.
    public static func vttURLs(_ external: [ExternalSubtitle]) -> [Int: URL] {
        Dictionary(external.map { ($0.streamIndex, $0.url) }, uniquingKeysWith: { first, _ in first })
    }

    /// Every text track except the one the main subtitle shows. Nothing
    /// here is a picture track, because only text streams get a URL.
    public static func options(in streams: [PlaybackStream], urls: [Int: URL], excluding mainIndex: Int?) -> [SecondarySubtitleOption] {
        streams.compactMap { stream in
            guard stream.kind == .subtitle, stream.isTextSubtitle, stream.index != mainIndex,
                  let url = urls[stream.index] else { return nil }
            return SecondarySubtitleOption(
                streamIndex: stream.index,
                url: url,
                language: stream.language,
                title: stream.title ?? stream.displayTitle,
                codec: stream.codec,
                isForced: stream.isForced
            )
        }
    }
}
