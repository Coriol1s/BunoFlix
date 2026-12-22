import Foundation
import NavigatorKit
import Observation

/// Live server downloads, read straight from Radarr's and Sonarr's queues.
/// Seerr only syncs with them about once a minute, which made the Flutter
/// app's progress slow and jumpy; this polls every 2 seconds while the
/// Requests tab is open and every 30 seconds otherwise, for the tab badge.
@MainActor
@Observable
final class BunoArrQueue {
    static let shared = BunoArrQueue()

    struct Item: Identifiable, Equatable {
        enum Phase: Equatable { case downloading, queued, paused, importing, stalled, failed }
        let id: String
        let queueID: Int
        let service: String
        let title: String
        let detail: String
        let quality: String?
        let size: Double
        let sizeLeft: Double
        let phase: Phase
        let message: String?
        let timeLeft: String?
        /// Bytes per second, measured between polls.
        var speed: Double?
        let movieID: Int?
        let episodeIDs: [Int]
        let poster: URL?
        let tmdbID: Int?
        let tvdbID: Int?
        let seasons: Set<Int>

        var progress: Double { size > 0 ? min(1, max(0, (size - sizeLeft) / size)) : 0 }
        var isActive: Bool { phase != .failed }
    }

    private(set) var items: [Item] = []
    private(set) var lastError: String?
    private(set) var updatedAt: Date?
    private(set) var configured = false

    /// Downloads that count for the tab badge.
    var activeCount: Int { items.filter { $0.phase == .downloading || $0.phase == .importing || $0.phase == .queued }.count }

    @ObservationIgnored private var bases: [String: String] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var fastViewers = 0
    @ObservationIgnored private var lastLeft: [String: (left: Double, at: Date)] = [:]
    @ObservationIgnored private var poked = false

    private init() {}

    /// Starts the loop once the app has its config.
    func start() {
        let cfg = BunoConfig.shared
        configured = cfg.radarrDirect || cfg.sonarrDirect
        guard configured, loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                let interval: Double = self.fastViewers > 0 ? 2 : 30
                await self.sleep(interval)
            }
        }
    }

    /// The Requests tab is showing: poll fast and refresh now.
    func beginWatching() {
        fastViewers += 1
        start()
        poke()
    }

    func endWatching() {
        fastViewers = max(0, fastViewers - 1)
    }

    private func poke() {
        poked = true
    }

    /// Waits up to `seconds`, ending early when the tab opens.
    private func sleep(_ seconds: Double) async {
        poked = false
        var waited = 0.0
        while waited < seconds, !poked, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            waited += 0.25
        }
    }

    // MARK: Reading the queues

    func refresh() async {
        let cfg = BunoConfig.shared
        var next: [Item] = []
        var errors: [String] = []
        if cfg.radarrDirect {
            do { next += try await radarr() } catch { errors.append(error.localizedDescription) }
        }
        if cfg.sonarrDirect {
            do { next += try await sonarr() } catch { errors.append(error.localizedDescription) }
        }
        let now = Date()
        for index in next.indices {
            let key = next[index].id
            if let previous = lastLeft[key], next[index].sizeLeft < previous.left {
                let seconds = now.timeIntervalSince(previous.at)
                if seconds > 0.5 { next[index].speed = (previous.left - next[index].sizeLeft) / seconds }
            } else if let old = items.first(where: { $0.id == key }), next[index].sizeLeft == old.sizeLeft {
                next[index].speed = next[index].phase == .downloading ? old.speed : nil
            }
            lastLeft[key] = (next[index].sizeLeft, now)
        }
        lastLeft = lastLeft.filter { key, _ in next.contains { $0.id == key } }
        // keep the order steady: downloading first, then the rest, newest list order.
        next.sort { rank($0.phase) < rank($1.phase) }
        let finished = items.contains { old in !next.contains { $0.id == old.id } }
        if next != items { items = next }
        if finished, errors.isEmpty { BunoAvailability.shared.queueChanged() }
        lastError = errors.isEmpty ? nil : errors.joined(separator: " ")
        updatedAt = now
    }

    private func rank(_ phase: Item.Phase) -> Int {
        switch phase {
        case .downloading: 0
        case .importing: 1
        case .queued, .paused: 2
        case .stalled: 3
        case .failed: 4
        }
    }

    private func base(_ service: String) async -> String? {
        if let cached = bases[service] { return cached }
        let cfg = BunoConfig.shared
        let candidates = service == "radarr" ? cfg.radarrCandidates : cfg.sonarrCandidates
        let found = await BunoNetwork.firstReachable(candidates, path: "/api/v3/system/status", timeout: 5)
        bases[service] = found
        return found
    }

    func get(_ service: String, _ path: String, _ query: [String: String], timeout: TimeInterval = 8) async throws -> Data {
        let cfg = BunoConfig.shared
        let key = (service == "radarr" ? cfg.radarrKey : cfg.sonarrKey).bunoTrim
        guard let base = await base(service), let url = BunoHTTP.url(base, "/api/v3\(path)", query) else {
            throw BunoError("Couldn't reach \(service.capitalized).")
        }
        let request = BunoHTTP.request(url, headers: ["X-Api-Key": key, "Accept": "application/json"], timeout: timeout)
        guard let response = await BunoHTTP.send(request), (200..<300).contains(response.status) else {
            // the address may have changed (VPN off): look again next time.
            bases[service] = nil
            throw BunoError("Couldn't reach \(service.capitalized).")
        }
        return response.data
    }

    private func records(_ data: Data) -> [JSONObject] {
        if let object = BunoJSON.object(data) {
            return object[arr: "records"].compactMap { $0 as? JSONObject }
        }
        return BunoJSON.array(data)?.compactMap { $0 as? JSONObject } ?? []
    }

    private func radarr() async throws -> [Item] {
        let data = try await get("radarr", "/queue", ["pageSize": "100", "includeMovie": "true", "includeUnknownMovieItems": "false"])
        return records(data).compactMap { row in
            guard let queueID = row.int("id") else { return nil }
            let movie = row[obj: "movie"]
            let title = movie?.str("title") ?? row.str("title") ?? "Movie"
            let year = movie?.int("year").map(String.init)
            return item(row, queueID: queueID, service: "radarr", title: title,
                        detail: [year, "Radarr"].compactMap { $0 }.joined(separator: " · "),
                        movieID: row.int("movieId"), episodeIDs: [], images: movie?[arr: "images"],
                        tmdbID: movie?.int("tmdbId"), tvdbID: nil, seasons: [])
        }
    }

    private func sonarr() async throws -> [Item] {
        let data = try await get("sonarr", "/queue", ["pageSize": "100", "includeSeries": "true", "includeEpisode": "true"])
        // a season pack lists one row per episode with the same download: group them.
        var grouped: [String: [JSONObject]] = [:]
        var order: [String] = []
        for row in records(data) {
            let key = row.str("downloadId") ?? "\(row.int("id") ?? 0)"
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(row)
        }
        return order.compactMap { key in
            guard let rows = grouped[key], let row = rows.first, let queueID = row.int("id") else { return nil }
            let series = row[obj: "series"]
            let title = series?.str("title") ?? row.str("title") ?? "Episode"
            let episodes = rows.compactMap { $0[obj: "episode"] }
            let code: String
            if episodes.count > 1, let first = episodes.first, let last = episodes.last {
                code = String(format: "S%02dE%02d–E%02d", first.int("seasonNumber") ?? 0,
                              first.int("episodeNumber") ?? 0, last.int("episodeNumber") ?? 0)
            } else if let episode = episodes.first {
                code = String(format: "S%02dE%02d", episode.int("seasonNumber") ?? 0, episode.int("episodeNumber") ?? 0)
            } else {
                code = ""
            }
            return item(row, queueID: queueID, service: "sonarr", title: title,
                        detail: [code.isEmpty ? nil : code, "Sonarr"].compactMap { $0 }.joined(separator: " · "),
                        movieID: nil, episodeIDs: rows.compactMap { $0.int("episodeId") }, images: series?[arr: "images"],
                        tmdbID: series?.int("tmdbId").flatMap { $0 > 0 ? $0 : nil }, tvdbID: series?.int("tvdbId"),
                        seasons: Set(rows.compactMap { $0[obj: "episode"]?.int("seasonNumber") ?? $0.int("seasonNumber") }))
        }
    }

    private func item(_ row: JSONObject, queueID: Int, service: String, title: String, detail: String,
                      movieID: Int?, episodeIDs: [Int], images: [Any]?, tmdbID: Int?, tvdbID: Int?, seasons: Set<Int>) -> Item {
        let status = (row.str("status") ?? "").lowercased()
        let tracked = (row.str("trackedDownloadStatus") ?? "").lowercased()
        let state = (row.str("trackedDownloadState") ?? "").lowercased()
        let size = BunoJSON.double(row["size"]) ?? 0
        let left = BunoJSON.double(row["sizeleft"]) ?? 0
        let messages = (row[arr: "statusMessages"].compactMap { $0 as? JSONObject })
            .flatMap { $0[arr: "messages"].compactMap { $0 as? String } }
        let message = row.str("errorMessage") ?? messages.first
        let phase: Item.Phase
        if state.hasPrefix("import") || (status == "completed" && state != "failedpending") {
            phase = .importing
        } else if status == "failed" || tracked == "error" || state.hasPrefix("failed") {
            phase = .failed
        } else if tracked == "warning" || status == "warning" || status == "stalled" {
            phase = .stalled
        } else if status == "paused" {
            phase = .paused
        } else if status == "queued" || status == "delay" || status == "delayed" || status == "downloadclientunavailable" {
            phase = .queued
        } else {
            phase = .downloading
        }
        let quality = (row[obj: "quality"]?[obj: "quality"])?.str("name")
        let poster = (images ?? []).compactMap { $0 as? JSONObject }
            .first { $0.str("coverType") == "poster" }
            .flatMap { $0.str("remoteUrl") ?? $0.str("url") }
            .flatMap { URL(string: $0) }
            .flatMap { $0.scheme == "https" ? $0 : nil }
        return Item(id: "\(service)-\(row.str("downloadId") ?? String(queueID))", queueID: queueID, service: service,
                    title: title, detail: detail, quality: quality, size: size, sizeLeft: left, phase: phase,
                    message: message, timeLeft: Self.timeLeft(row.str("timeleft")), speed: nil,
                    movieID: movieID, episodeIDs: episodeIDs, poster: poster,
                    tmdbID: tmdbID, tvdbID: tvdbID, seasons: seasons)
    }

    /// "00:04:12" or "1.02:00:00" → "4 min" / "1 d 2 h".
    static func timeLeft(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        var days = 0
        var clock = raw
        if let dot = raw.firstIndex(of: "."), raw[..<dot].allSatisfy(\.isNumber), raw.filter({ $0 == ":" }).count == 2 {
            days = Int(raw[..<dot]) ?? 0
            clock = String(raw[raw.index(after: dot)...])
        }
        let parts = clock.split(separator: ":").compactMap { Int($0.prefix(2)) }
        guard parts.count == 3 else { return nil }
        let hours = parts[0], minutes = parts[1], seconds = parts[2]
        if days > 0 { return "\(days) d \(hours) h" }
        if hours > 0 { return "\(hours) h \(minutes) min" }
        if minutes > 0 { return "\(minutes) min" }
        return seconds > 0 ? "\(seconds) s" : nil
    }

    // MARK: Actions

    /// Removes the download (and blocklists the release) and asks for another.
    func searchAgain(_ item: Item) async throws {
        _ = try await BunoArr.send(service: item.service, method: "DELETE", path: "/queue/\(item.queueID)",
                                   query: ["removeFromClient": "true", "blocklist": "true"])
        if item.service == "radarr", let movieID = item.movieID {
            _ = try await BunoArr.send(service: "radarr", method: "POST", path: "/command",
                                       json: ["name": "MoviesSearch", "movieIds": [movieID]])
        } else if !item.episodeIDs.isEmpty {
            _ = try await BunoArr.send(service: "sonarr", method: "POST", path: "/command",
                                       json: ["name": "EpisodeSearch", "episodeIds": item.episodeIDs])
        }
        await refresh()
    }

    /// Removes the download from the queue and the download client.
    func remove(_ item: Item) async throws {
        _ = try await BunoArr.send(service: item.service, method: "DELETE", path: "/queue/\(item.queueID)",
                                   query: ["removeFromClient": "true", "blocklist": "false"])
        await refresh()
    }
}
