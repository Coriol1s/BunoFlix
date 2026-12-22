import Foundation
import NavigatorKit
import Observation

/// Tells an approved request that is downloading from one that is not out
/// yet or that nothing was found for, from Radarr's and Sonarr's libraries
/// and their live queue.
@MainActor
@Observable
final class BunoAvailability {
    static let shared = BunoAvailability()

    private struct Series: Sendable {
        var seasons: [Int: ArrSeasonState]
    }
    private struct Shows: Sendable {
        var byTVDB: [Int: Series] = [:]
        var byTMDB: [Int: Series] = [:]
    }

    private var movies: [Int: ArrMovieState]?
    private var shows: Shows?
    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private var loading = false

    private init() {}

    /// Reads both libraries, at most every few minutes.
    func load(maxAge: TimeInterval = 180) async {
        if let loadedAt, Date().timeIntervalSince(loadedAt) < maxAge { return }
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let config = BunoConfig.shared
        async let movieData = library("radarr", "/movie", on: config.radarrDirect)
        async let seriesData = library("sonarr", "/series", on: config.sonarrDirect)
        if let data = await movieData, let found = await Self.readMovies(data) { movies = found }
        if let data = await seriesData, let found = await Self.readShows(data) { shows = found }
        loadedAt = Date()
    }

    private func library(_ service: String, _ path: String, on: Bool) async -> Data? {
        guard on else { return nil }
        return try? await BunoArrQueue.shared.get(service, path, [:], timeout: 25)
    }

    /// A download left the queue, so what is on disk may have changed.
    func queueChanged() {
        guard loadedAt != nil else { return }
        Task { await load(maxAge: 5) }
    }

    @concurrent
    private nonisolated static func readMovies(_ data: Data) async -> [Int: ArrMovieState]? {
        guard let rows = BunoJSON.array(data) else { return nil }
        var out: [Int: ArrMovieState] = [:]
        for case let row as JSONObject in rows {
            guard let id = row.int("tmdbId") else { continue }
            out[id] = ArrMovieState(hasFile: row["hasFile"] as? Bool ?? false, status: row.str("status") ?? "")
        }
        return out
    }

    @concurrent
    private nonisolated static func readShows(_ data: Data) async -> Shows? {
        guard let rows = BunoJSON.array(data) else { return nil }
        var out = Shows()
        for case let row as JSONObject in rows {
            var series = Series(seasons: [:])
            for case let season as JSONObject in row[arr: "seasons"] {
                guard let number = season.int("seasonNumber"), number > 0 else { continue }
                let counts = season[obj: "statistics"]
                series.seasons[number] = ArrSeasonState(monitored: season["monitored"] as? Bool ?? false,
                                                        files: counts?.int("episodeFileCount") ?? 0,
                                                        aired: counts?.int("episodeCount") ?? 0,
                                                        total: counts?.int("totalEpisodeCount") ?? 0)
            }
            if let id = row.int("tvdbId"), id > 0 { out.byTVDB[id] = series }
            if let id = row.int("tmdbId"), id > 0 { out.byTMDB[id] = series }
        }
        return out
    }

    // MARK: Answers

    func movie(tmdbID: Int, releaseDate: String?, seerrDownloading: Bool) -> SeerrProgress {
        let queue = BunoArrQueue.shared
        if queue.items.contains(where: { $0.service == "radarr" && $0.tmdbID == tmdbID && $0.phase != .failed }) { return .downloading }
        // the live queue knows better than Seerr, which can be a minute behind.
        if seerrDownloading, !BunoConfig.shared.radarrDirect || queue.updatedAt == nil { return .downloading }
        return movies?[tmdbID]?.progress ?? SeerrProgress.byDate(releaseDate)
    }

    /// `seasons` nil means every season Sonarr is watching.
    func show(tmdbID: Int, tvdbID: Int?, seasons: [Int]?, airDates: [Int: String] = [:], releaseDate: String?,
              seerrDownloading: Bool) -> SeerrProgress {
        let queue = BunoArrQueue.shared
        let queued = queue.items.contains { item in
            guard item.service == "sonarr", item.phase != .failed else { return false }
            guard item.tmdbID == tmdbID || (tvdbID != nil && item.tvdbID == tvdbID) else { return false }
            return seasons.map { !item.seasons.isDisjoint(with: $0) } ?? true
        }
        if queued { return .downloading }
        if seerrDownloading, !BunoConfig.shared.sonarrDirect || queue.updatedAt == nil { return .downloading }
        let series = tvdbID.flatMap { shows?.byTVDB[$0] } ?? shows?.byTMDB[tmdbID]
        let wanted = seasons ?? series?.seasons.filter { $0.value.monitored }.map(\.key) ?? []
        let parts = wanted.map { number in
            series?.seasons[number]?.progress(airDate: airDates[number] ?? (number == 1 ? releaseDate : nil))
                ?? SeerrProgress.byDate(airDates[number] ?? releaseDate)
        }
        return SeerrProgress.combined(parts) ?? SeerrProgress.byDate(releaseDate)
    }

    /// For a poster or the request sheet. Nil when the title is not being fetched.
    func progress(_ item: SeerrMediaItem) -> SeerrProgress? {
        guard item.state == .processing else { return nil }
        return item.type == .movie
            ? movie(tmdbID: item.tmdbID, releaseDate: item.releaseDate, seerrDownloading: item.isDownloading)
            : show(tmdbID: item.tmdbID, tvdbID: item.tvdbID, seasons: nil, releaseDate: item.releaseDate, seerrDownloading: item.isDownloading)
    }

    /// For the title page and the request sheet once Seerr has answered.
    func progress(_ status: SeerrTitleStatus, type: SeerrMediaType) -> SeerrProgress? {
        guard status.displayState(for: type) == .processing else { return nil }
        if type == .movie {
            return movie(tmdbID: status.tmdbID, releaseDate: status.releaseDate, seerrDownloading: status.isDownloading)
        }
        let waiting = (status.seasons ?? []).filter { $0.state == .processing }
        guard !waiting.isEmpty else {
            return show(tmdbID: status.tmdbID, tvdbID: status.tvdbID, seasons: nil, releaseDate: status.releaseDate,
                        seerrDownloading: status.isDownloading)
        }
        return SeerrProgress.combined(waiting.compactMap { progress($0, of: status) })
    }

    /// For one season in the season lists.
    func progress(_ season: SeerrSeason, of status: SeerrTitleStatus) -> SeerrProgress? {
        guard season.state == .processing else { return nil }
        return show(tmdbID: status.tmdbID, tvdbID: status.tvdbID, seasons: [season.seasonNumber],
                    airDates: season.airDate.map { [season.seasonNumber: $0] } ?? [:], releaseDate: season.airDate,
                    seerrDownloading: status.downloadingSeasons.contains(season.seasonNumber))
    }

    /// For a request row: only the seasons that request asked for.
    func progress(_ row: SeerrRequestRow, media: SeerrMediaItem?) -> SeerrProgress? {
        if row.type == .movie {
            guard row.state == .processing else { return nil }
            return movie(tmdbID: row.tmdbID, releaseDate: media?.releaseDate, seerrDownloading: row.isDownloading)
        }
        // a show partly on the server says so for every request; its own seasons may still be missing.
        let known = row.state == .partial && !row.seasons.isEmpty && row.requestStatus != SeerrRequestStatus.pending && shows != nil
        guard row.state == .processing || known else { return nil }
        return show(tmdbID: row.tmdbID, tvdbID: row.tvdbID ?? media?.tvdbID, seasons: row.seasons.isEmpty ? nil : row.seasons,
                    airDates: media?.seasonDates ?? [:], releaseDate: media?.releaseDate, seerrDownloading: row.isDownloading)
    }
}
