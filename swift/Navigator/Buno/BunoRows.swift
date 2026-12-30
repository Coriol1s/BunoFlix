import Foundation
import NavigatorKit

/// Wires BunoFlix's recommendation rows into `HomeStore.extraSections`,
/// resolving TMDB candidates into IMDb-keyed `CatalogTitle`s with a capped
/// disk cache so subsequent Home loads are instant.
@MainActor
enum BunoRows {
    private static let cacheLimit = 2_000
    private static var memoryCache: [String: CachedEntry] = [:]
    private static var cacheLoaded = false
    private static var installed = false

    private struct CachedEntry: Codable, Sendable {
        var title: CatalogTitle?
        var stamp: Double
    }

    private static var cacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("buno-tmdb-titles.json")
    }

    static func install() {
        guard !installed else { return }
        installed = true
        HomeStore.extraSections = { service, index in
            await buildSections(service: service, index: index)
        }
    }

    /// `service` is nil in Nuvio mode, which has no library. The rows are the
    /// same ones, and a server that doesn't answer isn't waited for.
    static func buildSections(service: JellyfinService?, index: JellyfinLibraryIndex?) async -> [CatalogSection] {
        BunoTaste.shared.load()
        async let git: Void = BunoTaste.shared.syncGit()
        let known = service.map { BunoJellyfin(session: $0.session) } ?? BunoRanker.shared.jellyfin
        var jf: BunoJellyfin?
        if let known, await BunoNetwork.firstReachable([known.base], path: "/System/Info/Public", timeout: 4) != nil { jf = known }
        BunoRanker.shared.jellyfin = jf
        BunoTaste.shared.jellyfin = jf
        if let jf {
            BunoConfig.shared.jellyfin = jf
            await BunoConfig.shared.pull()
            await BunoTaste.shared.pull()
        }
        await git

        guard BunoConfig.shared.hasTmdb else { return [] }
        loadCache()

        // Moonbase's row loads beside the others, so it does not hold Home up.
        let moonbase = Task { () -> [CatalogSection] in
            guard service != nil, let jf else { return [] }
            await BunoMoonbase.shared.ping(jellyfin: jf)
            return await BunoMoonbaseExtras.shared.loadExtraHomeSections(index: index)
        }

        let rows = await BunoRanker.shared.buildRows()
        if rows.isEmpty {
            if BunoConfig.shared.rowMood {
                let moodLabel = BunoRanker.moods.first { $0.id == BunoRanker.shared.mood }?.label ?? "Feel-Good"
                return [CatalogSection(id: "buno:mood", name: "In the mood: \(moodLabel)", items: [])]
            }
            return []
        }

        // Gather unique TMDB candidates across all rows in order.
        var needed: [(key: String, kind: String, id: String)] = []
        var seen = Set<String>()
        for row in rows {
            for cand in row.items where !cand.id.isEmpty {
                let k = cand.key
                if memoryCache[k] == nil, seen.insert(k).inserted {
                    needed.append((k, cand.kind, cand.id))
                }
            }
        }

        if !needed.isEmpty {
            let query = ["append_to_response": "external_ids,images", "include_image_language": "en,null"]
            var jobs: [(key: String, kind: CatalogKind, request: URLRequest)] = []
            for item in needed {
                guard let req = BunoRanker.shared.tmdbRequest("/\(item.kind)/\(item.id)", query) else { continue }
                jobs.append((item.key, item.kind == "tv" ? .series : .movie, req))
            }
            let responses = await BunoHTTP.all(jobs.map(\.request), width: 10)
            let now = Date().timeIntervalSince1970
            var changed = false
            for (job, res) in zip(jobs, responses) {
                guard let res, res.status == 200 else { continue }
                let title = TMDBClient.bunoTitle(detail: res.data, kind: job.kind)
                memoryCache[job.key] = CachedEntry(title: title, stamp: now)
                changed = true
            }
            if changed { saveCache() }
        }

        let now = Date().timeIntervalSince1970
        var sections: [CatalogSection] = []
        var hasMood = false
        for row in rows {
            if row.id == "mood" { hasMood = true }
            var entries: [CatalogEntry] = []
            var seenIDs = Set<String>()
            for cand in row.items {
                guard let hit = memoryCache[cand.key], var title = hit.title else { continue }
                title.artworkComplete = true
                memoryCache[cand.key]?.stamp = now
                let entry = index?.entry(title) ?? CatalogEntry(title: title, libraryItemID: nil)
                if seenIDs.insert(entry.id).inserted {
                    entries.append(entry)
                }
            }
            if !entries.isEmpty || row.id == "mood" {
                sections.append(CatalogSection(id: "buno:\(row.id)", name: row.title, items: entries))
            }
        }

        if !hasMood, BunoConfig.shared.rowMood {
            let moodLabel = BunoRanker.moods.first { $0.id == BunoRanker.shared.mood }?.label ?? "Feel-Good"
            sections.insert(CatalogSection(id: "buno:mood", name: "In the mood: \(moodLabel)", items: []), at: min(1, sections.count))
        }

        sections.append(contentsOf: await moonbase.value)
        var ownedIDs = Set<String>()
        let owned = sections.flatMap(\.items).compactMap(\.libraryItemID).filter { ownedIDs.insert($0).inserted }
        if jf != nil { Task { await BunoMoonbaseExtras.shared.refreshBadges(for: owned) } }

        return sections
    }

    static func resolveCatalogTitle(kind: CatalogKind, tmdbID: Int) async -> CatalogTitle? {
        loadCache()
        let key = "\(kind == .series ? "tv" : "movie"):\(tmdbID)"
        if let hit = memoryCache[key] { return hit.title }
        let path = "/\(kind == .series ? "tv" : "movie")/\(tmdbID)"
        guard let req = BunoRanker.shared.tmdbRequest(path, ["append_to_response": "external_ids,images", "include_image_language": "en,null"]),
              let res = await BunoHTTP.send(req), res.status == 200 else { return nil }
        let title = TMDBClient.bunoTitle(detail: res.data, kind: kind)
        memoryCache[key] = CachedEntry(title: title, stamp: Date().timeIntervalSince1970)
        saveCache()
        return title
    }

    /// Adds a title to Trakt watchlist via `BunoRanker`.
    @discardableResult
    static func addToTraktWatchlist(kind: CatalogKind, tmdbID: Int) async -> Bool {
        await BunoRanker.shared.traktWatchlistAdd(kind: kind == .series ? "tv" : "movie", tmdb: tmdbID)
    }

    private static func loadCache() {
        guard !cacheLoaded else { return }
        cacheLoaded = true
        guard let url = cacheURL, let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: CachedEntry].self, from: data) else { return }
        memoryCache = decoded
    }

    private static func saveCache() {
        guard let url = cacheURL else { return }
        if memoryCache.count > cacheLimit {
            let keep = memoryCache.sorted { $0.value.stamp > $1.value.stamp }.prefix(cacheLimit)
            memoryCache = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        let snapshot = memoryCache
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}
