import Foundation
import NavigatorKit

/// Interactive Radarr and Sonarr v3 API client with Tailscale VPN/Funnel failover.
@MainActor
enum BunoArr {
    struct MovieHit: Identifiable, Sendable {
        let id: Int
        let title: String
        let year: Int?
        let tmdbId: Int
        let inLibrary: Bool
    }

    struct SeriesHit: Identifiable, Sendable {
        let id: Int
        let title: String
        let year: Int?
        let tvdbId: Int
        let inLibrary: Bool
    }

    struct SonarrEpisode: Identifiable, Sendable {
        let id: Int
        let season: Int
        let number: Int
        let title: String
        let hasFile: Bool
        let airDate: String?
    }

    static func send(
        service: String,
        method: String = "GET",
        path: String,
        query: [String: String] = [:],
        json: Any? = nil,
        timeout: TimeInterval = 20
    ) async throws -> Data {
        let isRadarr = service == "radarr"
        let cfg = BunoConfig.shared
        let candidates = isRadarr ? cfg.radarrCandidates : cfg.sonarrCandidates
        let key = (isRadarr ? cfg.radarrKey : cfg.sonarrKey).bunoTrim
        guard !candidates.isEmpty, !key.isEmpty else {
            throw BunoError("\(service.capitalized) isn't configured in Settings › BunoFlix.")
        }
        guard let base = await BunoNetwork.firstReachable(candidates, path: "/api/v3/system/status", timeout: 5) else {
            throw BunoError("Couldn't reach \(service.capitalized).")
        }
        guard let url = BunoHTTP.url(base, "/api/v3\(path)", query) else {
            throw BunoError("Bad \(service.capitalized) URL.")
        }
        let headers = ["X-Api-Key": key, "Accept": "application/json"]
        guard let res = await BunoHTTP.send(BunoHTTP.request(url, method: method, headers: headers, json: json, timeout: timeout)) else {
            throw BunoError("Couldn't reach \(service.capitalized).")
        }
        if res.status == 401 || res.status == 403 {
            throw BunoError("\(service.capitalized) rejected the API key.")
        }
        guard (200..<300).contains(res.status) else {
            throw BunoError("\(service.capitalized) answered HTTP \(res.status).")
        }
        return res.data
    }

    // MARK: Radarr

    static func lookupMovies(term: String) async throws -> [MovieHit] {
        let data = try await send(service: "radarr", path: "/movie/lookup", query: ["term": term])
        guard let arr = BunoJSON.array(data) else { return [] }
        return arr.compactMap { item in
            guard let m = item as? JSONObject,
                  let tmdb = m.int("tmdbId"),
                  let title = m.str("title") else { return nil }
            let existingId = m.int("id") ?? 0
            return MovieHit(id: tmdb, title: title, year: m.int("year"), tmdbId: tmdb, inLibrary: existingId > 0)
        }
    }

    static func addMovie(tmdbId: Int) async throws {
        let lookupData = try await send(service: "radarr", path: "/movie/lookup", query: ["term": "tmdb:\(tmdbId)"])
        guard let arr = BunoJSON.array(lookupData), var movie = arr.first as? JSONObject else {
            throw BunoError("Radarr could not find that movie.")
        }
        if (movie.int("id") ?? 0) > 0 {
            throw BunoError("Already in Radarr.")
        }
        let profileId = try await firstInt(service: "radarr", path: "/qualityprofile", field: "id")
        let rootPath = try await firstString(service: "radarr", path: "/rootfolder", field: "path")
        guard let profileId, let rootPath else {
            throw BunoError("Radarr has no quality profile or root folder set.")
        }
        movie["qualityProfileId"] = profileId
        movie["rootFolderPath"] = rootPath
        movie["monitored"] = true
        movie["addOptions"] = ["searchForMovie": true]
        _ = try await send(service: "radarr", method: "POST", path: "/movie", json: movie)
    }

    // MARK: Sonarr

    static func lookupSeries(term: String) async throws -> [SeriesHit] {
        let data = try await send(service: "sonarr", path: "/series/lookup", query: ["term": term])
        guard let arr = BunoJSON.array(data) else { return [] }
        return arr.compactMap { item in
            guard let s = item as? JSONObject,
                  let tvdb = s.int("tvdbId"),
                  let title = s.str("title") else { return nil }
            let existingId = s.int("id") ?? 0
            return SeriesHit(id: tvdb, title: title, year: s.int("year"), tvdbId: tvdb, inLibrary: existingId > 0)
        }
    }

    /// Resolves a TMDB TV ID to its TVDB ID for Sonarr.
    static func tvdbId(forTMDB tmdbId: Int) async -> Int? {
        guard BunoConfig.shared.hasTmdb else { return nil }
        let ext = await BunoRanker.shared.tmdb("/tv/\(tmdbId)/external_ids")
        return ext?.int("tvdb_id")
    }

    /// Finds or adds a series in Sonarr with nothing monitored, then loads its
    /// episode list (polling briefly after a fresh add).
    static func loadEpisodes(tvdbId: Int, anime: Bool = false) async throws -> (seriesId: Int, episodes: [SonarrEpisode]) {
        var seriesId: Int?
        let existing = try await send(service: "sonarr", path: "/series", query: ["tvdbId": "\(tvdbId)"])
        if let arr = BunoJSON.array(existing), let first = arr.first as? JSONObject {
            seriesId = first.int("id")
        }

        if seriesId == nil {
            let lookupData = try await send(service: "sonarr", path: "/series/lookup", query: ["term": "tvdb:\(tvdbId)"])
            guard let arr = BunoJSON.array(lookupData), var series = arr.first as? JSONObject else {
                throw BunoError("Sonarr could not find that series.")
            }
            let profileId = try await firstInt(service: "sonarr", path: "/qualityprofile", field: "id")
            let rootPath = try await firstString(service: "sonarr", path: "/rootfolder", field: "path")
            guard let profileId, let rootPath else {
                throw BunoError("Sonarr has no quality profile or root folder set.")
            }
            series["qualityProfileId"] = profileId
            series["rootFolderPath"] = rootPath
            series["monitored"] = true
            series["seasonFolder"] = true
            series["addOptions"] = [
                "monitor": "none",
                "searchForMissingEpisodes": false,
                "searchForCutoffUnmetEpisodes": false,
            ]
            if anime { series["seriesType"] = "anime" }
            let addedData = try await send(service: "sonarr", method: "POST", path: "/series", json: series)
            seriesId = BunoJSON.object(addedData)?.int("id")
        }

        guard let sid = seriesId else {
            throw BunoError("Sonarr did not return a series ID.")
        }

        var episodes: [SonarrEpisode] = []
        for _ in 0..<15 {
            episodes = try await fetchEpisodes(seriesId: sid)
            if !episodes.isEmpty { break }
            try? await Task.sleep(for: .seconds(1))
        }
        guard !episodes.isEmpty else {
            throw BunoError("Sonarr has not listed the episodes yet. Try again in a moment.")
        }
        return (sid, episodes)
    }

    static func requestEpisodes(_ episodeIds: [Int]) async throws {
        guard !episodeIds.isEmpty else { return }
        _ = try await send(service: "sonarr", method: "PUT", path: "/episode/monitor", json: [
            "episodeIds": episodeIds,
            "monitored": true,
        ])
        _ = try await send(service: "sonarr", method: "POST", path: "/command", json: [
            "name": "EpisodeSearch",
            "episodeIds": episodeIds,
        ])
    }

    private static func fetchEpisodes(seriesId: Int) async throws -> [SonarrEpisode] {
        let data = try await send(service: "sonarr", path: "/episode", query: ["seriesId": "\(seriesId)"])
        guard let arr = BunoJSON.array(data) else { return [] }
        let out: [SonarrEpisode] = arr.compactMap { item in
            guard let e = item as? JSONObject,
                  let id = e.int("id"),
                  let season = e.int("seasonNumber"),
                  let number = e.int("episodeNumber") else { return nil }
            return SonarrEpisode(
                id: id,
                season: season,
                number: number,
                title: e.str("title") ?? "Episode \(number)",
                hasFile: BunoJSON.bool(e["hasFile"]) ?? false,
                airDate: e.str("airDate")
            )
        }
        return out.sorted { $0.season != $1.season ? $0.season < $1.season : $0.number < $1.number }
    }

    private static func firstInt(service: String, path: String, field: String) async throws -> Int? {
        let data = try await send(service: service, path: path)
        return (BunoJSON.array(data)?.first as? JSONObject)?.int(field)
    }

    private static func firstString(service: String, path: String, field: String) async throws -> String? {
        let data = try await send(service: service, path: path)
        return (BunoJSON.array(data)?.first as? JSONObject)?.str(field)
    }
}
