import Foundation

public struct AddonSubtitle: Hashable, Codable, Sendable {
    public var url: URL
    public var language: String
    public var name: String?

    public init(url: URL, language: String, name: String? = nil) {
        self.url = url
        self.language = language
        self.name = name
    }

    init?(_ j: JSONValue) {
        guard let url = j["url"]?.text.flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        self.init(url: url, language: j["lang"]?.text ?? j["language"]?.text ?? "und", name: j["name"]?.text ?? j["label"]?.text)
    }
}

/// One way to play a title, from an addon or a plugin.
public struct AddonStream: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// A web address the player can open.
        case direct
        /// Only a torrent, which this app doesn't play.
        case torrent
        /// A page or another app's link, a YouTube ID or a Usenet file.
        case other
    }

    public var id: String
    public var addon: String
    public var name: String
    public var detail: String
    public var kind: Kind
    public var url: URL?
    public var headers: [String: String]
    public var subtitles: [AddonSubtitle]
    public var filename: String?
    /// Streams of one release share this from episode to episode.
    public var bingeGroup: String?
    public var position: Int
    public var facts: StreamFacts

    public init?(_ j: JSONValue, addon: String, position: Int) {
        let hints = j["behaviorHints"]
        let address = j["url"]?.text
        let web = address.flatMap(Self.webURL)
        kind = if web != nil { .direct }
            else if j["infoHash"]?.text != nil || address?.lowercased().hasPrefix("magnet:") == true { .torrent }
            else { .other }
        url = web
        self.addon = addon
        self.position = position
        let title = j["name"]?.text
        let description = j["description"]?.text ?? j["title"]?.text
        guard kind != .other || title != nil || description != nil else { return nil }
        name = title ?? addon
        detail = description ?? ""
        filename = hints?["filename"]?.text
        bingeGroup = hints?["bingeGroup"]?.text
        let proxy = hints?["proxyHeaders"]?["request"]?.object ?? hints?["headers"]?.object ?? [:]
        headers = proxy.compactMapValues(\.text)
        subtitles = (j["subtitles"]?.array ?? []).compactMap(AddonSubtitle.init)
        id = "\(addon)|\(position)|\(address ?? j["infoHash"]?.text ?? name)"
        facts = StreamFacts(text: [title, description, filename].compactMap { $0 }.joined(separator: "\n"),
                            bytes: hints?["videoSize"]?.double)
    }

    /// A plugin's result.
    init?(plugin j: JSONValue, name plugin: String, position: Int) {
        let address = j["url"]?.text ?? j["url"]?["url"]?.text
        guard let url = address.flatMap(Self.webURL) else { return nil }
        self.url = url
        kind = .direct
        addon = plugin
        self.position = position
        let label = j["name"]?.text ?? plugin
        name = label
        let quality = j["quality"]?.text, size = j["size"]?.text, language = j["language"]?.text
        let title = j["title"]?.text
        detail = [title == label ? nil : title, [quality, size, language].compactMap { $0 }.joined(separator: " · ")]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        headers = (j["headers"]?.object ?? [:]).compactMapValues(\.text)
        subtitles = (j["subtitles"]?.array ?? []).compactMap(AddonSubtitle.init)
        filename = nil
        bingeGroup = "\(plugin)|\(quality ?? "")"
        id = "\(plugin)|\(position)|\(url.absoluteString)"
        facts = StreamFacts(text: [label, title, quality, size, language].compactMap { $0 }.joined(separator: "\n"), bytes: nil)
    }

    private static func webURL(_ text: String) -> URL? {
        guard let url = URL(string: text) ?? text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false else { return nil }
        return url
    }
}

/// What a stream's text says about it.
public struct StreamFacts: Hashable, Codable, Sendable {
    public var resolution: Int?
    public var bytes: Double?
    /// ISO 639-1 codes.
    public var languages: [String]
    public var codec: String?
    public var range: String?
    public var source: String?
    public var isMultiAudio: Bool
    /// A camera or telecine copy.
    public var isLowQualitySource: Bool

    public init(text: String, bytes: Double?) {
        let t = text.lowercased()
        func has(_ pattern: String) -> Bool { t.range(of: pattern, options: .regularExpression) != nil }
        // a number counts before a word: "1080p UHD BluRay" is 1080p, and "DTS-HD" is sound.
        resolution = if has(#"\b2160p\b"#) { 2160 }
            else if has(#"\b1440p\b"#) { 1440 }
            else if has(#"\b1080p\b"#) { 1080 }
            else if has(#"\b720p\b"#) { 720 }
            else if has(#"\b(576|540|480)p\b"#) { 480 }
            else if has(#"\b(2160|4k|uhd)\b"#) { 2160 }
            else if has(#"\b1440\b"#) { 1440 }
            else if has(#"\b(1080p?|fhd|full ?hd)\b"#) { 1080 }
            else if has(#"\b(720p?|(?<!dts[ ._-])hd)\b"#) { 720 }
            else if has(#"\b(576p?|540p?|480p?|sd)\b"#) { 480 }
            else if has(#"\b360p?\b"#) { 360 }
            else { nil }
        self.bytes = bytes.flatMap { $0 > 0 ? $0 : nil } ?? Self.size(in: t)
        codec = if has(#"\bav1\b"#) { "AV1" } else if has(#"\b(hevc|x265|h\.?265)\b"#) { "HEVC" } else if has(#"\b(avc|x264|h\.?264)\b"#) { "H.264" } else { nil }
        range = if has(#"\b(dv|dovi|dolby ?vision)\b"#) { "Dolby Vision" } else if has(#"\bhdr10\+"#) { "HDR10+" } else if has(#"\bhdr(10)?\b"#) { "HDR" } else { nil }
        source = if has(#"\bremux\b"#) { "Remux" } else if has(#"\bblu-?ray|bdrip|brrip\b"#) { "Blu-ray" } else if has(#"\bweb-?dl\b"#) { "WEB-DL" } else if has(#"\bweb-?rip\b"#) { "WEBRip" } else { nil }
        isLowQualitySource = has(#"\b(cam|hdcam|camrip|hdts|telesync|telecine|hdtc|pre-?dvd|predvdrip|scr|screener)\b"#)
        isMultiAudio = has(#"\b(multi|dual)[ ._-]?(audio|lang)?\b"#)
        var found: [String] = []
        for (code, pattern) in Self.languagePatterns where text.contains(Self.flags[code] ?? "\u{0}") || has(pattern) { found.append(code) }
        languages = found
    }

    private static func size(in text: String) -> Double? {
        guard let range = text.range(of: #"\d+(?:[.,]\d+)?\s?(?:tb|tib|gb|gib|mb|mib)\b"#, options: .regularExpression) else { return nil }
        let part = text[range].replacingOccurrences(of: ",", with: ".")
        guard let value = Double(part.prefix { $0.isNumber || $0 == "." }) else { return nil }
        return value * (part.contains("t") ? 1e12 : part.contains("g") ? 1e9 : 1e6)
    }

    private static let languagePatterns: [(String, String)] = [
        ("hi", #"\b(hindi|hin)\b"#), ("en", #"\b(english|eng)\b"#), ("ja", #"\b(japanese|jpn|jap)\b"#),
        ("ta", #"\b(tamil|tam)\b"#), ("te", #"\b(telugu|tel)\b"#), ("ml", #"\b(malayalam|mal)\b"#),
        ("kn", #"\b(kannada|kan)\b"#), ("bn", #"\b(bengali|ben)\b"#), ("pa", #"\b(punjabi|pan)\b"#),
        ("mr", #"\b(marathi|mar)\b"#), ("ko", #"\b(korean|kor)\b"#), ("zh", #"\b(chinese|chi|zho)\b"#),
        ("es", #"\b(spanish|spa|latino|castellano)\b"#), ("fr", #"\b(french|fre|fra|vff|truefrench)\b"#),
        ("de", #"\b(german|ger|deu)\b"#), ("it", #"\b(italian|ita)\b"#), ("pt", #"\b(portuguese|por)\b"#), ("ru", #"\b(russian|rus)\b"#),
    ]
    private static let flags = ["hi": "🇮🇳", "en": "🇬🇧", "ja": "🇯🇵", "ko": "🇰🇷", "zh": "🇨🇳", "es": "🇪🇸", "fr": "🇫🇷", "de": "🇩🇪",
                                "it": "🇮🇹", "pt": "🇵🇹", "ru": "🇷🇺"]

    public var sizeLabel: String? {
        guard let bytes else { return nil }
        return bytes >= 1e9 ? String(format: "%.1f GB", bytes / 1e9) : String(format: "%.0f MB", bytes / 1e6)
    }

    /// "1080p · HEVC · HDR · WEB-DL"
    public var line: String {
        [resolution.map { $0 == 2160 ? "4K" : "\($0)p" }, range, codec, source].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Orders streams by what the person watches with, and learns from what
/// played and what failed.
public struct StreamPicker: Codable, Hashable, Sendable {
    /// What the list of sources can be sorted by.
    public enum Sort: String, Codable, CaseIterable, Sendable {
        case resolution, plays, language
    }

    /// The person's own order, the first counting most. Optional, so settings
    /// saved before it existed still load.
    var order: [Sort]?
    public var sorts: [Sort] {
        get {
            let own = order ?? []
            return own + Sort.allCases.filter { !own.contains($0) }
        }
        set { order = newValue }
    }

    /// ISO 639-1 audio language to prefer, or nil.
    public var language: String?
    /// The highest resolution to pick by itself.
    public var maxResolution = 2160
    /// Addon or plugin name: how often its streams played, minus failures.
    public var record: [String: Int] = [:]

    public init(language: String? = nil) { self.language = language }

    public mutating func played(_ stream: AddonStream) { record[stream.addon] = min(20, (record[stream.addon] ?? 0) + 1) }
    public mutating func failed(_ stream: AddonStream) { record[stream.addon] = max(-20, (record[stream.addon] ?? 0) - 2) }

    public func score(_ stream: AddonStream, bingeGroup: String? = nil) -> Double {
        let f = stream.facts
        var s = 0.0
        if let bingeGroup, stream.bingeGroup == bingeGroup { s += 200 }
        let quality = Double(f.resolution ?? 600)
        s += quality <= Double(maxResolution) ? quality / 2160 * 40 : -30
        if let language {
            if f.languages.contains(language) { s += 30 }
            else if f.isMultiAudio { s += 14 }
            else if !f.languages.isEmpty { s -= 12 }
        }
        if f.isLowQualitySource { s -= 80 }
        // very large files stall on home and mobile connections.
        if let bytes = f.bytes, bytes > 25e9 { s -= min(30, (bytes - 25e9) / 1e9) }
        s += Double(record[stream.addon] ?? 0)
        // the addon's own order breaks ties.
        return s - Double(min(stream.position, 60)) * 0.15
    }

    /// Playable streams, best first. Torrents and links to other apps are left out.
    public func ranked(_ streams: [AddonStream], bingeGroup: String? = nil) -> [AddonStream] {
        let scored: [(stream: AddonStream, score: Double)] = streams.filter { $0.kind == .direct }
            .map { (stream: $0, score: score($0, bingeGroup: bingeGroup)) }
        let sorted = scored.sorted { a, b in a.score == b.score ? a.stream.id < b.stream.id : a.score > b.score }
        return sorted.map(\.stream)
    }

    /// Playable streams for the list, sorted by `sorts`. A stream that doesn't
    /// tell its resolution comes after those that do, and cinema recordings
    /// come last in any order.
    public func listed(_ streams: [AddonStream], bingeGroup: String? = nil) -> [AddonStream] {
        let sorts = sorts
        let keyed: [(stream: AddonStream, key: [Double])] = streams.filter { $0.kind == .direct }.map { stream in
            let f = stream.facts
            var plays = Double(record[stream.addon] ?? 0)
            if let bingeGroup, stream.bingeGroup == bingeGroup { plays += 200 }
            if let bytes = f.bytes, bytes > 25e9 { plays -= min(30, (bytes - 25e9) / 1e9) }
            var speaks = 0.0
            if let language {
                speaks = f.languages.contains(language) ? 3 : f.isMultiAudio ? 2 : f.languages.isEmpty ? 1 : 0
            }
            let chosen: [Double] = sorts.map { sort in
                switch sort {
                case .resolution: Double(f.resolution ?? 0)
                case .plays: plays
                case .language: speaks
                }
            }
            return (stream, [f.isLowQualitySource ? 0 : 1] + chosen + [-Double(stream.position)])
        }
        return keyed.sorted { a, b in
            for (x, y) in zip(a.key, b.key) where x != y { return x > y }
            return a.stream.id < b.stream.id
        }.map(\.stream)
    }
}
