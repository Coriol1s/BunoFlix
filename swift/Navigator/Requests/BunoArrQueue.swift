import Foundation
import NavigatorKit
import Observation

/// Live server downloads. Radarr's and Sonarr's queues say what each
/// download is, but they only ask the download client for its progress once
/// a minute. So the numbers come from qBittorrent itself, every second while
/// the Requests tab is open. Without its address in Settings, this makes
/// Radarr and Sonarr ask it every few seconds instead.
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
        var size: Double
        var sizeLeft: Double
        var phase: Phase
        var message: String?
        var timeLeft: String?
        /// Bytes per second.
        var speed: Double?
        let movieID: Int?
        let episodeIDs: [Int]
        let poster: URL?
        let tmdbID: Int?
        let tvdbID: Int?
        let seasons: Set<Int>
        /// The torrent's hash.
        let downloadID: String?

        var progress: Double { size > 0 ? min(1, max(0, (size - sizeLeft) / size)) : 0 }
        var isActive: Bool { phase != .failed }
    }

    private(set) var items: [Item] = []
    private(set) var lastError: String?
    private(set) var updatedAt: Date?
    private(set) var configured = false
    /// Where the numbers come from, for the line above the list.
    private(set) var source = ""

    /// Downloads that count for the tab badge.
    var activeCount: Int { items.filter { $0.phase == .downloading || $0.phase == .importing || $0.phase == .queued }.count }

    @ObservationIgnored private var bases: [String: String] = [:]
    @ObservationIgnored private var loops: [Task<Void, Never>] = []
    @ObservationIgnored private var arrItems: [String: [Item]] = [:]
    @ObservationIgnored private var arrErrors: [String: String] = [:]
    @ObservationIgnored private var arrRead = false
    @ObservationIgnored private var torrents: [String: BunoTorrent]?
    @ObservationIgnored private var lastNudge = Date.distantPast
    @ObservationIgnored private var fastViewers = 0
    @ObservationIgnored private var lastLeft: [String: (left: Double, at: Date)] = [:]
    @ObservationIgnored private var pokes = 0

    private init() {}

    /// Starts the loops once the app has its config.
    func start() {
        let cfg = BunoConfig.shared
        configured = cfg.radarrDirect || cfg.sonarrDirect || BunoQbit.shared.configured
        guard configured, loops.isEmpty else { return }
        loops = [
            Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    await self.refresh()
                    await self.sleep(self.fastViewers > 0 ? 3 : 30)
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    await self.readTorrents()
                    await self.sleep(self.fastViewers > 0 ? 1 : 30)
                }
            },
        ]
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

    /// Ends both waits, so the numbers are fresh when the tab opens.
    private func poke() { pokes += 1 }

    /// Waits up to `seconds`, ending early when the tab opens.
    private func sleep(_ seconds: Double) async {
        let seen = pokes
        var waited = 0.0
        while waited < seconds, pokes == seen, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            waited += 0.25
        }
    }

    // MARK: Reading the queues

    /// What Radarr and Sonarr are waiting for.
    func refresh() async {
        let cfg = BunoConfig.shared
        if fastViewers > 0 { await nudge() }
        for (service, on) in [("radarr", cfg.radarrDirect), ("sonarr", cfg.sonarrDirect)] {
            guard on else {
                arrItems[service] = nil
                arrErrors[service] = nil
                continue
            }
            do {
                arrItems[service] = try await service == "radarr" ? radarr() : sonarr()
                arrErrors[service] = nil
            } catch {
                // keep the last list: one missed answer must not empty the page.
                arrErrors[service] = error.localizedDescription
            }
        }
        arrRead = true
        publish()
    }

    /// Has Radarr and Sonarr ask the download client now instead of at their
    /// next full minute. Rarely needed when qBittorrent answers here itself.
    private func nudge() async {
        guard Date().timeIntervalSince(lastNudge) > (torrents == nil ? 5 : 20) else { return }
        lastNudge = Date()
        let cfg = BunoConfig.shared
        async let first = command("radarr", on: cfg.radarrDirect)
        async let second = command("sonarr", on: cfg.sonarrDirect)
        _ = await (first, second)
        if torrents == nil { try? await Task.sleep(for: .milliseconds(700)) }
    }

    private func command(_ service: String, on: Bool) async -> Bool {
        guard on, let base = await base(service), let url = BunoHTTP.url(base, "/api/v3/command") else { return false }
        let key = (service == "radarr" ? BunoConfig.shared.radarrKey : BunoConfig.shared.sonarrKey).bunoTrim
        let request = BunoHTTP.request(url, method: "POST", headers: ["X-Api-Key": key], json: ["name": "RefreshMonitoredDownloads"], timeout: 6)
        return await BunoHTTP.send(request).map { (200..<300).contains($0.status) } ?? false
    }

    private func readTorrents() async {
        configured = BunoConfig.shared.radarrDirect || BunoConfig.shared.sonarrDirect || BunoQbit.shared.configured
        let before = torrents
        torrents = await BunoQbit.shared.read()
        guard BunoQbit.shared.configured || before != nil else { return }
        // one started or finished: Radarr and Sonarr should hear of it now, not in a minute.
        if let before, let torrents {
            let changed = torrents.contains { hash, torrent in before[hash].map { $0.state != torrent.state && torrent.state == .done } ?? true }
            if changed {
                lastNudge = .distantPast
            }
        }
        publish()
    }

    private func publish() {
        let now = Date()
        var next = ["radarr", "sonarr"].flatMap { arrItems[$0] ?? [] }
        if let torrents {
            next = next.map { item in
                guard let hash = item.downloadID?.lowercased(), let torrent = torrents[hash] else { return item }
                return Self.item(item, live: torrent)
            }
            next += Self.others(torrents, known: Set(next.compactMap { $0.downloadID?.lowercased() }))
        }
        for index in next.indices where next[index].speed == nil && next[index].phase == .downloading {
            // the size left changes only when Radarr or Sonarr asked again, so time it from the last change.
            let key = next[index].id, left = next[index].sizeLeft
            if let previous = lastLeft[key] {
                if left < previous.left {
                    let seconds = now.timeIntervalSince(previous.at)
                    if seconds > 0.5 { next[index].speed = (previous.left - left) / seconds }
                    lastLeft[key] = (left, now)
                } else if now.timeIntervalSince(previous.at) < 90 {
                    next[index].speed = items.first { $0.id == key }?.speed
                }
            } else {
                lastLeft[key] = (left, now)
            }
        }
        lastLeft = lastLeft.filter { key, _ in next.contains { $0.id == key } }
        // keep the order steady: downloading first, then the rest, newest list order.
        let ordered = next.enumerated().sorted { (rank($0.element.phase), $0.offset) < (rank($1.element.phase), $1.offset) }.map(\.element)
        let finished = items.contains { old in !ordered.contains { $0.id == old.id } }
        if ordered != items { items = ordered }
        if finished, arrErrors.isEmpty { BunoAvailability.shared.queueChanged() }
        let qbit = BunoQbit.shared
        let errors = [arrErrors["radarr"], arrErrors["sonarr"], qbit.configured ? qbit.problem : nil].compactMap { $0 }
        let error = errors.isEmpty ? nil : errors.joined(separator: " ")
        if lastError != error { lastError = error }
        let from = torrents != nil ? "· from qBittorrent" : "· from Radarr and Sonarr"
        if source != from { source = from }
        if torrents != nil || (arrRead && errors.isEmpty) { updatedAt = now }
    }

    /// Radarr's or Sonarr's row with the torrent's own numbers.
    static func item(_ item: Item, live torrent: BunoTorrent) -> Item {
        var out = item
        if torrent.size > 0 {
            out.size = torrent.size
            out.sizeLeft = min(torrent.size, torrent.left)
        }
        out.speed = nil
        out.timeLeft = nil
        switch torrent.state {
        case .downloading:
            out.phase = .downloading
            out.message = nil
            out.speed = torrent.speed
            out.timeLeft = torrent.timeLeft
        case .findingInfo:
            out.phase = .queued
            out.message = "Getting the file list from other people sharing it."
        case .waiting:
            out.phase = .queued
            out.message = nil
        case .noSeeds:
            out.phase = .stalled
            out.message = torrent.seeds > 0 ? "Connected, but nobody is sending data right now." : "Nobody is sharing it right now."
        case .paused:
            out.phase = .paused
            out.message = nil
        case .failed:
            out.phase = .failed
            out.message = item.message ?? "qBittorrent reports an error with this download."
        case .done:
            out.sizeLeft = 0
            // a problem moving it into the library is Radarr's or Sonarr's to tell.
            if item.phase != .stalled && item.phase != .failed { out.phase = .importing }
        }
        return out
    }

    /// Torrents added by hand, or too new for Radarr and Sonarr to list.
    static func others(_ torrents: [String: BunoTorrent], known: Set<String>) -> [Item] {
        Dictionary(grouping: torrents, by: \.value.hash)
            .filter { hash, pairs in !known.contains(hash) && !pairs.contains { known.contains($0.key) } }
            .compactMap { $0.value.first?.value }
            .filter { $0.state != .done }
            .sorted { $0.name < $1.name }
            .map { torrent in
                item(Item(id: "qbittorrent-\(torrent.hash)", queueID: 0, service: "qbittorrent", title: BunoTorrent.readable(torrent.name),
                          detail: "qBittorrent", quality: nil, size: 0, sizeLeft: 0, phase: .queued, message: nil, timeLeft: nil, speed: nil,
                          movieID: nil, episodeIDs: [], poster: nil, tmdbID: nil, tvdbID: nil, seasons: [], downloadID: torrent.hash), live: torrent)
            }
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
                    tmdbID: tmdbID, tvdbID: tvdbID, seasons: seasons, downloadID: row.str("downloadId"))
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
