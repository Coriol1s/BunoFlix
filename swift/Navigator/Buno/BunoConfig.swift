import Foundation
import Observation

/// BunoFlix's own settings: API keys and sign-ins, and the levers for the
/// recommendation rows. They are kept on this device and copied to your
/// Jellyfin profile (the same place the Flutter BunoFlix keeps them), so
/// this app picks up everything you already set there when you sign in.
@MainActor
@Observable
final class BunoConfig {
    static let shared = BunoConfig()

    // Secrets
    var tmdbKey = ""
    var subdlKey = ""
    /// Google Gemini, for finding scenes with Ask Buno.
    var geminiKey = ""
    var traktClientId = ""
    var traktClientSecret = ""
    var traktAccess = ""
    var traktRefresh = ""
    var traktExpiresAt = 0
    var traktUser = ""
    var simklClientId = ""
    var simklAccess = ""
    var simklRefresh = ""
    var simklExpiresAt = 0
    var mlUrl = ""
    var mlToken = ""
    var seerrUrl = ""
    var seerrApiKey = ""
    var seerrUserId = ""
    var jellyfinVpn = ""
    var jellyfinFunnel = ""
    var seerrFunnel = ""
    var radarrUrl = ""
    var radarrFunnel = ""
    var radarrKey = ""
    var sonarrUrl = ""
    var sonarrFunnel = ""
    var sonarrKey = ""
    var dispatcharrUrl = ""
    var dispatcharrKey = ""
    var qbitUrl = ""
    var qbitFunnel = ""
    var qbitUser = ""
    /// The Web UI password, or an API key when there is no user name.
    var qbitPassword = ""
    /// The private GitHub repository the taste log syncs through, and a token
    /// for it. Both stay on this device.
    var tasteRepo = ""
    var tasteToken = ""
    // Local-only auto sign-in credentials (never included in toSyncJSON()).
    var autoUser = ""
    var autoPass = ""

    // Tuning
    var hindiBoost = 0.5
    var hindiShare = 0.3
    var ratingWeight = 1.0
    var recencyDecay = 0.05
    var seeds = 12
    var minVotes = 20
    var originCountry = "IN"
    var showMovies = true
    var showShows = true
    var rowTrending = true
    var rowSimilar = true
    var rowBecause = true
    var rowMood = true
    var rowTop10 = true
    var rowNewHindi = true
    var rowGems = true
    var rowAnimeNew = true
    var rowAnimeAiring = true
    var rowAnimeForYou = true
    var rowWatchlist = true
    var useJellyfinHistory = true
    var boostLangs = "hi"
    var excludeLangs = ""
    var trendingLangs = ""
    var boostGenres = ""
    var excludeGenres = ""
    var genreBoost = 0.4
    var popularityWeight = 0.0
    var minRating = 0.0
    var oldestYear = 1950
    var rowLimit = 30
    var minSeedsAgree = 1
    var perSeedCap = 20
    var recSource = 0
    var seedOrder = 0
    var trendingSort = 0
    var trendingWithinYears = 0
    var shuffle = false

    var cfgStamp = 0
    var syncSecrets = true
    var lastSync = ""

    private static let secretKeys = [
        "tmdbKey", "subdlKey", "geminiKey", "traktClientId", "traktClientSecret", "traktAccess", "traktRefresh",
        "simklClientId", "simklAccess", "simklRefresh", "mlToken", "seerrApiKey", "radarrKey", "sonarrKey",
        "qbitPassword", "dispatcharrKey",
    ]

    private init() { load() }

    var hasTmdb: Bool { !tmdbKey.bunoTrim.isEmpty }
    var traktSignedIn: Bool { !traktAccess.isEmpty && !traktClientId.bunoTrim.isEmpty }
    var simklSignedIn: Bool { !simklAccess.isEmpty && !simklClientId.bunoTrim.isEmpty }

    static func csv(_ v: String) -> Set<String> {
        Set(v.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty })
    }

    static func trimURL(_ u: String) -> String {
        u.bunoTrim.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
    }

    private static func urls(_ raw: [String]) -> [String] { raw.map(trimURL).filter { !$0.isEmpty } }
    var seerrCandidates: [String] { Self.urls([seerrUrl, seerrFunnel]) }
    var jellyfinCandidates: [String] { Self.urls([jellyfinVpn, jellyfinFunnel]) }
    var radarrCandidates: [String] { Self.urls([radarrUrl, radarrFunnel]) }
    var sonarrCandidates: [String] { Self.urls([sonarrUrl, sonarrFunnel]) }
    var qbitCandidates: [String] { Self.urls([qbitUrl, qbitFunnel]) }
    var qbitFingerprint: String { [qbitUrl, qbitFunnel, qbitUser, qbitPassword].joined(separator: "|") }
    var radarrDirect: Bool { !radarrKey.bunoTrim.isEmpty && !radarrCandidates.isEmpty }
    var sonarrDirect: Bool { !sonarrKey.bunoTrim.isEmpty && !sonarrCandidates.isEmpty }

    // MARK: Sync shape (the same keys the Flutter app writes)

    func toSyncJSON() -> JSONObject {
        var j: JSONObject = [
            "v": 1, "stamp": cfgStamp,
            "seerrUrl": seerrUrl, "seerrUserId": seerrUserId, "jellyfinVpn": jellyfinVpn,
            "jellyfinFunnel": jellyfinFunnel, "seerrFunnel": seerrFunnel, "radarrUrl": radarrUrl,
            "radarrFunnel": radarrFunnel, "sonarrUrl": sonarrUrl, "sonarrFunnel": sonarrFunnel,
            "dispatcharrUrl": dispatcharrUrl,
            "qbitUrl": qbitUrl, "qbitFunnel": qbitFunnel, "qbitUser": qbitUser,
            "mlUrl": mlUrl, "traktUser": traktUser,
            "hindiBoost": hindiBoost, "hindiShare": hindiShare, "ratingWeight": ratingWeight,
            "recencyDecay": recencyDecay, "seeds": seeds, "minVotes": minVotes, "originCountry": originCountry,
            "showMovies": showMovies, "showShows": showShows, "rowTrending": rowTrending, "rowSimilar": rowSimilar,
            "rowBecause": rowBecause, "rowMood": rowMood, "rowTop10": rowTop10, "rowNewHindi": rowNewHindi,
            "rowGems": rowGems, "rowAnimeNew": rowAnimeNew, "rowAnimeAiring": rowAnimeAiring,
            "rowAnimeForYou": rowAnimeForYou, "rowWatchlist": rowWatchlist, "useJellyfinHistory": useJellyfinHistory,
            "boostLangs": boostLangs, "excludeLangs": excludeLangs, "trendingLangs": trendingLangs,
            "boostGenres": boostGenres, "excludeGenres": excludeGenres, "genreBoost": genreBoost,
            "popularityWeight": popularityWeight, "minRating": minRating, "oldestYear": oldestYear,
            "rowLimit": rowLimit, "minSeedsAgree": minSeedsAgree, "perSeedCap": perSeedCap, "recSource": recSource,
            "seedOrder": seedOrder, "trendingSort": trendingSort, "trendingWithinYears": trendingWithinYears,
            "shuffle": shuffle,
        ]
        if syncSecrets {
            j["tmdbKey"] = tmdbKey; j["subdlKey"] = subdlKey; j["geminiKey"] = geminiKey
            j["traktClientId"] = traktClientId; j["traktClientSecret"] = traktClientSecret
            j["traktAccess"] = traktAccess; j["traktRefresh"] = traktRefresh; j["traktExpiresAt"] = traktExpiresAt
            j["simklClientId"] = simklClientId; j["simklAccess"] = simklAccess
            j["simklRefresh"] = simklRefresh; j["simklExpiresAt"] = simklExpiresAt
            j["mlToken"] = mlToken; j["seerrApiKey"] = seerrApiKey; j["radarrKey"] = radarrKey; j["sonarrKey"] = sonarrKey
            j["qbitPassword"] = qbitPassword
            j["dispatcharrKey"] = dispatcharrKey
        }
        return j
    }

    /// Everything the Home rows are made from, to tell whether they need making again.
    var rowsFingerprint: String {
        let servers: Set<String> = ["stamp", "seerrUrl", "seerrUserId", "seerrFunnel", "jellyfinVpn", "jellyfinFunnel", "radarrUrl", "radarrFunnel",
                                    "sonarrUrl", "sonarrFunnel", "seerrApiKey", "radarrKey", "sonarrKey", "subdlKey", "geminiKey",
                                    "qbitUrl", "qbitFunnel", "qbitUser", "qbitPassword", "dispatcharrUrl", "dispatcharrKey", "traktExpiresAt", "simklExpiresAt", "traktAccess", "traktRefresh", "simklAccess", "simklRefresh"]
        let parts = toSyncJSON().filter { !servers.contains($0.key) }.map { "\($0.key)=\($0.value)" }.sorted()
        return (parts + [tmdbKey, mlToken, "\(traktSignedIn)", "\(simklSignedIn)"]).joined(separator: "|")
    }

    var seerrFingerprint: String { [seerrUrl, seerrFunnel, seerrApiKey].joined(separator: "|") }

    func apply(_ j: JSONObject) {
        func s(_ k: String, _ d: String) -> String { j[k] as? String ?? d }
        func d(_ k: String, _ v: Double) -> Double { BunoJSON.double(j[k]) ?? v }
        func i(_ k: String, _ v: Int) -> Int { BunoJSON.int(j[k]) ?? v }
        func b(_ k: String, _ v: Bool) -> Bool { j[k] as? Bool ?? v }
        seerrUrl = s("seerrUrl", seerrUrl); seerrUserId = s("seerrUserId", seerrUserId)
        jellyfinVpn = s("jellyfinVpn", jellyfinVpn); jellyfinFunnel = s("jellyfinFunnel", jellyfinFunnel)
        seerrFunnel = s("seerrFunnel", seerrFunnel); radarrUrl = s("radarrUrl", radarrUrl)
        radarrFunnel = s("radarrFunnel", radarrFunnel); sonarrUrl = s("sonarrUrl", sonarrUrl)
        sonarrFunnel = s("sonarrFunnel", sonarrFunnel); mlUrl = s("mlUrl", mlUrl); traktUser = s("traktUser", traktUser)
        dispatcharrUrl = s("dispatcharrUrl", dispatcharrUrl)
        qbitUrl = s("qbitUrl", qbitUrl); qbitFunnel = s("qbitFunnel", qbitFunnel); qbitUser = s("qbitUser", qbitUser)
        hindiBoost = d("hindiBoost", hindiBoost); hindiShare = d("hindiShare", hindiShare)
        ratingWeight = d("ratingWeight", ratingWeight); recencyDecay = d("recencyDecay", recencyDecay)
        seeds = i("seeds", seeds); minVotes = i("minVotes", minVotes); originCountry = s("originCountry", originCountry)
        showMovies = b("showMovies", showMovies); showShows = b("showShows", showShows)
        rowTrending = b("rowTrending", rowTrending); rowSimilar = b("rowSimilar", rowSimilar)
        rowBecause = b("rowBecause", rowBecause); rowMood = b("rowMood", rowMood); rowTop10 = b("rowTop10", rowTop10)
        rowNewHindi = b("rowNewHindi", rowNewHindi); rowGems = b("rowGems", rowGems)
        rowAnimeNew = b("rowAnimeNew", rowAnimeNew); rowAnimeAiring = b("rowAnimeAiring", rowAnimeAiring)
        rowAnimeForYou = b("rowAnimeForYou", rowAnimeForYou); rowWatchlist = b("rowWatchlist", rowWatchlist)
        useJellyfinHistory = b("useJellyfinHistory", useJellyfinHistory)
        boostLangs = s("boostLangs", boostLangs); excludeLangs = s("excludeLangs", excludeLangs)
        trendingLangs = s("trendingLangs", trendingLangs); boostGenres = s("boostGenres", boostGenres)
        excludeGenres = s("excludeGenres", excludeGenres); genreBoost = d("genreBoost", genreBoost)
        popularityWeight = d("popularityWeight", popularityWeight); minRating = d("minRating", minRating)
        oldestYear = i("oldestYear", oldestYear); rowLimit = i("rowLimit", rowLimit)
        minSeedsAgree = i("minSeedsAgree", minSeedsAgree); perSeedCap = i("perSeedCap", perSeedCap)
        recSource = i("recSource", recSource); seedOrder = i("seedOrder", seedOrder)
        trendingSort = i("trendingSort", trendingSort); trendingWithinYears = i("trendingWithinYears", trendingWithinYears)
        shuffle = b("shuffle", shuffle)
        if syncSecrets {
            tmdbKey = s("tmdbKey", tmdbKey); subdlKey = s("subdlKey", subdlKey)
            geminiKey = s("geminiKey", geminiKey)
            traktClientId = s("traktClientId", traktClientId); traktClientSecret = s("traktClientSecret", traktClientSecret)
            traktAccess = s("traktAccess", traktAccess); traktRefresh = s("traktRefresh", traktRefresh)
            traktExpiresAt = i("traktExpiresAt", traktExpiresAt)
            simklClientId = s("simklClientId", simklClientId); simklAccess = s("simklAccess", simklAccess)
            simklRefresh = s("simklRefresh", simklRefresh); simklExpiresAt = i("simklExpiresAt", simklExpiresAt)
            mlToken = s("mlToken", mlToken); seerrApiKey = s("seerrApiKey", seerrApiKey)
            radarrKey = s("radarrKey", radarrKey); sonarrKey = s("sonarrKey", sonarrKey)
            qbitPassword = s("qbitPassword", qbitPassword)
            dispatcharrKey = s("dispatcharrKey", dispatcharrKey)
        }
    }

    // MARK: Local storage

    private func load() {
        let d = UserDefaults.standard
        if let raw = d.string(forKey: "buno.config"), let j = BunoJSON.object(Data(raw.utf8)) {
            let keep = syncSecrets
            syncSecrets = false
            apply(j)
            syncSecrets = keep
        }
        cfgStamp = d.integer(forKey: "buno.cfgStamp")
        syncSecrets = d.object(forKey: "buno.syncSecrets") as? Bool ?? true
        let sec = Dictionary(uniqueKeysWithValues: Self.secretKeys.map { ($0, BunoKeychain.read($0)) })
        tmdbKey = sec["tmdbKey"] ?? ""; subdlKey = sec["subdlKey"] ?? ""; geminiKey = sec["geminiKey"] ?? ""
        traktClientId = sec["traktClientId"] ?? ""; traktClientSecret = sec["traktClientSecret"] ?? ""
        traktAccess = sec["traktAccess"] ?? ""; traktRefresh = sec["traktRefresh"] ?? ""
        simklClientId = sec["simklClientId"] ?? ""; simklAccess = sec["simklAccess"] ?? ""
        simklRefresh = sec["simklRefresh"] ?? ""; mlToken = sec["mlToken"] ?? ""
        seerrApiKey = sec["seerrApiKey"] ?? ""; radarrKey = sec["radarrKey"] ?? ""; sonarrKey = sec["sonarrKey"] ?? ""
        qbitPassword = sec["qbitPassword"] ?? ""
        dispatcharrKey = sec["dispatcharrKey"] ?? ""
        tasteRepo = d.string(forKey: "buno.tasteRepo") ?? ""
        tasteToken = BunoKeychain.read("tasteToken")
        autoUser = BunoKeychain.read("autoUser")
        autoPass = BunoKeychain.read("autoPass")
        traktExpiresAt = d.integer(forKey: "buno.traktExpiresAt")
        simklExpiresAt = d.integer(forKey: "buno.simklExpiresAt")
    }

    /// Saves here; a change the user made also goes to the Jellyfin profile.
    func save(fromSync: Bool = false) {
        let d = UserDefaults.standard
        let keep = syncSecrets
        syncSecrets = false
        d.set(BunoJSON.encode(toSyncJSON()), forKey: "buno.config")
        syncSecrets = keep
        let values: [String: String] = [
            "tmdbKey": tmdbKey, "subdlKey": subdlKey, "geminiKey": geminiKey, "traktClientId": traktClientId,
            "traktClientSecret": traktClientSecret, "traktAccess": traktAccess, "traktRefresh": traktRefresh,
            "simklClientId": simklClientId, "simklAccess": simklAccess, "simklRefresh": simklRefresh,
            "mlToken": mlToken, "seerrApiKey": seerrApiKey, "radarrKey": radarrKey, "sonarrKey": sonarrKey,
            "qbitPassword": qbitPassword, "dispatcharrKey": dispatcharrKey, "autoUser": autoUser, "autoPass": autoPass,
            "tasteToken": tasteToken,
        ]
        for (k, v) in values { BunoKeychain.write(k, v.bunoTrim) }
        d.set(tasteRepo, forKey: "buno.tasteRepo")
        d.set(traktExpiresAt, forKey: "buno.traktExpiresAt")
        d.set(simklExpiresAt, forKey: "buno.simklExpiresAt")
        d.set(syncSecrets, forKey: "buno.syncSecrets")
        if !fromSync { cfgStamp = Int(Date().timeIntervalSince1970 * 1000) }
        d.set(cfgStamp, forKey: "buno.cfgStamp")
        if !fromSync { schedulePush() }
    }

    // MARK: Profile sync

    @ObservationIgnored private var pushTask: Task<Void, Never>?
    @ObservationIgnored var jellyfin: BunoJellyfin?

    private func schedulePush() {
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            await self?.push()
        }
    }

    /// Reads the copy on the Jellyfin profile; the newer copy wins.
    @discardableResult
    func pull() async -> String {
        guard let jf = jellyfin else { return "Not signed in." }
        let raw = await jf.customPref("bunoflix-config", key: "config")
        guard let raw, let remote = BunoJSON.object(Data(raw.utf8)) else {
            if hasTmdb || !jellyfinFunnel.isEmpty {
                await push()
                lastSync = "Settings saved to your profile."
            } else {
                lastSync = "Nothing saved on your profile yet."
            }
            return lastSync
        }
        let stamp = BunoJSON.int(remote["stamp"]) ?? 0
        if stamp > cfgStamp {
            apply(remote)
            cfgStamp = stamp
            save(fromSync: true)
            lastSync = "Settings taken from your profile."
        } else if stamp < cfgStamp {
            await push()
            lastSync = "Settings saved to your profile."
        } else {
            lastSync = "Settings match your profile."
        }
        return lastSync
    }

    func push() async {
        guard let jf = jellyfin else { return }
        if let raw = await jf.customPref("bunoflix-config", key: "config"),
           let remote = BunoJSON.object(Data(raw.utf8)),
           (BunoJSON.int(remote["stamp"]) ?? 0) > cfgStamp {
            apply(remote)
            cfgStamp = BunoJSON.int(remote["stamp"]) ?? cfgStamp
            save(fromSync: true)
            return
        }
        await jf.saveCustomPref("bunoflix-config", key: "config", value: BunoJSON.encode(toSyncJSON()))
    }

    // MARK: Trakt

    var traktHeaders: [String: String] {
        var h = ["trakt-api-version": "2", "trakt-api-key": traktClientId.bunoTrim, "Content-Type": "application/json"]
        if !traktAccess.isEmpty { h["Authorization"] = "Bearer \(traktAccess)" }
        return h
    }

    func traktEnsureFresh() async {
        guard traktSignedIn, !traktRefresh.isEmpty else { return }
        let now = Int(Date().timeIntervalSince1970)
        guard traktExpiresAt - now < 86_400, let url = URL(string: "https://api.trakt.tv/oauth/token") else { return }
        var body: JSONObject = [
            "refresh_token": traktRefresh, "client_id": traktClientId.bunoTrim,
            "redirect_uri": "urn:ietf:wg:oauth:2.0:oob", "grant_type": "refresh_token",
        ]
        if !traktClientSecret.bunoTrim.isEmpty { body["client_secret"] = traktClientSecret.bunoTrim }
        let r = await BunoHTTP.send(BunoHTTP.request(url, method: "POST", headers: ["trakt-api-version": "2"], json: body))
        if r?.status == 200, let t = BunoJSON.object(r?.data) { storeTrakt(t); save() }
    }

    func storeTrakt(_ t: JSONObject) {
        traktAccess = t.str("access_token") ?? ""
        traktRefresh = t.str("refresh_token") ?? traktRefresh
        traktExpiresAt = (t.int("created_at") ?? Int(Date().timeIntervalSince1970)) + (t.int("expires_in") ?? 7_776_000)
    }

    func traktStart() async throws -> JSONObject {
        guard let url = URL(string: "https://api.trakt.tv/oauth/device/code") else { throw BunoError("Bad Trakt address.") }
        let r = await BunoHTTP.send(BunoHTTP.request(url, method: "POST", headers: ["trakt-api-version": "2"],
                                                     json: ["client_id": traktClientId.bunoTrim]))
        guard r?.status == 200, let j = BunoJSON.object(r?.data) else {
            throw BunoError("Trakt said \(r?.status ?? 0). Check the client ID.")
        }
        return j
    }

    func traktPoll(_ start: JSONObject) async -> Bool {
        var interval = start.int("interval") ?? 5
        let deadline = Date().addingTimeInterval(Double(start.int("expires_in") ?? 600))
        guard let url = URL(string: "https://api.trakt.tv/oauth/device/token") else { return false }
        while Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(interval))
            var body: JSONObject = ["code": start.str("device_code") ?? "", "client_id": traktClientId.bunoTrim]
            if !traktClientSecret.bunoTrim.isEmpty { body["client_secret"] = traktClientSecret.bunoTrim }
            let r = await BunoHTTP.send(BunoHTTP.request(url, method: "POST", headers: ["trakt-api-version": "2"], json: body))
            if r?.status == 200, let t = BunoJSON.object(r?.data) {
                storeTrakt(t)
                if let u = URL(string: "https://api.trakt.tv/users/settings"),
                   let me = await BunoHTTP.send(BunoHTTP.request(u, headers: traktHeaders)),
                   let user = BunoJSON.object(me.data)?[obj: "user"] {
                    traktUser = user.str("username") ?? ""
                }
                save()
                return true
            }
            if r?.status == 429 { interval += 1 }
            if [404, 409, 410, 418].contains(r?.status ?? 0) { return false }
        }
        return false
    }

    func traktSignOut() {
        traktAccess = ""; traktRefresh = ""; traktExpiresAt = 0; traktUser = ""
        save()
    }

    // MARK: Simkl

    var simklQuery: [String: String] {
        ["client_id": simklClientId.bunoTrim, "app-name": "bunoflix", "app-version": "1.0"]
    }

    var simklHeaders: [String: String] {
        var h = ["simkl-api-key": simklClientId.bunoTrim, "User-Agent": "BunoFlix/1.0"]
        if !simklAccess.isEmpty { h["Authorization"] = "Bearer \(simklAccess)" }
        return h
    }

    func storeSimkl(_ t: JSONObject) {
        simklAccess = t.str("access_token") ?? ""
        if let r = t.str("refresh_token") { simklRefresh = r }
        simklExpiresAt = Int(Date().timeIntervalSince1970) + (t.int("expires_in") ?? 604_800)
    }

    func simklEnsureFresh() async {
        guard simklSignedIn, !simklRefresh.isEmpty else { return }
        let now = Int(Date().timeIntervalSince1970)
        guard simklExpiresAt - now < 3600, let url = URL(string: "https://api.simkl.com/oauth2/token") else { return }
        let r = await BunoHTTP.send(BunoHTTP.request(url, method: "POST", form: [
            "grant_type": "refresh_token", "client_id": simklClientId.bunoTrim, "refresh_token": simklRefresh,
        ]))
        if r?.status == 200, let t = BunoJSON.object(r?.data) { storeSimkl(t); save() }
    }

    func simklStart() async throws -> JSONObject {
        guard let url = URL(string: "https://api.simkl.com/oauth2/device") else { throw BunoError("Bad Simkl address.") }
        let r = await BunoHTTP.send(BunoHTTP.request(url, method: "POST", form: [
            "client_id": simklClientId.bunoTrim, "scope": "media:read",
        ]))
        guard r?.status == 200, let j = BunoJSON.object(r?.data), j["user_code"] != nil else {
            throw BunoError("Simkl said \(r?.status ?? 0). Check the client ID.")
        }
        return j
    }

    func simklPoll(_ start: JSONObject) async -> Bool {
        var interval = start.int("interval") ?? 5
        let deadline = Date().addingTimeInterval(Double(start.int("expires_in") ?? 900))
        guard let url = URL(string: "https://api.simkl.com/oauth2/token") else { return false }
        while Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(interval))
            let r = await BunoHTTP.send(BunoHTTP.request(url, method: "POST", form: [
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                "client_id": simklClientId.bunoTrim, "device_code": start.str("device_code") ?? "",
            ]))
            let j = BunoJSON.object(r?.data)
            if r?.status == 200, let j, !(j.str("access_token") ?? "").isEmpty {
                storeSimkl(j)
                save()
                return true
            }
            let err = j?.str("error") ?? ""
            if err == "slow_down" { interval += 5 }
            if err == "expired_token" || r?.status == 401 { return false }
        }
        return false
    }

    func simklSignOut() {
        simklAccess = ""; simklRefresh = ""; simklExpiresAt = 0
        save()
    }
}

struct BunoError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension String {
    var bunoTrim: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
