import Foundation
import JellyfinAPI
import Synchronization

public struct JellyfinMediaSource: Identifiable, Hashable, Sendable {
    public let id: String
    public let itemID: String
    public let serverName: String
    public let name: String?
    public let versionTitle: String?
    public let technicalLine: String?
    public let container: String?
    public let sizeBytes: Int?
    public let filename: String?
    public let resolution: String?
    public let source: String?
    public let sizeLabel: String?
    public let videoCodec: String?
    public let audioFormat: String?
    public let dynamicRange: String?
    public let bitDepth: Int?
    public let badges: [String]
    public let details: [String]
    public let summary: [String]
    public let stars: [Bool]
    public let hasLightning: Bool
    public let filterTags: Set<String>

    init(id: String, itemID: String, serverName: String, itemName: String?, source: MediaSourceInfo, showVersionTitle: Bool) {
        self.id = id
        self.itemID = itemID
        self.serverName = serverName
        name = source.name?.nonBlank
        versionTitle = showVersionTitle ? source.name?.nonBlank ?? itemName?.nonBlank : nil
        container = source.container
        sizeBytes = source.size.flatMap { $0 > 0 ? $0 : nil }
        let facts = SourceFacts(source)
        technicalLine = facts.line
        videoCodec = facts.videoCodec
        audioFormat = facts.audioFormat
        dynamicRange = facts.dynamicRange
        bitDepth = facts.bitDepth
        let filename = Self.basename(source.path)
        let card = StreamCard(title: versionTitle, technical: technicalLine, file: filename, bytes: sizeBytes)
        self.filename = card.filename
        resolution = card.resolution
        self.source = card.source
        sizeLabel = card.size
        badges = card.badges
        details = card.details
        summary = card.summary
        stars = card.stars
        hasLightning = card.lightning
        filterTags = card.tags
    }

    private static func basename(_ path: String?) -> String? {
        guard var path = path?.nonBlank else { return nil }
        if path.lowercased().hasPrefix("https://") || path.lowercased().hasPrefix("http://") {
            guard let url = URLComponents(string: path), let decoded = url.percentEncodedPath.removingPercentEncoding else { return nil }
            path = decoded
        }
        return path.components(separatedBy: CharacterSet(charactersIn: "/\\")).last?.nonBlank
    }
}

/// A file version in one short line for compact rows (Downloads, the
/// version list): the resolution, the release source and the first format
/// badges. Provider names, emoji, stars and line breaks are left out, so it
/// renders in any font and never wraps into a list of fragments.
public struct MediaVersionSummary: Equatable, Sendable {
    public let resolution: String?
    public let source: String?
    public let badges: [String]

    public init(title: String?, technical: String?, filename: String? = nil) {
        let card = StreamCard(title: title, technical: technical, file: filename, bytes: nil)
        resolution = card.resolution
        source = card.source
        badges = card.badges
    }

    init(resolution: String?, source: String?, badges: [String]) {
        self.resolution = resolution
        self.source = source
        self.badges = badges
    }

    /// The parts to join with " · ", with at most `badgeLimit` badges.
    public func parts(badgeLimit: Int = 2) -> [String] {
        [resolution, source].compactMap { $0 } + badges.prefix(max(0, badgeLimit))
    }

    /// Download rows redraw on every progress update. Parsing runs once for
    /// each distinct version.
    private static let cache = Mutex([String: MediaVersionSummary]())

    static func cached(title: String?, technical: String?) -> MediaVersionSummary {
        let key = (title ?? "") + "\u{1F}" + (technical ?? "")
        if let hit = cache.withLock({ $0[key] }) { return hit }
        let summary = MediaVersionSummary(title: title, technical: technical)
        cache.withLock { values in
            if values.count > 256 { values.removeAll() }
            values[key] = summary
        }
        return summary
    }
}

extension JellyfinMediaSource {
    /// The same short line a saved download shows for this version.
    public var versionSummary: MediaVersionSummary {
        MediaVersionSummary(resolution: resolution, source: source, badges: badges)
    }
}

extension DownloadRecord {
    /// The saved version in one clean line, from the stored title and facts.
    public var versionSummary: MediaVersionSummary {
        MediaVersionSummary.cached(title: versionTitle, technical: technicalLine)
    }
}

public struct StreamFilterGroup: Equatable, Sendable {
    public struct Option: Identifiable, Equatable, Sendable {
        public let id: String
        public let label: String

        init(_ id: String, _ label: String? = nil) {
            self.id = id
            self.label = label ?? id
        }
    }

    public let label: String
    public let options: [Option]

    static let all: [Self] = [
        Self(label: "Resolution", options: [.init("2160p"), .init("1440p"), .init("1080p"), .init("720p")]),
        Self(label: "Source", options: [.init("bluray", "Blu-ray"), .init("remux", "Remux"), .init("webdl", "WEB-DL"),
                                        .init("webrip", "WEBRip"), .init("hdtv", "HDTV"), .init("dvd", "DVD")]),
        Self(label: "Dynamic range", options: [.init("dolby-vision", "Dolby Vision"), .init("hdr10plus", "HDR10+"),
                                               .init("hdr10", "HDR10"), .init("hdr", "HDR"), .init("sdr", "SDR")]),
        Self(label: "Audio", options: [.init("atmos", "Dolby Atmos"), .init("truehd", "TrueHD"), .init("dts-x", "DTS:X"),
                                        .init("dts-hd", "DTS-HD"), .init("ddp", "DD+"), .init("dd", "DD"), .init("dts", "DTS"), .init("aac", "AAC")]),
        Self(label: "Video codec", options: [.init("hevc", "HEVC / H.265"), .init("h264", "H.264"), .init("av1", "AV1")]),
        Self(label: "Presentation", options: [.init("imax", "IMAX")]),
    ]
}

public struct StreamSelection: Equatable, Sendable {
    public static let providerID = "jellyfin"

    public let serverName: String
    public let sources: [JellyfinMediaSource]

    public var filterGroups: [StreamFilterGroup] {
        let available = sources.reduce(into: Set<String>()) { $0.formUnion($1.filterTags) }
        return StreamFilterGroup.all.map { group in
            StreamFilterGroup(label: group.label, options: group.options.filter { available.contains($0.id) })
        }.filter { !$0.options.isEmpty }
    }

    /// Jellyfin supplies one provider and already orders its file versions.
    /// Filters preserve that order. Choices within a group match with OR.
    public func filtered(query: String = "", options: Set<String> = []) -> [JellyfinMediaSource] {
        let term = query.nonBlank?.lowercased()
        let groups = StreamFilterGroup.all.map { Set($0.options.map(\.id)).intersection(options) }.filter { !$0.isEmpty }
        return sources.filter { source in
            guard groups.allSatisfy({ !$0.isDisjoint(with: source.filterTags) }) else { return false }
            guard let term else { return true }
            let aliases = source.filterTags.contains("2160p") ? "2160p 4k uhd" : nil
            return [source.versionTitle, source.technicalLine, source.serverName, source.filename, aliases]
                .compactMap { $0 }.joined(separator: " ").lowercased().contains(term)
        }
    }
}

extension JellyfinService {
    /// `reload` skips the local URL cache, so Refresh asks the server again.
    public func loadMediaSources(itemID: String, itemName: String? = nil, reload: Bool = false) async throws -> StreamSelection {
        let response = try await client.send(Paths.getPlaybackInfo(itemID: itemID, userID: session.userID)) { request in
            if reload { request.cachePolicy = .reloadIgnoringLocalCacheData }
            request.timeoutInterval = Self.playbackInfoTimeout
        }.value
        return Self.streamSelection(response.mediaSources ?? [], itemID: itemID, itemName: itemName, serverName: session.serverName ?? "Jellyfin")
    }

    public func loadMediaSources(for item: MediaItem, reload: Bool = false) async throws -> StreamSelection {
        try await loadMediaSources(itemID: item.id, itemName: item.name, reload: reload)
    }

    public func loadMediaSources(for entry: CatalogEntry, episode: EpisodeCoordinates? = nil,
                                 index: JellyfinLibraryIndex? = nil) async throws -> StreamSelection {
        let empty = StreamSelection(serverName: session.serverName ?? "Jellyfin", sources: [])
        let id: String?
        if let mapped = entry.libraryItemID { id = mapped }
        else { id = try await findLibraryItem(kind: entry.title.kind, imdbID: entry.title.id, index: index) }
        guard let id else { return empty }
        if entry.title.kind == .series {
            guard let episode, let item = try await loadEpisode(seriesID: id, coordinates: episode) else { return empty }
            return try await loadMediaSources(for: item.item)
        }
        let item = try await client.send(Paths.getItem(itemID: id, userID: session.userID)).value
        guard item.type == .movie, item.locationType != .virtual else { return empty }
        return try await loadMediaSources(itemID: id, itemName: item.name)
    }

    static func streamSelection(_ sources: [MediaSourceInfo], itemID: String, itemName: String?, serverName: String) -> StreamSelection {
        let usable = sources.filter { $0.id != nil }
        return StreamSelection(serverName: serverName, sources: usable.compactMap { source in
            guard let id = source.id else { return nil }
            return JellyfinMediaSource(id: id, itemID: itemID, serverName: serverName, itemName: itemName,
                                       source: source, showVersionTitle: usable.count > 1)
        })
    }
}

private struct SourceFacts {
    let resolution: String?
    let dynamicRange: String?
    let videoCodec: String?
    let bitDepth: Int?
    let audioFormat: String?

    var line: String? {
        [resolution, dynamicRange, videoCodec, bitDepth.flatMap { $0 > 8 ? "\($0)bit" : nil }, audioFormat]
            .compactMap { $0 }.joined(separator: " ").nonBlank
    }

    init(_ source: MediaSourceInfo) {
        let video = source.mediaStreams?.first { $0.type == .video }
        let audio = source.mediaStreams?.first { $0.type == .audio }
        let width = video?.width ?? 0
        let height = video?.height ?? 0
        resolution = switch (width, height) {
        case let (w, h) where h >= 1800 || w >= 3400: "2160p"
        case let (w, h) where h >= 900 || w >= 1700: "1080p"
        case let (w, h) where h >= 650 || w >= 1200: "720p"
        case (_, 540...): "576p"
        case (_, 1...): "480p"
        default: nil
        }
        let range = video?.videoRangeType?.rawValue.uppercased() ?? ""
        dynamicRange = if range.hasPrefix("DOVI") { range.contains("HDR10") ? "DV HDR10" : "DV" }
            else if range == "HDR10PLUS" { "HDR10+" }
            else if ["HDR10", "HLG"].contains(range) { range }
            else { nil }
        let codecs = ["hevc": "HEVC", "h265": "HEVC", "h264": "H.264", "avc": "H.264", "av1": "AV1", "vp9": "VP9", "mpeg2video": "MPEG-2"]
        videoCodec = video?.codec.map { codecs[$0.lowercased()] ?? $0.uppercased() }
        bitDepth = video?.bitDepth
        audioFormat = Self.audioLabel(audio)
    }

    private static func audioLabel(_ audio: MediaStream?) -> String? {
        guard let codec = audio?.codec?.lowercased().nonBlank else { return nil }
        let profile = audio?.profile ?? ""
        let names = ["truehd": "TrueHD", "eac3": "EAC3", "ac3": "AC3", "aac": "AAC", "flac": "FLAC", "opus": "Opus",
                     "mp3": "MP3", "pcm_s16le": "PCM", "pcm_s24le": "PCM"]
        let label: String
        if codec == "dts" {
            if StreamPattern(#"x\b|dts:x"#).test(profile) { label = "DTS:X" }
            else { label = StreamPattern("hd|ma").test(profile) ? "DTS-HD" : "DTS" }
        } else { label = names[codec] ?? codec.uppercased() }
        let atmos = profile.lowercased().contains("atmos") ? " Atmos" : ""
        return label + atmos + ([8: " 7.1", 6: " 5.1", 2: " 2.0"][audio?.channels ?? 0] ?? "")
    }
}

struct StreamPattern: Sendable {
    let regex: NSRegularExpression

    init(_ pattern: String) { regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) }

    func first(in text: String, group: Int = 0) -> Range<String.Index>? {
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return Range(match.range(at: group), in: text)
    }

    func value(in text: String, group: Int = 0) -> String? { first(in: text, group: group).map { String(text[$0]) } }
    func test(_ text: String) -> Bool { first(in: text) != nil }
    func strip(_ text: String) -> String { regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "") }

    func stripFirst(_ text: String) -> String {
        guard let range = first(in: text) else { return text }
        var result = text
        result.removeSubrange(range)
        return result
    }

    func transform(_ text: String, group: Int = 0, _ replace: (String) -> String) -> String {
        let ranges = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range(at: group), in: text) }
        var result = ""
        var start = text.startIndex
        for range in ranges {
            result += text[start..<range.lowerBound]
            result += replace(String(text[range]))
            start = range.upperBound
        }
        return result + text[start...]
    }

    func values(in text: String, group: Int = 0) -> [String] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range(at: group), in: text).map { String(text[$0]) } }
    }
}

private struct StreamCard {
    let resolution: String?
    let source: String?
    let filename: String?
    let size: String?
    let tags: Set<String>
    let badges: [String]
    let details: [String]
    let summary: [String]
    let stars: [Bool]
    let lightning: Bool

    private typealias Label = (StreamPattern, String)
    private static let resolution = StreamPattern(#"(?<![a-z0-9])(4320p|2160p|1440p|1080p|720p|576p|480p|360p|8k|4k|uhd)(?![a-z0-9])"#)
    private static let source = StreamPattern(#"(?<![a-z0-9])(web[ ._-]*dl|web[ ._-]*rip|blu[ ._-]*ray|bd[ ._-]*rip|br[ ._-]*rip|dvd[ ._-]*rip|hdtv|remux|hdcam|cam|telesync|telecine)(?![a-z0-9])"#)
    private static let releaseStart = StreamPattern(#"\b(?:\d{3,4}p|4k|8k|uhd|blu[ .-]?ray|bd[ .-]?rip|br[ .-]?rip|web[ .-]?(?:dl|rip)|hdtv|remux|dvd[ .-]?rip)\b"#)
    private static let stars = StreamPattern(#"[★☆⭐](?:[\uFE0F \t]*[★☆⭐])*\uFE0F?"#)
    private static let file = StreamPattern(#"\.(mkv|mp4|webm|avi|mov|m4v|m2ts|ts)\b"#)
    private static let filePrefix = StreamPattern(#"^(?:(?:📄|📑|📁|📂|🗎|📃)\s*|(?:file(?:name)?\s*:\s*))"#)
    private static let channels = StreamPattern(#"(?<!\d)([1-7]\.[01])(?!\d|\s*(?:[KMGT]i?B|Mbps)\b)"#)
    private static let displaySize = StreamPattern(#"(?<![\w.])\d+(?:[.,]\d+)?\s*(?:[KMGT]i?B)(?![\w/]|\s*/\s*s\b)"#)
    private static let imax = StreamPattern(#"\bimax(?:[ ._-]+enhanced)?\b"#)
    private static let videoToken = StreamPattern(#"\b(?:[hx][ .-]?26[45]|avc|hevc|av1|vp9|mpeg[ .-]?2|xvid|divx|vc[ .-]?1)\b"#)
    private static let audioToken = StreamPattern(#"\b(?:aac|opus|vorbis|mp3|flac|pcm|dts(?:[ .:-]?(?:hd|ma|hra|x))?|true[ .-]?hd|e?[ .-]?ac[ .-]?3|ddp?|atmos)\b"#)
    private static let codecTokens = StreamPattern(#"\b(?:[hx][ .-]?26[45]|avc|hevc|av1|vp9|mpeg[ .-]?2|xvid|divx|vc[ .-]?1|aac|opus|vorbis|mp3|flac|pcm|dts(?:[ .:-]?(?:hd|ma|hra|x))?|true[ .-]?hd|e?[ .-]?ac[ .-]?3|ddp?|atmos|dv|dovi|hdr10\+?|hdr|dolby[ .-]?vision|[0-9][ .][01]|(?:8|10|12)[ .-]?bit)\b"#)
    private static let sourcePatterns: [Label] = [
        (.init(#"\b(?:blu[ .-]?ray|bd[ .-]?rip|br[ .-]?rip)\b"#), "bluray"), (.init(#"\bremux\b"#), "remux"),
        (.init(#"\bweb[ .-]?dl\b"#), "webdl"), (.init(#"\bweb[ .-]?rip\b"#), "webrip"),
        (.init(#"\bhdtv(?:rip)?\b"#), "hdtv"), (.init(#"\bdvd[ .-]?(?:rip|mux)\b"#), "dvd"),
    ]
    private static let rangePatterns: [Label] = [
        (.init(#"\b(?:dv|dovi|dolby[ ._-]?vision)\b"#), "dolby-vision"), (.init(#"\bhdr10(?:\+|[ ._-]?plus)"#), "hdr10plus"),
        (.init(#"\bhdr10\b(?!\+|[ ._-]?plus)"#), "hdr10"), (.init(#"\b(?:hdr|hlg)\b"#), "hdr"), (.init(#"\bsdr\b"#), "sdr"),
    ]
    private static let audioPatterns: [Label] = [
        (.init(#"\batmos\b"#), "atmos"), (.init(#"\btrue[ ._-]?hd\b"#), "truehd"),
        (.init(#"\bdts[ ._:-]?x\b"#), "dts-x"), (.init(#"\bdts[ ._-]?hd\b"#), "dts-hd"),
        (.init(#"\bddp(?=\b|\d)|\bdd\s*\+|\bdolby[ ._-]?digital[ ._-]?plus\b|\be[ ._-]?ac[ ._-]?3\b"#), "ddp"),
        (.init(#"(?<!\be[ ._-])(?<!\be)\bac[ ._-]?3\b|\bdd(?!\s*\+|p|[ ._-]+digital[ ._-]+plus)(?=\b|\d)"#), "dd"),
        (.init(#"\bdts\b(?![ ._:-]?(?:hd|x)\b)"#), "dts"), (.init(#"\baac(?=\b|\d)"#), "aac"),
    ]
    private static let videoPatterns: [Label] = [
        (.init(#"\b(?:hevc|[hx][ ._-]?265)\b"#), "hevc"), (.init(#"\b(?:avc|[hx][ ._-]?264)\b"#), "h264"), (.init(#"\bav1\b"#), "av1"),
    ]
    private static let displayAudio: [Label] = Array(audioPatterns.prefix(7).filter { $0.1 != "dts" }) + [
        (.init(#"\baac\b"#), "aac"), (.init(#"\bopus\b"#), "Opus"),
        (.init(#"\bflac\b"#), "FLAC"), (.init(#"\bdts\b"#), "dts"),
    ]
    private static let displayVideo: [Label] = videoPatterns + [(.init(#"\bvp9\b"#), "VP9")]
    private static let releaseLabels = ["webdl": "WebDL", "webrip": "WebRip", "bluray": "Blu-ray", "bdrip": "BDRip", "brrip": "BRRip",
                                        "dvdrip": "DVDRip", "hdtv": "HDTV", "remux": "Remux", "hdcam": "HDCAM", "cam": "CAM",
                                        "telesync": "Telesync", "telecine": "Telecine"]
    private static let zeroWidth = StreamPattern(#"[\u200B-\u200F\u2060\uFEFF]"#)
    private static let lightning = StreamPattern(#"⚡\uFE0F?"#)
    private static let technicalNoise = StreamPattern(#"[\s\p{P}\p{S}]|\b(?:8|10|12)[ ._-]?bit\b|\b(?:audio|video|codecs?)\s*:|\uFE0F"#)
    private static let decorations = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "·|:–-"))

    init(title: String?, technical: String?, file: String?, bytes: Int?) {
        let lines = unique([title, technical].compactMap { $0 }.flatMap(Self.lines), by: { $0 })
        let filename = file.flatMap { Self.lines($0).joined(separator: "\n").nonBlank }
            ?? lines.lazy.compactMap(Self.filePart).first?.name
        self.filename = filename
        let textSize = lines.lazy.compactMap { Self.displaySize.value(in: $0) }.first
        size = bytes.flatMap(Self.fileSize) ?? textSize
        let standalone = lines.filter(Self.isTechnical).joined(separator: " ")
        let contexts = [filename, title, technical].compactMap { $0 }.map(Self.releaseContext) + [standalone]
        let matchedResolution = contexts.lazy.compactMap { Self.normalizedResolution($0) }.first
        let sourceTags = Self.matches(Self.sourcePatterns, contexts)
        var ranges = Self.matches(Self.rangePatterns, contexts)
        if ranges.contains("hdr"), !ranges.contains("sdr"), !ranges.contains("hdr10"), !ranges.contains("hdr10plus"),
           let explicit = Self.rangePatterns.first(where: { ["hdr10", "hdr10plus"].contains($0.1) && $0.0.test(standalone) }) {
            ranges.append(explicit.1)
        }
        if ranges.contains(where: { $0 != "sdr" }), !ranges.contains("hdr") { ranges.append("hdr") }
        let audio = Self.matches(Self.audioPatterns, contexts)
        let video = Self.matches(Self.videoPatterns, contexts)
        let imax = contexts.contains { Self.imax.test($0) }
        tags = Set([matchedResolution].compactMap { $0 } + sourceTags + ranges + audio + video + (imax ? ["imax"] : []))
        let searchable = (lines + [filename].compactMap { $0 }).joined(separator: "\n")
        resolution = matchedResolution ?? Self.normalizedResolution(searchable)
        let presentationSource = Self.source.value(in: searchable, group: 1).map { StreamPattern(#"[ ._-]"#).strip($0.lowercased()) }
        let sourceTag = sourceTags.contains("remux") ? "remux" : sourceTags.first
        if let presentationSource, sourceTag == "bluray", ["bdrip", "brrip"].contains(presentationSource) {
            source = Self.releaseLabels[presentationSource]
        } else {
            source = sourceTag.map(Self.label) ?? presentationSource.flatMap { $0 == "webdl" ? "WEB-DL" : Self.releaseLabels[$0] }
        }
        let specificRange = ranges.contains { ["dolby-vision", "hdr10", "hdr10plus"].contains($0) }
        let rangeBadges = StreamFilterGroup.all[2].options.filter {
            ranges.contains($0.id) && (!specificRange || $0.id != "hdr")
        }.map(\.label)
        let videoBadges = Self.matches(Self.displayVideo, contexts).map { Self.videoLabels[$0] ?? $0 }
        var audioBadges = Self.matches(Self.displayAudio, contexts)
        if audioBadges.contains("dts-hd") || audioBadges.contains("dts-x") { audioBadges.removeAll { $0 == "dts" } }
        let channels = contexts.lazy.filter { context in Self.displayAudio.contains { $0.0.test(context) } }
            .compactMap { Self.channels.value(in: $0, group: 1) }.first
        badges = (imax ? ["IMAX"] : []) + rangeBadges + videoBadges + audioBadges.map(Self.label) + [channels].compactMap { $0 }
        let starLine = Self.stars.value(in: lines.filter { !Self.file.test($0) }.joined(separator: "\n"))
        stars = (starLine ?? "").compactMap { character in
            if character == "☆" || character == "☆️" { return false }
            return character == "★" || character == "★️" || character == "⭐" || character == "⭐️" ? true : nil
        }
        lightning = lines.contains { $0.contains("⚡") }
        details = Self.cardDetails(lines, filename: filename, sizes: [textSize, size].compactMap { $0 })
        summary = details.filter { !Self.isTechnical($0) }
    }

    private static let videoLabels = ["hevc": "HEVC", "h264": "H.264", "av1": "AV1"]
    private static let labels = Dictionary(uniqueKeysWithValues: StreamFilterGroup.all.flatMap(\.options).map { ($0.id, $0.label) })

    private static func label(_ value: String) -> String { labels[value] ?? value }

    private static func matches(_ labels: [Label], _ contexts: [String]) -> [String] {
        for context in contexts {
            let values = labels.filter { $0.0.test(context) }.map(\.1)
            if !values.isEmpty { return values }
        }
        return []
    }

    private static func normalizedResolution(_ text: String) -> String? {
        guard let value = resolution.value(in: text, group: 1)?.lowercased() else { return nil }
        return value == "8k" ? "4320p" : ["4k", "uhd"].contains(value) ? "2160p" : value
    }

    private static func lines(_ text: String) -> [String] {
        zeroWidth.strip(text).components(separatedBy: .newlines).compactMap { line in
            line.split(whereSeparator: \.isWhitespace).joined(separator: " ").nonBlank
        }
    }

    private static func releaseContext(_ raw: String) -> String {
        let text = zeroWidth.strip(raw).replacingOccurrences(of: #"_+"#, with: " ", options: .regularExpression)
        let tags = StreamPattern(#"\[([^\]]+)\]"#).values(in: text, group: 1)
        var start = releaseStart.first(in: text)?.lowerBound
        if let current = start {
            let prefix = String(text[..<current])
            if let match = StreamPattern(#"\bimax(?:[ .-]+enhanced)?[ .-]+$"#).value(in: prefix) {
                start = text.index(current, offsetBy: -match.count)
            }
        }
        if let video = videoToken.first(in: text)?.lowerBound, video < (start ?? text.endIndex) {
            let prefix = String(text[video..<(start ?? text.endIndex)])
            let onlyTags = StreamPattern(#"[\s.\-+:\[\](),|/]"#).strip(codecTokens.strip(prefix)).isEmpty
            if onlyTags && (start != nil || audioToken.test(prefix) || !tags.isEmpty) { start = video }
        }
        let tail: String
        if let start { tail = String(text[start...]) }
        else if StreamPattern(#"^\s*(?:audio|video|codecs?)\s*:"#).test(text) || (audioToken.test(text) && StreamPattern(#"\b[1-7][ .][01]\b"#).test(text)) { tail = text }
        else { tail = "" }
        return (tags + [tail]).joined(separator: " ")
    }

    private static func filePart(_ original: String) -> (name: String, remainder: String)? {
        let line = filePrefix.strip(original).trimmingCharacters(in: .whitespaces)
        guard let match = file.first(in: line) else { return nil }
        return (String(line[..<match.upperBound]), line[match.upperBound...].trimmingCharacters(in: decorations))
    }

    private static func fileIdentity(_ file: String) -> String {
        StreamPattern(#"[\s._-]+"#).strip(file.lowercased().precomposedStringWithCanonicalMapping)
    }

    private static func fileSize(_ bytes: Int) -> String? {
        guard bytes > 0 else { return nil }
        let units = ["B", "KB", "MB", "GB", "TB"]
        let index = min(units.count - 1, Int(floor(log2(Double(bytes)) / 10)))
        let value = Double(bytes) / pow(1024, Double(index))
        return value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(0...2))) + " " + units[index]
    }

    private static func isTechnical(_ line: String) -> Bool {
        let patterns = [resolution, source, stars, lightning] + (displayAudio + displayVideo + rangePatterns).map(\.0) + [imax]
        let hasTechnicalMarker = patterns.contains { $0.test(line) }
        let channelFree = channels.stripFirst(line)
        let cleaned = patterns.reduce(channelFree) { $1.stripFirst($0) }
        return hasTechnicalMarker && technicalNoise.strip(cleaned).isEmpty
    }

    private static func cardDetails(_ lines: [String], filename: String?, sizes: [String]) -> [String] {
        let identity = filename.map(Self.fileIdentity)
        let sizeIDs = Set(sizes.map { $0.uppercased().filter { !$0.isWhitespace } })
        let values = lines.compactMap { original -> String? in
            var line = original
            if let identity, let part = filePart(line), fileIdentity(part.name) == identity { line = part.remainder }
            let withoutSize = displaySize.transform(line) { size in
                sizeIDs.contains(size.uppercased().filter { !$0.isWhitespace }) ? "" : size
            }
            if withoutSize != line {
                line = StreamPattern(#"(?:📦|💾|💽)\uFE0F?|\b(?:file\s+)?size\s*:"#).strip(withoutSize)
            }
            return stripHeading(line.split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: decorations))
        }
        return unique(values, by: { $0 })
    }

    private static func stripHeading(_ line: String) -> String? {
        if file.test(line) { return line }
        let lead = resolution.first(in: line)?.lowerBound
        let leadingResolution = lead.map { start in
            line[..<start].allSatisfy { $0.isWhitespace || "⚡️[({".contains($0) }
        } ?? false
        let patterns = [resolution, source, stars, lightning]
        let removed = patterns.reduce(line) { $1.stripFirst($0) }
        let remainder = StreamPattern(#"\[\s*\]|\(\s*\)|\{\s*\}"#).strip(removed)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: decorations)
        if patterns.contains(where: { $0.test(line) }) && StreamPattern(#"[\s\p{P}\uFE0F]"#).strip(remainder).isEmpty { return nil }
        return leadingResolution ? remainder.nonBlank : line.nonBlank
    }
}
