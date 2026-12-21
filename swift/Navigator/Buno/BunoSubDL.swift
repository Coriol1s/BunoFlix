import Compression
import Foundation
import NavigatorKit

/// SubDL (subdl.com) search, ZIP extraction (stored + deflate via Apple's
/// `Compression` framework), and Jellyfin external subtitle upload.
enum BunoSubDL {
    static let apiBase = "https://api.subdl.com/api/v1/subtitles"
    static let dlBase = "https://dl.subdl.com"
    private static let subtitleExts = ["srt", "ass", "ssa", "vtt"]

    struct Result: Identifiable, Hashable, Sendable {
        var id: String { url }
        let name: String
        let releaseName: String
        let language: String
        let url: String
        let hearingImpaired: Bool
        let downloads: Int
    }

    @MainActor
    static var apiKey: String { BunoConfig.shared.subdlKey.bunoTrim }

    /// Quick verification query for Settings › BunoFlix › Test SubDL.
    @MainActor
    static func test() async -> String {
        let key = apiKey
        guard !key.isEmpty else { return "No SubDL key saved yet." }
        let res = await query(params: ["tmdb_id": "299534", "type": "movie", "languages": "EN"], key: key)
        switch res {
        case let .success(items):
            return items.isEmpty
                ? "SubDL answered but found nothing for a test film."
                : "SubDL works: \(items.count) English subtitles for Avengers: Endgame."
        case let .failure(err):
            return err.localizedDescription
        }
    }

    /// Searches SubDL by TMDB ID, then IMDb ID, then name (retrying without
    /// language filter if needed).
    @MainActor
    static func search(
        name: String,
        year: Int? = nil,
        isEpisode: Bool = false,
        season: Int? = nil,
        episode: Int? = nil,
        tmdbID: String? = nil,
        imdbID: String? = nil,
        languages: [String] = ["EN"]
    ) async -> [Result] {
        let key = apiKey
        guard !key.isEmpty else { return [] }

        let langCSV = languages.map { $0.uppercased() }.filter { !$0.isEmpty }.joined(separator: ",")
        var attempts: [[String: String]] = []

        if isEpisode {
            guard let season, let episode else { return [] }
            let base = ["type": "tv", "season_number": "\(season)", "episode_number": "\(episode)"]
            if let tmdbID, !tmdbID.isEmpty {
                attempts.append(base.merging(["tmdb_id": tmdbID]) { $1 })
            }
            if let imdbID, !imdbID.isEmpty {
                attempts.append(base.merging(["imdb_id": imdbID]) { $1 })
            }
            if !name.isEmpty {
                attempts.append(base.merging(["film_name": name]) { $1 })
            }
        } else {
            if let tmdbID, !tmdbID.isEmpty {
                attempts.append(["type": "movie", "tmdb_id": tmdbID])
            }
            if let imdbID, !imdbID.isEmpty {
                attempts.append(["type": "movie", "imdb_id": imdbID])
            }
            var byName = ["type": "movie", "film_name": name]
            if let year { byName["year"] = "\(year)" }
            attempts.append(byName)
        }

        for withLang in (langCSV.isEmpty ? [false] : [true, false]) {
            for var attempt in attempts {
                if withLang { attempt["languages"] = langCSV }
                if case let .success(found) = await query(params: attempt, key: key), !found.isEmpty {
                    return found
                }
            }
        }
        return []
    }

    private static func query(params: [String: String], key: String) async -> Swift.Result<[Result], BunoError> {
        var q = params
        q["api_key"] = key
        q["subs_per_page"] = "30"
        guard let url = BunoHTTP.url(apiBase, "", q) else {
            return .failure(BunoError("Bad SubDL URL."))
        }
        guard let res = await BunoHTTP.send(BunoHTTP.request(url, timeout: 12)) else {
            return .failure(BunoError("Couldn't reach SubDL."))
        }
        if res.status == 401 || res.status == 403 {
            return .failure(BunoError("SubDL turned the API key down. Check it in Settings › BunoFlix."))
        }
        if res.status == 429 {
            return .failure(BunoError("SubDL's daily limit for this key is used up."))
        }
        guard res.status == 200, let j = BunoJSON.object(res.data) else {
            let msg = BunoJSON.object(res.data)?.str("error") ?? "SubDL failed (\(res.status))."
            return .failure(BunoError(msg))
        }
        var out: [Result] = []
        for case let s as JSONObject in j[arr: "subtitles"] {
            guard let path = s.str("url") else { continue }
            let fullURL = path.hasPrefix("http") ? path : "\(dlBase)\(path.hasPrefix("/") ? "" : "/")\(path)"
            out.append(Result(
                name: s.str("name") ?? s.str("release_name") ?? "Subtitle",
                releaseName: s.str("release_name") ?? s.str("name") ?? "",
                language: (s.str("lang") ?? s.str("language") ?? "en").lowercased(),
                url: fullURL,
                hearingImpaired: BunoJSON.bool(s["hi"]) ?? false,
                downloads: s.int("download_count") ?? 0
            ))
        }
        return .success(out)
    }

    /// Downloads the subtitle ZIP (retrying anonymously if the key is refused)
    /// and extracts the best subtitle file inside.
    @MainActor
    static func download(result: Result, preferredEpisode: (Int, Int)? = nil) async -> (ext: String, data: Data)? {
        let key = apiKey
        var candidates: [String] = []
        if !key.isEmpty {
            let sep = result.url.contains("?") ? "&" : "?"
            candidates.append("\(result.url)\(sep)api_key=\(key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key)")
        }
        candidates.append(result.url)

        for urlString in candidates {
            guard let url = URL(string: urlString),
                  let res = await BunoHTTP.send(BunoHTTP.request(url, timeout: 30)),
                  res.status == 200, !res.data.isEmpty else { continue }
            if let extracted = extractSubtitle(from: res.data, preferredEpisode: preferredEpisode) {
                return extracted
            }
            // Sometimes SubDL returns raw SRT text directly.
            let prefix = String(decoding: res.data.prefix(64), as: UTF8.self)
            if prefix.contains("-->") || prefix.hasPrefix("WEBVTT") {
                return (prefix.hasPrefix("WEBVTT") ? "vtt" : "srt", res.data)
            }
        }
        return nil
    }

    /// Uploads extracted subtitle bytes to Jellyfin (`POST /Videos/{id}/Subtitles`).
    static func upload(to jellyfin: BunoJellyfin, itemID: String, language: String, ext: String, data: Data) async -> Bool {
        let iso3 = iso6392(language)
        let body: JSONObject = [
            "Language": iso3,
            "Format": ext,
            "IsForced": false,
            "Data": data.base64EncodedString(),
        ]
        guard let res = await jellyfin.post("/Videos/\(itemID)/Subtitles", json: body) else { return false }
        return (200..<300).contains(res.status)
    }

    private static func iso6392(_ code: String) -> String {
        let c = code.lowercased()
        if c.count == 3 { return c }
        let map: [String: String] = [
            "en": "eng", "hi": "hin", "es": "spa", "fr": "fra", "de": "deu", "it": "ita",
            "ja": "jpn", "ko": "kor", "zh": "zho", "pt": "por", "ru": "rus", "ar": "ara",
            "ta": "tam", "te": "tel", "ml": "mal", "bn": "ben", "mr": "mar", "pa": "pan",
            "nl": "nld", "sv": "swe", "pl": "pol", "tr": "tur", "id": "ind", "th": "tha",
        ]
        return map[c] ?? (c.isEmpty ? "eng" : c)
    }

    // MARK: Pure-Swift ZIP extractor (stored method 0 & deflate method 8)

    static func extractSubtitle(from zip: Data, preferredEpisode: (Int, Int)? = nil) -> (ext: String, data: Data)? {
        let bytes = [UInt8](zip)
        guard bytes.count >= 22 else { return nil }

        // Locate End of Central Directory (0x06054b50) from the end.
        var eocd = -1
        let minPos = max(0, bytes.count - 65557)
        for i in stride(from: bytes.count - 22, through: minPos, by: -1) {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4b, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 {
                eocd = i
                break
            }
        }
        guard eocd >= 0 else { return nil }

        func u16(_ at: Int) -> Int {
            Int(bytes[at]) | (Int(bytes[at + 1]) << 8)
        }
        func u32(_ at: Int) -> Int {
            Int(bytes[at]) | (Int(bytes[at + 1]) << 8) | (Int(bytes[at + 2]) << 16) | (Int(bytes[at + 3]) << 24)
        }

        let cdCount = u16(eocd + 10)
        var pos = u32(eocd + 16)
        struct Entry {
            let name: String
            let ext: String
            let method: Int
            let compSize: Int
            let uncompSize: Int
            let localOffset: Int
        }
        var entries: [Entry] = []

        for _ in 0..<cdCount {
            guard pos + 46 <= bytes.count, u32(pos) == 0x02014b50 else { break }
            let method = u16(pos + 10)
            let compSize = u32(pos + 20)
            let uncompSize = u32(pos + 24)
            let nameLen = u16(pos + 28)
            let extraLen = u16(pos + 30)
            let commentLen = u16(pos + 32)
            let localOffset = u32(pos + 42)
            guard pos + 46 + nameLen <= bytes.count else { break }
            let name = String(decoding: bytes[(pos + 46)..<(pos + 46 + nameLen)], as: UTF8.self)
            let ext = (name as NSString).pathExtension.lowercased()
            if subtitleExts.contains(ext), !name.hasPrefix("__MACOSX/") {
                entries.append(Entry(name: name, ext: ext, method: method, compSize: compSize,
                                     uncompSize: uncompSize, localOffset: localOffset))
            }
            pos += 46 + nameLen + extraLen + commentLen
        }

        guard !entries.isEmpty else { return nil }

        // Prefer matching episode tag if provided, otherwise prefer .srt and largest file.
        let sorted = entries.sorted { a, b in
            if let ep = preferredEpisode {
                let tag = String(format: "s%02de%02d", ep.0, ep.1)
                let aMatch = a.name.lowercased().contains(tag)
                let bMatch = b.name.lowercased().contains(tag)
                if aMatch != bMatch { return aMatch }
            }
            let aRank = subtitleExts.firstIndex(of: a.ext) ?? 9
            let bRank = subtitleExts.firstIndex(of: b.ext) ?? 9
            if aRank != bRank { return aRank < bRank }
            return a.uncompSize > b.uncompSize
        }

        for e in sorted {
            let lh = e.localOffset
            guard lh + 30 <= bytes.count, u32(lh) == 0x04034b50 else { continue }
            let nameLen = u16(lh + 26)
            let extraLen = u16(lh + 28)
            let start = lh + 30 + nameLen + extraLen
            let end = start + e.compSize
            guard end <= bytes.count else { continue }
            let slice = Array(bytes[start..<end])
            if e.method == 0 {
                return (e.ext, Data(slice))
            } else if e.method == 8 {
                if let out = inflateRaw(slice, expectedSize: max(e.uncompSize, slice.count * 4)) {
                    return (e.ext, out)
                }
            }
        }
        return nil
    }

    private static func inflateRaw(_ input: [UInt8], expectedSize: Int) -> Data? {
        var capacity = max(expectedSize, 4096)
        let maxCap = 16 * 1024 * 1024
        while capacity <= maxCap {
            var dst = [UInt8](repeating: 0, count: capacity)
            let decoded = input.withUnsafeBufferPointer { srcPtr in
                dst.withUnsafeMutableBufferPointer { dstPtr in
                    compression_decode_buffer(
                        dstPtr.baseAddress!, capacity,
                        srcPtr.baseAddress!, srcPtr.count,
                        nil, COMPRESSION_ZLIB
                    )
                }
            }
            if decoded == 0 {
                return nil
            }
            if decoded < capacity {
                return Data(dst.prefix(decoded))
            }
            capacity *= 2
        }
        return nil
    }
}
