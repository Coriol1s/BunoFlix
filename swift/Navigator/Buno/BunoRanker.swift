import Foundation
import NavigatorKit
import NuvioKit

/// One TMDB title being considered for a row.
final class BunoCand: @unchecked Sendable {
    let kind: String
    let id: String
    let lang: String
    let genreIds: [Int]
    let vote: Double
    let votes: Int
    let popularity: Double
    let year: Int?
    let date: String
    var score = 0.0
    var reason: String?

    init(kind: String, row: JSONObject) {
        self.kind = kind
        id = row.str("id") ?? ""
        lang = (row.str("original_language") ?? "").lowercased()
        genreIds = row[arr: "genre_ids"].compactMap { BunoJSON.int($0) }
        vote = row.num("vote_average") ?? 0
        votes = row.int("vote_count") ?? 0
        popularity = row.num("popularity") ?? 0
        date = row.str("release_date") ?? row.str("first_air_date") ?? ""
        year = date.count >= 4 ? Int(date.prefix(4)) : nil
    }

    var key: String { "\(kind):\(id)" }
}

/// What was read of the watch history for one Home load.
struct BunoHistory {
    var trakt: [(String, String)] = []
    var jfOnly: [(String, String)] = []
    var played: Set<String> = []
    var loved: Set<String> = []
    var avoid: Set<String> = []
    var traktInfo = "not signed in"
    var simklInfo = "not signed in"
    var jellyfinCount = 0
    var nuvioCount = 0
}

/// BunoFlix's recommendation rows, built from TMDB and your watch history on
/// Trakt, Simkl, Jellyfin and Nuvio, ranked by your levers and the learned model.
@MainActor
final class BunoRanker {
    static let shared = BunoRanker()

    static let moods: [(id: String, label: String, spec: [String: [String: String]])] = [
        ("feelgood", "Feel-Good", ["movie": ["with_genres": "35|10751|10749", "vote_average.gte": "6.5"], "tv": ["with_genres": "35|10751", "vote_average.gte": "6.8"]]),
        ("laugh", "Laugh Out Loud", ["movie": ["with_genres": "35", "vote_average.gte": "6.5"], "tv": ["with_genres": "35", "vote_average.gte": "7.0"]]),
        ("romance", "Romance", ["movie": ["with_genres": "10749", "vote_average.gte": "6.5"]]),
        ("family", "Family Night", ["movie": ["with_genres": "10751|16", "vote_average.gte": "6.5"], "tv": ["with_genres": "10751|16", "vote_average.gte": "7.0"]]),
        ("action", "Action Packed", ["movie": ["with_genres": "28", "vote_average.gte": "6.5"], "tv": ["with_genres": "10759", "vote_average.gte": "7.0"]]),
        ("adventure", "Epic Adventure", ["movie": ["with_genres": "12|14", "vote_average.gte": "6.8"], "tv": ["with_genres": "10759|10765", "vote_average.gte": "7.2"]]),
        ("thrill", "Edge Of Your Seat", ["movie": ["with_genres": "53", "vote_average.gte": "6.5"], "tv": ["with_genres": "80|9648", "vote_average.gte": "7.0"]]),
        ("crime", "Crime & Mystery", ["movie": ["with_genres": "80|9648", "vote_average.gte": "6.5"], "tv": ["with_genres": "80|9648", "vote_average.gte": "7.2"]]),
        ("horror", "Scary Night", ["movie": ["with_genres": "27", "vote_average.gte": "6.0"]]),
        ("mind", "Mind-Bending", ["movie": ["with_genres": "878|9648", "vote_average.gte": "7.0"], "tv": ["with_genres": "10765|9648", "vote_average.gte": "7.2"]]),
        ("scifi", "Sci-Fi & Fantasy", ["movie": ["with_genres": "878|14", "vote_average.gte": "6.6"], "tv": ["with_genres": "10765", "vote_average.gte": "7.2"]]),
        ("drama", "Gripping Drama", ["movie": ["with_genres": "18", "vote_average.gte": "7.5"], "tv": ["with_genres": "18", "vote_average.gte": "8.0"]]),
        ("true", "True Stories", ["movie": ["with_genres": "99|36", "vote_average.gte": "7.0"], "tv": ["with_genres": "99", "vote_average.gte": "7.5"]]),
        ("binge", "Binge-Worthy", ["tv": ["vote_average.gte": "8.0", "vote_count.gte": "500"]]),
        ("short", "Short & Sweet", ["movie": ["with_runtime.lte": "100", "vote_average.gte": "6.8"], "tv": ["with_runtime.lte": "30", "vote_average.gte": "7.0"]]),
        ("classic", "Classics", ["movie": ["primary_release_date.lte": "2000-01-01", "vote_average.gte": "7.5", "vote_count.gte": "1000"], "tv": ["first_air_date.lte": "2005-01-01", "vote_average.gte": "7.8", "vote_count.gte": "500"]]),
        ("hindi", "Hindi Night", ["movie": ["with_original_language": "hi", "vote_average.gte": "6.3"], "tv": ["with_original_language": "hi", "vote_average.gte": "6.8"]]),
        ("anime", "Anime Binge", ["tv": ["with_original_language": "ja", "with_genres": "16", "vote_average.gte": "7.2"]]),
    ]

    var mood: String {
        get { UserDefaults.standard.string(forKey: "buno.mood") ?? "feelgood" }
        set { UserDefaults.standard.set(newValue, forKey: "buno.mood"); memo["mood"] = nil }
    }

    private var c: BunoConfig { BunoConfig.shared }
    private var taste: BunoTaste { BunoTaste.shared }
    private var memo: [String: (Date, [BunoCand])] = [:]
    private var hist: (Date, BunoHistory)?
    var jellyfin: BunoJellyfin?
    var lastReport = ""
    private var seeding = false

    private init() {}

    func clearCache() { memo = [:]; hist = nil }

    // MARK: TMDB

    private var tmdbKey: String { c.tmdbKey.bunoTrim }
    private var usesBearer: Bool { tmdbKey.count > 60 && tmdbKey.contains(".") }

    func tmdbRequest(_ path: String, _ query: [String: String] = [:]) -> URLRequest? {
        var q = query
        var headers = ["Accept": "application/json"]
        if usesBearer { headers["Authorization"] = "Bearer \(tmdbKey)" } else { q["api_key"] = tmdbKey }
        guard let url = BunoHTTP.url("https://api.themoviedb.org/3", path, q) else { return nil }
        return BunoHTTP.request(url, headers: headers)
    }

    func tmdb(_ path: String, _ query: [String: String] = [:]) async -> JSONObject? {
        guard let r = tmdbRequest(path, query), let res = await BunoHTTP.send(r), res.status == 200 else { return nil }
        return BunoJSON.object(res.data)
    }

    private func parse(_ data: JSONObject?, kind: String) -> [BunoCand] {
        (data?[arr: "results"] ?? []).compactMap { ($0 as? JSONObject).map { BunoCand(kind: kind, row: $0) } }
            .filter { !$0.id.isEmpty }
    }

    private func disc(_ kind: String, _ q: [String: String]) async -> [BunoCand] {
        parse(await tmdb("/discover/\(kind)", ["include_adult": "false"].merging(q) { $1 }), kind: kind)
    }

    private func discAll(_ jobs: [(String, [String: String])]) async -> [[BunoCand]] {
        let reqs = jobs.compactMap { tmdbRequest("/discover/\($0.0)", ["include_adult": "false"].merging($0.1) { $1 }) }
        let res = await BunoHTTP.all(reqs)
        return zip(jobs, res).map { job, r in parse(r.flatMap { $0.status == 200 ? BunoJSON.object($0.data) : nil }, kind: job.0) }
    }

    private static func ymd(_ d: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    private var today: String { Self.ymd(Date()) }
    private func ago(_ days: Int) -> String { Self.ymd(Date().addingTimeInterval(-Double(days) * 86_400)) }

    // MARK: Rows

    struct Row {
        let id: String
        let title: String
        let items: [BunoCand]
    }

    /// Every enabled row, built in parallel.
    func buildRows() async -> [Row] {
        guard c.hasTmdb else { return [] }
        taste.load()
        taste.maintain()
        Task {
            await seedFromHistory()
            await taste.trainIfDue()
        }
        let moodLabel = Self.moods.first { $0.id == mood }?.label ?? "Feel-Good"
        var plan: [(String, String)] = []
        if c.rowTrending { plan.append(("trending", "Trending in \(c.originCountry == "IN" ? "India" : c.originCountry)")) }
        if c.rowMood { plan.append(("mood", "In the mood: \(moodLabel)")) }
        if c.rowTop10 { plan.append(("top10", "Top 10 in \(c.originCountry == "IN" ? "India" : c.originCountry) today")) }
        if c.rowSimilar { plan.append(("similar", "Similar to what you watched")) }
        if c.rowBecause {
            for k in becauseSeeds() { plan.append(("because:\(k)", "Because you watched \(taste.titles[k] ?? "")")) }
        }
        if c.rowNewHindi { plan.append(("newHindi", "New in \(langName(Self.csvFirst(c.boostLangs) ?? "hi"))")) }
        if c.rowAnimeAiring { plan.append(("animeAiring", "Airing this week")) }
        if c.rowAnimeNew { plan.append(("animeNew", "Trending new anime")) }
        if c.rowAnimeForYou { plan.append(("animeForYou", "Anime for you")) }
        if c.rowGems { plan.append(("gems", "Hidden gems")) }
        if c.rowWatchlist && c.traktSignedIn { plan.append(("watchlist", "Your Trakt watchlist")) }

        _ = await history()
        var results: [String: [BunoCand]] = [:]
        let tasks: [(String, Task<[BunoCand], Never>)] = plan.map { entry in
            let id = entry.0
            return (id, Task { @MainActor in await self.row(id) })
        }
        for (id, task) in tasks {
            results[id] = await task.value
        }
        return plan.compactMap { id, title in
            guard let items = results[id], !items.isEmpty else { return nil }
            return Row(id: id, title: title, items: items)
        }
    }

    private static func csvFirst(_ v: String) -> String? { BunoConfig.csv(v).sorted().first }

    private func becauseSeeds() -> [String] {
        var out: [String] = []
        for k in taste.seedKeys where out.count < 3 {
            guard let name = taste.titles[k], !name.isEmpty, !taste.anime.contains(k), taste.dismissed[k] == nil else { continue }
            out.append(k)
        }
        return out
    }

    func row(_ id: String, force: Bool = false) async -> [BunoCand] {
        let memoKey = id == "mood" ? "mood:\(mood)" : id
        if !force, let hit = memo[memoKey], Date().timeIntervalSince(hit.0) < 3600 { return hit.1 }
        let items: [BunoCand]
        switch id {
        case "trending": items = await trending()
        case "mood": items = await moodPicks(mood)
        case "top10": items = await top10()
        case "similar": items = await similar()
        case "newHindi": items = await newHindi()
        case "animeAiring": items = await animeAiring()
        case "animeNew": items = await animeNew()
        case "animeForYou": items = await animeForYou()
        case "gems": items = await gems()
        case "watchlist": items = await watchlist()
        default:
            if id.hasPrefix("because:") {
                let k = String(id.dropFirst(8))
                items = await because(k, name: taste.titles[k] ?? "")
            } else { items = [] }
        }
        if !items.isEmpty {
            memo[memoKey] = (Date(), items)
            if !["top10", "watchlist"].contains(id) { taste.recordShown(items.map(\.key)) }
        }
        return items.isEmpty ? (memo[memoKey]?.1 ?? []) : items
    }

    private func discover(_ kind: String) async -> [BunoCand] {
        let within = c.trendingWithinYears
        let dateKey = kind == "tv" ? "first_air_date.gte" : "primary_release_date.gte"
        let langs = BunoConfig.csv(c.trendingLangs).sorted().joined(separator: "|")
        let sort = c.trendingSort == 1 ? "vote_average.desc" : c.trendingSort == 2 ? (kind == "tv" ? "first_air_date.desc" : "primary_release_date.desc") : "popularity.desc"
        var q = ["with_origin_country": c.originCountry, "sort_by": sort, "vote_count.gte": "\(c.minVotes)"]
        if !langs.isEmpty { q["with_original_language"] = langs }
        if within > 0 { q[dateKey] = ago(365 * within) }
        if c.trendingSort == 2 { q[kind == "tv" ? "first_air_date.lte" : "primary_release_date.lte"] = today }
        return await disc(kind, q)
    }

    private func trending() async -> [BunoCand] {
        async let m = c.showMovies ? discover("movie") : []
        async let t = c.showShows ? discover("tv") : []
        let (movies, shows) = await (m, t)
        var all: [BunoCand] = []
        for i in 0..<40 {
            if i < movies.count { all.append(movies[i]) }
            if i < shows.count { all.append(shows[i]) }
        }
        let kept = all.filter(passes)
        for x in kept { x.score = score(x) }
        let sorted: [BunoCand] = switch c.trendingSort {
        case 0: kept.sorted { $0.score > $1.score }
        case 1: kept.sorted { $0.vote > $1.vote }
        default: kept.sorted { $0.date > $1.date }
        }
        return finish(sorted)
    }

    private func top10() async -> [BunoCand] {
        async let m = c.showMovies ? discover("movie") : []
        async let t = c.showShows ? discover("tv") : []
        let (movies, shows) = await (m, t)
        return Array((movies + shows).filter(passes).sorted { $0.popularity > $1.popularity }.prefix(10))
    }

    private func moodPicks(_ id: String) async -> [BunoCand] {
        let h = await history()
        guard let spec = Self.moods.first(where: { $0.id == id })?.spec else { return [] }
        let jobs = spec.filter { $0.key == "movie" ? c.showMovies : c.showShows }
            .map { ($0.key, ["sort_by": "popularity.desc", "vote_count.gte": "200"].merging($0.value) { $1 }) }
        var seen = Set<String>()
        var all: [BunoCand] = []
        for list in await discAll(jobs) {
            for x in list where seen.insert(x.key).inserted && !h.played.contains(x.key) && passes(x) {
                x.score = score(x) + log(x.popularity + 1) * 0.15
                all.append(x)
            }
        }
        ml(all)
        return finish(all.sorted { $0.score > $1.score })
    }

    private func newHindi() async -> [BunoCand] {
        let h = await history()
        let langs = BunoConfig.csv(c.boostLangs)
        let lang = langs.isEmpty ? "hi" : langs.sorted().joined(separator: "|")
        var jobs: [(String, [String: String])] = []
        if c.showMovies {
            jobs.append(("movie", ["with_original_language": lang, "sort_by": "popularity.desc", "primary_release_date.gte": ago(150), "primary_release_date.lte": today, "vote_count.gte": "3"]))
        }
        if c.showShows {
            jobs.append(("tv", ["with_original_language": lang, "sort_by": "popularity.desc", "first_air_date.gte": ago(150), "first_air_date.lte": today, "vote_count.gte": "3"]))
        }
        let all = (await discAll(jobs)).flatMap { $0 }.filter { !h.played.contains($0.key) && passes($0) }
        for x in all { x.score = score(x) + log(x.popularity + 1) * 0.1 }
        ml(all)
        return finish(all.sorted { $0.score > $1.score })
    }

    private func gems() async -> [BunoCand] {
        let h = await history()
        let langs = BunoConfig.csv(c.boostLangs).union(["en"]).sorted().joined(separator: "|")
        var jobs: [(String, [String: String])] = []
        for kind in (c.showMovies ? ["movie"] : []) + (c.showShows ? ["tv"] : []) {
            for page in ["1", "2"] {
                jobs.append((kind, ["with_original_language": langs, "sort_by": "vote_average.desc", "vote_average.gte": "7.3", "vote_count.gte": "150", "vote_count.lte": "3000", "page": page]))
            }
        }
        var seen = Set<String>()
        var all: [BunoCand] = []
        for list in await discAll(jobs) {
            for x in list where seen.insert(x.key).inserted && !h.played.contains(x.key) && passes(x) {
                x.score = score(x) + (x.vote - 7) * 0.3
                x.reason = String(format: "Rated %.1f · under the radar", x.vote)
                all.append(x)
            }
        }
        ml(all)
        return finish(all.sorted { $0.score > $1.score })
    }

    private func animeNew() async -> [BunoCand] {
        let h = await history()
        let res = await discAll([
            ("tv", ["with_original_language": "ja", "with_genres": "16", "sort_by": "popularity.desc", "first_air_date.gte": ago(120), "first_air_date.lte": today, "vote_count.gte": "2"]),
            ("tv", ["with_original_language": "ja", "with_genres": "16", "sort_by": "popularity.desc", "air_date.gte": ago(21), "air_date.lte": today, "vote_count.gte": "50"]),
        ])
        var seen = Set<String>()
        var all: [BunoCand] = []
        for (i, list) in res.enumerated() {
            for x in list where seen.insert(x.key).inserted && !h.played.contains(x.key) && taste.dismissed[x.key] == nil && !h.avoid.contains(x.key) {
                x.reason = i == 0 ? "New this season" : "Airing now"
                x.score = log(x.popularity + 1) + score(x) * 0.5
                all.append(x)
            }
        }
        return finish(all.sorted { $0.score > $1.score })
    }

    private func animeAiring() async -> [BunoCand] {
        let h = await history()
        let soon = Date().addingTimeInterval(7 * 86_400)
        let cands = Array(await disc("tv", ["with_original_language": "ja", "with_genres": "16", "sort_by": "popularity.desc", "air_date.gte": today, "air_date.lte": Self.ymd(soon), "vote_count.gte": "5"]).prefix(24))
        let res = await BunoHTTP.all(cands.compactMap { tmdbRequest("/tv/\($0.id)") })
        var out: [BunoCand] = []
        let cal = Calendar.current
        for (x, r) in zip(cands, res) {
            guard let d = BunoJSON.object(r?.data), let next = d[obj: "next_episode_to_air"],
                  let airStr = next.str("air_date"), let air = Self.parseDay(airStr) else { continue }
            guard air <= soon.addingTimeInterval(86_400), taste.dismissed[x.key] == nil, !h.avoid.contains(x.key) else { continue }
            let days = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: air)).day ?? 0
            let ep = next.int("episode_number") ?? 0
            let when = days <= 0 ? "today" : days == 1 ? "tomorrow" : "in \(days) days"
            x.reason = ep > 0 ? "Ep \(ep) · \(when)" : "New episode \(when)"
            x.score = -Double(days) + score(x) * 0.3 + (h.played.contains(x.key) ? 1.5 : 0)
            out.append(x)
        }
        return finish(out.sorted { $0.score > $1.score })
    }

    private static func parseDay(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)
    }

    private func recs(_ kind: String, _ id: String) async -> [BunoCand] {
        let reqs = ["recommendations", "similar"].compactMap { tmdbRequest("/\(kind)/\(id)/\($0)") }
        let res = await BunoHTTP.all(reqs)
        return res.flatMap { r in Array(parse(BunoJSON.object(r?.data), kind: kind).prefix(c.perSeedCap)) }
    }

    private func because(_ key: String, name: String) async -> [BunoCand] {
        let parts = key.split(separator: ":").map(String.init)
        guard parts.count == 2 else { return [] }
        let h = await history()
        var seen = Set<String>()
        var out: [BunoCand] = []
        for x in await recs(parts[0], parts[1]) where seen.insert(x.key).inserted && x.key != key && !h.played.contains(x.key) && passes(x) {
            x.score = 1 - Double(out.count) * 0.015 + score(x)
            x.reason = "Because you watched \(name)"
            out.append(x)
        }
        ml(out)
        return finish(out.sorted { $0.score > $1.score })
    }

    private func animeForYou() async -> [BunoCand] {
        let h = await history()
        let window = Array((h.jfOnly + h.trakt).filter { !h.avoid.contains("\($0.0):\($0.1)") }.prefix(120))
        await loadLangs(window)
        let seeds = Array(window.filter { taste.anime.contains("\($0.0):\($0.1)") }.prefix(8))
        taste.saveMeta()
        var scores: [String: Double] = [:]
        var byKey: [String: BunoCand] = [:]
        for (i, s) in seeds.enumerated() {
            let title = taste.titles["\(s.0):\(s.1)"] ?? ""
            for x in await recs(s.0, s.1) where isAnime(x) && !h.played.contains(x.key) && passes(x) {
                scores[x.key, default: 0] += 1 - Double(i) * 0.08
                if byKey[x.key] == nil {
                    x.reason = title.isEmpty ? nil : "Because you watched \(title)"
                    byKey[x.key] = x
                }
            }
        }
        if byKey.count < c.rowLimit {
            for x in await disc("tv", ["with_original_language": "ja", "with_genres": "16", "sort_by": "vote_average.desc", "vote_count.gte": "300"])
            where byKey[x.key] == nil && !h.played.contains(x.key) && passes(x) {
                x.reason = "Highly rated anime"
                byKey[x.key] = x
                scores[x.key] = 0.3
            }
        }
        let out = Array(byKey.values)
        for x in out { x.score = (scores[x.key] ?? 0) + score(x) * 0.3 }
        return finish(out.sorted { $0.score > $1.score })
    }

    private func isAnime(_ x: BunoCand) -> Bool { x.lang == "ja" && x.genreIds.contains(16) }

    private func watchlist() async -> [BunoCand] {
        await c.traktEnsureFresh()
        var entries: [(String, String, String)] = []
        for kind in ["movies", "shows"] {
            guard let url = URL(string: "https://api.trakt.tv/users/me/watchlist/\(kind)"),
                  let r = await BunoHTTP.send(BunoHTTP.request(url, headers: c.traktHeaders)) else { continue }
            for case let e as JSONObject in BunoJSON.array(r.data) ?? [] {
                let node = e[obj: kind == "movies" ? "movie" : "show"] ?? [:]
                guard let tmdb = node[obj: "ids"]?.str("tmdb") else { continue }
                entries.append((kind == "movies" ? "movie" : "tv", tmdb, e.str("listed_at") ?? ""))
            }
        }
        entries.sort { $0.2 > $1.2 }
        let picked = entries.prefix(c.rowLimit)
        return picked.map { e in
            let x = BunoCand(kind: e.0, row: ["id": e.1])
            x.reason = "On your Trakt watchlist"
            return x
        }
    }

    // MARK: Similar

    private func similar() async -> [BunoCand] {
        let h = await history()
        let recentOrder = Array(h.jfOnly.prefix(15)) + h.trakt
        var seeds = recentOrder.filter { !h.avoid.contains("\($0.0):\($0.1)") }
        if !c.showMovies { seeds.removeAll { $0.0 == "movie" } }
        if !c.showShows { seeds.removeAll { $0.0 == "tv" } }
        if c.seedOrder == 1 { seeds.shuffle() }
        func same(_ a: (String, String), _ b: (String, String)) -> Bool { a.0 == b.0 && a.1 == b.1 }
        let opened: [(String, String)] = taste.recentlyOpened(6).compactMap { k in
            let p = k.split(separator: ":").map(String.init)
            guard p.count == 2, (p[0] == "movie" ? c.showMovies : c.showShows), taste.dismissed[k] == nil else { return nil }
            return (p[0], p[1])
        }
        let loved = Array(seeds.filter { s in h.loved.contains("\(s.0):\(s.1)") && !opened.contains { same($0, s) } }.prefix(4))
        if !opened.isEmpty || !loved.isEmpty {
            seeds = opened + loved + seeds.filter { s in !opened.contains { same($0, s) } && !loved.contains { same($0, s) } }
        }
        let available = seeds.count
        var share = c.hindiShare
        let boost = BunoConfig.csv(c.boostLangs)
        if !boost.isEmpty, c.hindiShare > 0, seeds.count > c.seeds {
            let window = Array(seeds.prefix(c.seeds * 8))
            await loadLangs(window)
            let known = window.filter { taste.langs["\($0.0):\($0.1)"] != nil }
            func isBoost(_ s: (String, String)) -> Bool { boost.contains(taste.langs["\(s.0):\(s.1)"] ?? "") }
            if !known.isEmpty {
                let histShare = Double(known.filter(isBoost).count) / Double(known.count)
                share = max(c.hindiShare, min(0.7, histShare))
            }
            let want = Int((Double(c.seeds) * share).rounded())
            var chosen: [(String, String)] = Array(window.filter(isBoost).prefix(want))
            for s in window where chosen.count < c.seeds && !chosen.contains(where: { same($0, s) }) { chosen.append(s) }
            seeds = window.filter { s in chosen.contains { same($0, s) } }
        }
        seeds = Array(seeds.prefix(c.seeds))
        guard !seeds.isEmpty else {
            lastReport = "Trakt: \(h.traktInfo). Jellyfin history: \(h.jellyfinCount). No seeds, so the row is empty."
            return []
        }
        await loadLangs(seeds + Array(recentOrder.prefix(12)))
        taste.seedKeys = recentOrder.prefix(12).map { "\($0.0):\($0.1)" }
        taste.saveMeta()

        var scores: [String: Double] = [:]
        var agree: [String: Int] = [:]
        var byKey: [String: BunoCand] = [:]
        var bestSeed: [String: (Double, String)] = [:]
        let paths = (c.recSource != 1 ? ["recommendations"] : []) + (c.recSource != 0 ? ["similar"] : [])
        var jobs: [(Int, String)] = []
        var reqs: [URLRequest] = []
        for (i, s) in seeds.enumerated() {
            for p in paths {
                if let r = tmdbRequest("/\(s.0)/\(s.1)/\(p)") { jobs.append((i, s.0)); reqs.append(r) }
            }
        }
        let res = await BunoHTTP.all(reqs)
        for ((i, kind), r) in zip(jobs, res) {
            let weight = min(1, max(0.05, 1 - Double(i) * c.recencyDecay))
            for x in parse(BunoJSON.object(r?.data), kind: kind).prefix(c.perSeedCap) where !h.played.contains(x.key) && passes(x) {
                scores[x.key, default: 0] += weight
                agree[x.key, default: 0] += 1
                byKey[x.key] = x
                if (bestSeed[x.key]?.0 ?? -1) < weight { bestSeed[x.key] = (weight, "\(seeds[i].0):\(seeds[i].1)") }
            }
        }
        if !boost.isEmpty, c.hindiShare > 0 {
            var genreCount: [Int: Int] = [:]
            for x in byKey.values { for g in x.genreIds { genreCount[g, default: 0] += 1 } }
            let top = genreCount.sorted { $0.value > $1.value }.prefix(4).map { "\($0.key)" }
            var jobs: [(String, [String: String])] = []
            for kind in (c.showMovies ? ["movie"] : []) + (c.showShows ? ["tv"] : []) {
                var q = ["sort_by": "popularity.desc", "vote_count.gte": "\(c.minVotes)", "with_original_language": boost.sorted().joined(separator: "|")]
                if !top.isEmpty { q["with_genres"] = top.joined(separator: "|") }
                jobs.append((kind, q))
            }
            for list in await discAll(jobs) {
                for x in list.prefix(c.perSeedCap) where !h.played.contains(x.key) && passes(x) && byKey[x.key] == nil {
                    x.reason = "Popular in \(langName(x.lang))"
                    byKey[x.key] = x
                    scores[x.key] = 0.5
                    agree[x.key] = max(c.minSeedsAgree, 1)
                }
            }
        }
        var creatorAdded = 0
        for (items, why) in await creatorCands(seeds) {
            for x in items.prefix(c.perSeedCap) where !h.played.contains(x.key) && passes(x) && byKey[x.key] == nil {
                x.reason = why
                byKey[x.key] = x
                scores[x.key] = 0.45
                agree[x.key] = max(c.minSeedsAgree, 1)
                creatorAdded += 1
            }
        }
        var strict: [BunoCand] = []
        var loose: [BunoCand] = []
        for (k, x) in byKey {
            if x.reason == nil, let seed = bestSeed[k]?.1, let t = taste.titles[seed], !t.isEmpty { x.reason = "Because you watched \(t)" }
            x.score = (scores[k] ?? 0) + score(x)
            if (agree[k] ?? 0) >= c.minSeedsAgree { strict.append(x) } else { loose.append(x) }
        }
        var out = strict
        if out.count < c.rowLimit { out += loose.sorted { $0.score > $1.score }.prefix(c.rowLimit - out.count) }
        ml(out)
        out.sort { $0.score > $1.score }
        lastReport = "Trakt: \(h.traktInfo). Simkl: \(h.simklInfo). Nuvio: \(h.nuvioCount). Jellyfin history: \(h.jellyfinCount) (\(h.jfOnly.count) not on Trakt). Rated 9+: \(h.loved.count), to avoid: \(h.avoid.count). Seeds: \(seeds.count) of \(available). Candidates: \(out.count) (\(strict.count) agreed, \(creatorAdded) from creators/themes). \(taste.modelSummary)"
        return finish(out, reserve: boost, share: share)
    }

    private func creatorCands(_ seeds: [(String, String)]) async -> [([BunoCand], String)] {
        let reqs = seeds.prefix(12).compactMap { tmdbRequest("/\($0.0)/\($0.1)", ["append_to_response": "credits,keywords"]) }
        var people: [Int: Int] = [:], names: [Int: String] = [:], kws: [Int: Int] = [:], kwNames: [Int: String] = [:]
        for r in await BunoHTTP.all(reqs) {
            guard let d = BunoJSON.object(r?.data) else { continue }
            var ids = Set<Int>()
            func add(_ any: Any) {
                guard let m = any as? JSONObject, let id = m.int("id") else { return }
                ids.insert(id)
                names[id] = m.str("name")
            }
            d[arr: "created_by"].forEach(add)
            let credits = d[obj: "credits"]
            for case let crew as JSONObject in credits?[arr: "crew"] ?? [] where crew.str("job") == "Director" { add(crew) }
            (credits?[arr: "cast"] ?? []).prefix(3).forEach(add)
            for id in ids { people[id, default: 0] += 1 }
            let kwNode = d[obj: "keywords"]
            for case let k as JSONObject in ((kwNode?[arr: "results"]).flatMap { $0.isEmpty ? nil : $0 } ?? kwNode?[arr: "keywords"] ?? []).prefix(12) {
                if let id = k.int("id") { kws[id, default: 0] += 1; kwNames[id] = k.str("name") }
            }
        }
        let topPeople = people.filter { $0.value >= 2 }.sorted { $0.value > $1.value }.prefix(2).map(\.key)
        let topKws = kws.filter { $0.value >= 3 }.sorted { $0.value > $1.value }.prefix(2).map(\.key)
        var jobs: [(String, [String: String])] = []
        var whys: [String] = []
        for kind in (c.showMovies ? ["movie"] : []) + (c.showShows ? ["tv"] : []) {
            for id in topPeople {
                jobs.append((kind, ["with_people": "\(id)", "sort_by": "popularity.desc", "vote_count.gte": "50"]))
                whys.append("More from \(names[id] ?? "")")
            }
            for id in topKws {
                jobs.append((kind, ["with_keywords": "\(id)", "sort_by": "popularity.desc", "vote_count.gte": "100"]))
                whys.append("Themes you like: \(kwNames[id] ?? "")")
            }
        }
        return Array(zip(await discAll(jobs), whys))
    }

    // MARK: History

    func history(force: Bool = false) async -> BunoHistory {
        if !force, let hist, Date().timeIntervalSince(hist.0) < 600 { return hist.1 }
        let h = await loadHistory()
        hist = (Date(), h)
        return h
    }

    private func loadHistory() async -> BunoHistory {
        var h = BunoHistory()
        var dated: [(String, String, String)] = []
        if c.traktSignedIn {
            await c.traktEnsureFresh()
            var count = 0
            for kind in ["movies", "shows"] {
                guard let url = URL(string: "https://api.trakt.tv/users/me/watched/\(kind)"),
                      let r = await BunoHTTP.send(BunoHTTP.request(url, headers: c.traktHeaders)), r.status == 200 else {
                    h.traktInfo = "FAILED"
                    continue
                }
                for case let e as JSONObject in BunoJSON.array(r.data) ?? [] {
                    guard let tmdb = (e[obj: kind == "movies" ? "movie" : "show"])?[obj: "ids"]?.str("tmdb") else { continue }
                    let k = kind == "movies" ? "movie" : "tv"
                    if h.played.insert("\(k):\(tmdb)").inserted { dated.append((k, tmdb, e.str("last_watched_at") ?? "")) }
                    count += 1
                }
            }
            if h.traktInfo != "FAILED" { h.traktInfo = "\(count) watched titles read" }
            for kind in ["movies", "shows"] {
                guard let url = URL(string: "https://api.trakt.tv/users/me/ratings/\(kind)"),
                      let r = await BunoHTTP.send(BunoHTTP.request(url, headers: c.traktHeaders)) else { continue }
                for case let e as JSONObject in BunoJSON.array(r.data) ?? [] {
                    guard let tmdb = (e[obj: kind == "movies" ? "movie" : "show"])?[obj: "ids"]?.str("tmdb") else { continue }
                    let k = "\(kind == "movies" ? "movie" : "tv"):\(tmdb)"
                    let rating = e.int("rating") ?? 0
                    if rating >= 9 { h.loved.insert(k) } else if rating > 0 && rating <= 4 { h.avoid.insert(k) }
                }
            }
            if let url = BunoHTTP.url("https://api.trakt.tv", "/users/hidden/dropped", ["type": "show", "limit": "100"]),
               let r = await BunoHTTP.send(BunoHTTP.request(url, headers: c.traktHeaders)) {
                for case let e as JSONObject in BunoJSON.array(r.data) ?? [] {
                    if let tmdb = e[obj: "show"]?[obj: "ids"]?.str("tmdb") { h.avoid.insert("tv:\(tmdb)") }
                }
            }
        }
        if c.simklSignedIn {
            let (watched, dropped) = await simklHistory()
            h.simklInfo = "\(watched.count) anime read"
            for w in watched where h.played.insert("\(w.0):\(w.1)").inserted { dated.append(w) }
            h.avoid.formUnion(dropped)
        }
        for (key, time, dropped) in await nuvioHistory() {
            h.nuvioCount += 1
            if dropped { h.avoid.insert(key) }
            let parts = key.split(separator: ":").map(String.init)
            if h.played.insert(key).inserted, !dropped { dated.append((parts[0], parts[1], time)) }
        }
        dated.sort { $0.2 > $1.2 }
        h.trakt = dated.map { ($0.0, $0.1) }
        if c.useJellyfinHistory, let jf = jellyfin {
            let played = await jf.playedTMDB(limit: 60)
            h.jellyfinCount = played.count
            for p in played where h.played.insert("\(p.0):\(p.1)").inserted { h.jfOnly.append(p) }
        }
        return h
    }

    /// What Nuvio mode and the Nuvio account played, as TMDB keys.
    private func nuvioHistory() async -> [(key: String, time: String, dropped: Bool)] {
        let watched = NuvioStore.shared.history.prefix(400)
        guard !watched.isEmpty else { return [] }
        let unknown = watched.map(\.contentID).filter { AddonTitles.isIMDb($0) && taste.xmap["imdb:\($0)"] == nil }.prefix(80)
        let found = await BunoHTTP.all(unknown.compactMap { tmdbRequest("/find/\($0)", ["external_source": "imdb_id"]) })
        for (id, response) in zip(unknown, found) {
            guard response?.status == 200, let d = BunoJSON.object(response?.data) else { continue }
            func first(_ list: String) -> String? { d[arr: list].lazy.compactMap { ($0 as? JSONObject)?.str("id") }.first }
            taste.xmap["imdb:\(id)"] = first("movie_results").map { "movie:\($0)" } ?? first("tv_results").map { "tv:\($0)" } ?? ""
        }
        if !unknown.isEmpty { taste.saveMeta() }
        return watched.compactMap { item in
            let key: String? = if item.contentID.hasPrefix("tmdb:") {
                Int(item.contentID.dropFirst(5)).map { "\(item.isMovie ? "movie" : "tv"):\($0)" }
            } else { taste.xmap["imdb:\(item.contentID)"] }
            guard let key, key.split(separator: ":").count == 2 else { return nil }
            return (key, item.last.formatted(.iso8601), item.isDropped())
        }
    }

    private func simklHistory() async -> ([(String, String, String)], Set<String>) {
        await c.simklEnsureFresh()
        guard let url = BunoHTTP.url("https://api.simkl.com", "/sync/all-items/anime", ["extended": "full"].merging(c.simklQuery) { $1 }),
              let r = await BunoHTTP.send(BunoHTTP.request(url, headers: c.simklHeaders, timeout: 30)), r.status == 200 else { return ([], []) }
        var wanted: [(JSONObject, String, Bool)] = []
        for case let m as JSONObject in BunoJSON.object(r.data)?[arr: "anime"] ?? [] {
            guard let node = m[obj: "show"] ?? m[obj: "anime"] ?? m[obj: "movie"] else { continue }
            let status = m.str("status") ?? ""
            guard ["dropped", "completed", "watching"].contains(status) else { continue }
            wanted.append((node, m.str("last_watched_at") ?? m.str("last_watched") ?? "", status == "dropped"))
        }
        func sid(_ node: JSONObject) -> String {
            let ids = node[obj: "ids"] ?? [:]
            return "simkl:" + (ids.str("simkl") ?? ids.str("simkl_id") ?? node.str("title") ?? "")
        }
        var lookups = 0
        for w in wanted where taste.xmap[sid(w.0)] == nil && lookups < 80 {
            lookups += 1
            taste.xmap[sid(w.0)] = await simklToTMDB(w.0) ?? ""
        }
        taste.saveMeta()
        var out: [(String, String, String)] = []
        var dropped = Set<String>()
        for w in wanted {
            guard let k = taste.xmap[sid(w.0)], !k.isEmpty else { continue }
            if w.2 { dropped.insert(k) } else {
                let p = k.split(separator: ":").map(String.init)
                if p.count == 2 { out.append((p[0], p[1], w.1)) }
            }
        }
        return (out.sorted { $0.2 > $1.2 }, dropped)
    }

    private func simklToTMDB(_ node: JSONObject) async -> String? {
        let ids = node[obj: "ids"] ?? [:]
        let movie = (node.str("anime_type") ?? "").lowercased() == "movie"
        if let imdb = ids.str("imdb"), imdb.hasPrefix("tt"),
           let d = await tmdb("/find/\(imdb)", ["external_source": "imdb_id"]) {
            let tv = d[arr: "tv_results"].compactMap { ($0 as? JSONObject)?.str("id") }
            let mv = d[arr: "movie_results"].compactMap { ($0 as? JSONObject)?.str("id") }
            if movie, let m = mv.first { return "movie:\(m)" }
            if let t = tv.first { return "tv:\(t)" }
            if let m = mv.first { return "movie:\(m)" }
        }
        if let t = ids.str("tmdb"), Int(t) != nil { return "\(movie ? "movie" : "tv"):\(t)" }
        guard let title = node.str("title") else { return nil }
        let kind = movie ? "movie" : "tv"
        var q = ["query": title]
        if let y = node.str("year") { q[movie ? "primary_release_year" : "first_air_date_year"] = y }
        let res = (await tmdb("/search/\(kind)", q))?[arr: "results"].compactMap { $0 as? JSONObject } ?? []
        if let ja = res.first(where: { $0.str("original_language") == "ja" }), let id = ja.str("id") { return "\(kind):\(id)" }
        return res.first?.str("id").map { "\(kind):\($0)" }
    }

    private func loadLangs(_ items: [(String, String)]) async {
        let todo = items.filter { taste.langs["\($0.0):\($0.1)"] == nil || taste.titles["\($0.0):\($0.1)"] == nil }
        guard !todo.isEmpty else { return }
        let res = await BunoHTTP.all(todo.compactMap { tmdbRequest("/\($0.0)/\($0.1)") })
        for (s, r) in zip(todo, res) {
            guard let d = BunoJSON.object(r?.data) else { continue }
            let key = "\(s.0):\(s.1)"
            let lang = (d.str("original_language") ?? "?").lowercased()
            taste.langs[key] = lang
            taste.titles[key] = d.str("title") ?? d.str("name") ?? ""
            let gids = d[arr: "genres"].compactMap { ($0 as? JSONObject)?.int("id") }
            if lang == "ja" && gids.contains(16) { taste.anime.insert(key) }
        }
        taste.saveMeta()
    }

    private func seedFromHistory() async {
        guard !seeding, c.hasTmdb else { return }
        seeding = true
        defer { seeding = false }
        let h = await history()
        var todo: [(String, Bool)] = []
        for k in h.loved where !taste.isLearned("i+\(k)") { todo.append((k, true)) }
        for k in h.avoid where !taste.isLearned("i-\(k)") { todo.append((k, false)) }
        for s in h.trakt {
            let k = "\(s.0):\(s.1)"
            if !taste.isLearned("i+\(k)") && !h.avoid.contains(k) && !todo.contains(where: { $0.0 == k }) { todo.append((k, true)) }
        }
        let batch = Array(todo.prefix(40))
        let res = await BunoHTTP.all(batch.compactMap { e -> URLRequest? in
            let p = e.0.split(separator: ":").map(String.init)
            return p.count == 2 ? tmdbRequest("/\(p[0])/\(p[1])") : nil
        })
        for (e, r) in zip(batch, res) {
            guard let m = BunoJSON.object(r?.data) else { continue }
            let kind = String(e.0.split(separator: ":").first ?? "")
            let x = BunoCand(kind: kind, row: m.merging(["genre_ids": m[arr: "genres"].compactMap { ($0 as? JSONObject)?.int("id") }]) { $1 })
            taste.seedLearn(e.0, tokens: tokens(x), positive: e.1)
        }
    }

    // MARK: Scoring

    private func passes(_ x: BunoCand) -> Bool {
        if taste.dismissed[x.key] != nil { return false }
        if hist?.1.avoid.contains(x.key) == true { return false }
        if BunoConfig.csv(c.excludeLangs).contains(x.lang) { return false }
        let ex = BunoGenres.ids(c.excludeGenres)
        if x.genreIds.contains(where: ex.contains) { return false }
        if c.minRating > 0 && x.votes >= 10 && x.vote < c.minRating { return false }
        if c.oldestYear > 1950, let y = x.year, y < c.oldestYear { return false }
        return true
    }

    func tokens(_ x: BunoCand) -> [String] {
        let pop = x.popularity <= 0 ? 0 : Int(log(x.popularity + 1))
        var t = ["l:\(x.lang)", "k:\(x.kind)"]
        t += x.genreIds.map { "g:\($0)" }
        t += x.genreIds.map { "lg:\(x.lang):\($0)" }
        if let y = x.year { t.append("d:\((y / 10) * 10)") }
        t.append("v:\(Int(x.vote))")
        t.append("p:\(pop)")
        return t
    }

    private func score(_ x: BunoCand) -> Double {
        tasteScore(x) + taste.ignoredPenalty(x.key) + taste.modelBoost(tokens(x))
    }

    private func tasteScore(_ x: BunoCand) -> Double {
        var t = 0.0
        if BunoConfig.csv(c.boostLangs).contains(x.lang) { t += c.hindiBoost }
        let bg = BunoGenres.ids(c.boostGenres)
        if !bg.isEmpty { t += c.genreBoost * Double(x.genreIds.filter(bg.contains).count) }
        t += (x.vote / 10) * c.ratingWeight
        let pop = min(1.5, max(0, x.popularity <= 0 ? 0 : log(x.popularity + 1) / 6))
        t += c.popularityWeight * (pop - 0.5)
        return t
    }

    private func finish(_ xs: [BunoCand], reserve: Set<String> = [], share: Double = 0) -> [BunoCand] {
        var items = Array(xs.prefix(c.rowLimit))
        if !reserve.isEmpty && share > 0 {
            let want = Int((Double(c.rowLimit) * share).rounded())
            var chosen = Array(xs.filter { reserve.contains($0.lang) }.prefix(want))
            var keys = Set(chosen.map(\.key))
            for x in xs where chosen.count < c.rowLimit && keys.insert(x.key).inserted { chosen.append(x) }
            items = chosen.sorted { $0.score > $1.score }
        }
        if c.shuffle { items.shuffle() }
        for x in items { taste.observe(x.key, tokens(x)) }
        return items
    }

    /// Lets the model trained on this device weigh in.
    private func ml(_ xs: [BunoCand]) {
        for x in xs { if let p = taste.chance(tokens(x)) { x.score += (p - 0.5) * 0.9 } }
    }

    /// An addon's row with what you'd like most moved up. Its own order
    /// still counts, and titles marked "Not interested" are left out.
    func ranked(_ titles: [CatalogTitle]) -> [CatalogTitle] {
        taste.load()
        func key(_ t: CatalogTitle) -> String? { t.tmdbID.map { "\(t.kind == .series ? "tv" : "movie"):\($0)" } ?? taste.xmap["imdb:\(t.id)"] }
        return titles.enumerated().compactMap { index, title -> (Double, CatalogTitle)? in
            if let key = key(title), taste.dismissed[key] != nil { return nil }
            var tokens = ["k:\(title.kind == .series ? "tv" : "movie")"]
            tokens += BunoGenres.ids((title.genres ?? []).joined(separator: ",")).sorted().map { "g:\($0)" }
            if let year = title.year { tokens.append("d:\((year / 10) * 10)") }
            if let rating = title.imdbRating { tokens.append("v:\(Int(rating))") }
            let liking = taste.modelBoost(tokens) + ((taste.chance(tokens) ?? 0.5) - 0.5) * 0.9
            return (liking - Double(index) * 0.03, title)
        }.sorted { $0.0 > $1.0 }.map(\.1)
    }

    func langName(_ code: String) -> String {
        ["hi": "Hindi", "ta": "Tamil", "te": "Telugu", "ml": "Malayalam", "kn": "Kannada", "bn": "Bengali",
         "mr": "Marathi", "pa": "Punjabi", "ko": "Korean", "ja": "Japanese"][code] ?? "your languages"
    }

    /// Adds a title to the Trakt watchlist.
    func traktWatchlistAdd(kind: String, tmdb: Int) async -> Bool {
        guard c.traktSignedIn, let url = URL(string: "https://api.trakt.tv/sync/watchlist") else { return false }
        await c.traktEnsureFresh()
        let body: JSONObject = [(kind == "tv" ? "shows" : "movies"): [["ids": ["tmdb": tmdb]]]]
        let r = await BunoHTTP.send(BunoHTTP.request(url, method: "POST", headers: c.traktHeaders, json: body))
        memo["watchlist"] = nil
        return (r?.status ?? 500) < 300
    }
}
