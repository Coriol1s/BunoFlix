import Foundation

/// One torrent as qBittorrent has it this second.
struct BunoTorrent: Equatable, Sendable {
    enum State: Equatable, Sendable { case downloading, waiting, findingInfo, noSeeds, paused, done, failed }

    let hash: String
    let name: String
    let category: String
    let size: Double
    let left: Double
    let speed: Double
    /// Seconds to go, or nil when it can't tell.
    let eta: Int?
    let seeds: Int
    let state: State

    init?(hash: String, _ row: JSONObject) {
        guard let raw = row.str("state") else { return nil }
        self.hash = hash.lowercased()
        name = row.str("name") ?? "Torrent"
        category = row.str("category") ?? ""
        size = max(0, BunoJSON.double(row["size"]) ?? 0)
        left = max(0, BunoJSON.double(row["amount_left"]) ?? 0)
        speed = max(0, BunoJSON.double(row["dlspeed"]) ?? 0)
        seeds = max(0, row.int("num_seeds") ?? 0)
        // 100 days is how it says "never".
        eta = row.int("eta").flatMap { $0 > 0 && $0 < 8_640_000 ? $0 : nil }
        state = Self.state(raw)
    }

    static func state(_ raw: String) -> State {
        switch raw {
        case "downloading", "forcedDL": .downloading
        case "metaDL", "forcedMetaDL": .findingInfo
        case "stalledDL": .noSeeds
        case "pausedDL", "stoppedDL": .paused
        case "error", "missingFiles": .failed
        // queuedDL, checkingDL, checkingResumeData, allocating, moving
        default: raw.hasSuffix("UP") || raw == "uploading" ? .done : .waiting
        }
    }

    /// "2 h 5 min".
    var timeLeft: String? {
        guard let eta else { return nil }
        let days = eta / 86_400, hours = eta % 86_400 / 3600, minutes = eta % 3600 / 60
        if days > 0 { return "\(days) d \(hours) h" }
        if hours > 0 { return "\(hours) h \(minutes) min" }
        return minutes > 0 ? "\(minutes) min" : "\(eta) s"
    }

    /// "Some.Movie.2024.1080p.WEB-DL" → "Some Movie 2024", for one Radarr and Sonarr don't know.
    static func readable(_ name: String) -> String {
        let spaced = name.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
        if let cut = spaced.range(of: #"\s[\[(]?(2160p|1080p|720p|480p|WEB|BluRay|BDRip|HDTV|HDRip|DVDRip)\b.*$"#,
                                  options: [.regularExpression, .caseInsensitive]), cut.lowerBound > spaced.startIndex {
            return String(spaced[..<cut.lowerBound])
        }
        return spaced
    }
}

/// Reads qBittorrent's Web UI. After the first answer it only sends what
/// changed, so asking every second costs little.
@MainActor
final class BunoQbit {
    static let shared = BunoQbit()

    /// What went wrong, for the Downloading tab and the Test button.
    private(set) var problem: String?
    private(set) var isLive = false

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        // the sign-in cookie is sent by `headers`.
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()
    private var base: String?
    private var cookie: String?
    private var rid = 0
    private var rows: [String: JSONObject] = [:]
    private var usedSettings = ""
    /// qBittorrent blocks an address for an hour after a few wrong passwords,
    /// so one refusal stops the tries until the settings change.
    private var refused = false
    private var retryAfter = Date.distantPast

    private init() {}

    var configured: Bool { !BunoConfig.shared.qbitCandidates.isEmpty }

    /// Every torrent, or nil when qBittorrent isn't set up or didn't answer.
    func read() async -> [String: BunoTorrent]? {
        let config = BunoConfig.shared
        if usedSettings != config.qbitFingerprint {
            usedSettings = config.qbitFingerprint
            refused = false
            retryAfter = .distantPast
            problem = nil
            cookie = nil
            startOver()
        }
        guard configured, !refused, Date() >= retryAfter else {
            isLive = false
            return nil
        }
        let settings = usedSettings
        let answer = await update(signIn: true)
        // the settings changed while it was answering.
        guard settings == config.qbitFingerprint else { return nil }
        isLive = answer
        guard answer else {
            startOver()
            retryAfter = Date().addingTimeInterval(5)
            return nil
        }
        problem = nil
        var out: [String: BunoTorrent] = [:]
        for (hash, row) in rows {
            guard let torrent = BunoTorrent(hash: hash, row) else { continue }
            out[torrent.hash] = torrent
            if let first = row.str("infohash_v1")?.lowercased(), !first.isEmpty { out[first] = torrent }
        }
        return out
    }

    /// For the Test button. Tries again even after a refusal.
    func test() async -> String {
        guard configured else { return "Enter qBittorrent's address first." }
        usedSettings = ""
        if let torrents = await read() {
            let count = Set(torrents.values.map(\.hash)).count
            return "Working. \(count) torrent\(count == 1 ? "" : "s") in qBittorrent."
        }
        return problem ?? "Couldn't reach qBittorrent."
    }

    private func startOver() {
        base = nil
        rid = 0
        rows = [:]
    }

    // MARK: Calls

    private func send(_ request: URLRequest) async -> (status: Int, data: Data, cookie: String?)? {
        guard let (data, response) = try? await session.data(for: request) else { return nil }
        let http = response as? HTTPURLResponse
        return (http?.statusCode ?? 0, data, http?.value(forHTTPHeaderField: "Set-Cookie").flatMap(Self.sessionCookie))
    }

    /// "SID=abc", or "QBT_SID_8085=abc" since 5.2.
    static func sessionCookie(_ header: String) -> String? {
        header.range(of: #"\w*SID\w*=[^;,\s]+"#, options: .regularExpression).map { String(header[$0]) }
    }

    private var usesKey: Bool { BunoConfig.shared.qbitUser.bunoTrim.isEmpty && !BunoConfig.shared.qbitPassword.bunoTrim.isEmpty }

    /// With no user name, the second field is an API key (qBittorrent 5.2 and later).
    private var headers: [String: String] {
        if usesKey { return ["Authorization": "Bearer \(BunoConfig.shared.qbitPassword.bunoTrim)"] }
        return cookie.map { ["Cookie": $0] } ?? [:]
    }

    private func update(signIn: Bool) async -> Bool {
        if base == nil {
            base = await BunoNetwork.firstReachable(BunoConfig.shared.qbitCandidates, path: "/api/v2/app/version", timeout: 5)
        }
        guard let base, let url = BunoHTTP.url(base, "/api/v2/sync/maindata", ["rid": String(rid)]),
              let answer = await send(BunoHTTP.request(url, headers: headers, timeout: 6)) else {
            problem = "Couldn't reach qBittorrent."
            return false
        }
        if answer.status == 401 || answer.status == 403 {
            guard signIn, !usesKey, !BunoConfig.shared.qbitUser.bunoTrim.isEmpty else {
                refused = true
                problem = usesKey ? "qBittorrent refused the API key."
                    : signIn ? "qBittorrent needs a user name and password. Add them in Settings." : "qBittorrent accepted the password but still refused to answer."
                return false
            }
            guard await self.signIn(base) else { return false }
            rid = 0
            return await update(signIn: false)
        }
        guard answer.status == 200, let changes = BunoJSON.object(answer.data) else {
            problem = "qBittorrent answered with an error (\(answer.status))."
            return false
        }
        rows = Self.merged(rows, with: changes)
        rid = changes.int("rid") ?? 0
        return true
    }

    private func signIn(_ base: String) async -> Bool {
        guard let url = BunoHTTP.url(base, "/api/v2/auth/login") else { return false }
        let config = BunoConfig.shared
        var request = BunoHTTP.request(url, method: "POST", headers: ["Referer": base, "Content-Type": "application/x-www-form-urlencoded"], timeout: 6)
        request.httpBody = Data("username=\(Self.encoded(config.qbitUser.bunoTrim))&password=\(Self.encoded(config.qbitPassword))".utf8)
        guard let answer = await send(request) else {
            problem = "Couldn't reach qBittorrent."
            return false
        }
        if (200..<300).contains(answer.status), !String(decoding: answer.data, as: UTF8.self).contains("Fails") {
            cookie = answer.cookie
            return true
        }
        refused = true
        problem = answer.status == 403
            ? "qBittorrent has blocked this device for now after too many wrong passwords. Wait, or restart qBittorrent, then test again."
            : "qBittorrent refused the user name or password."
        return false
    }

    /// Letters and digits only, so a "+" or "&" in a password survives.
    static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? ""
    }

    /// Adds one `sync/maindata` answer to what is known. A torrent's row holds
    /// only the fields that changed, unless the answer is a full one.
    static func merged(_ old: [String: JSONObject], with changes: JSONObject) -> [String: JSONObject] {
        var rows = changes["full_update"] as? Bool == true ? [:] : old
        for (hash, value) in changes[obj: "torrents"] ?? [:] {
            guard let row = value as? JSONObject else { continue }
            rows[hash, default: [:]].merge(row) { _, new in new }
        }
        for case let hash as String in changes[arr: "torrents_removed"] { rows[hash] = nil }
        return rows
    }
}
