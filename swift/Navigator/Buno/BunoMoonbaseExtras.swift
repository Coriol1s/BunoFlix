import Foundation
import NavigatorKit
import Observation

/// Extended Moonbase (`/Moonfin/*`) plugin features beyond Watch Parties.
/// All calls are silently no-ops unless `BunoMoonbase.shared.installed` is true.
@MainActor
@Observable
final class BunoMoonbaseExtras {
    static let shared = BunoMoonbaseExtras()

    struct Reminder: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let date: String
        let itemId: String?
    }

    struct Message: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let body: String
        let createdAt: String
    }

    /// Cached Moonbase poster badges and anime markers keyed by Jellyfin item ID or IMDb ID.
    var badges: [String: [String]] = [:]
    var accessWindowSummary = ""
    var messages: [Message] = []
    var notificationsSummary = ""
    var reminders: [Reminder] = []
    var watchingNowCount: Int?
    var resolvedSettingsSummary = ""

    private init() {}

    private var jf: BunoJellyfin? { BunoMoonbase.shared.jellyfin }
    private var active: Bool { BunoMoonbase.shared.installed && jf != nil }

    // MARK: Home Rows (Custom Rows, Seasonal Row, Collections)

    func loadExtraHomeSections(index: JellyfinLibraryIndex?) async -> [CatalogSection] {
        guard active, let jf else { return [] }
        var sections: [CatalogSection] = []

        // 1. Custom external rows
        if let data = await jf.get("/Moonfin/CustomRows/Items"),
           let rows = parseRowsResponse(data, prefix: "moonbase:custom", index: index) {
            sections.append(contentsOf: rows)
        }

        // 2. Seasonal row
        if let data = await jf.get("/Moonfin/Seasonal/Row"),
           let row = parseSingleRow(data, id: "buno:moonbase:seasonal", fallbackTitle: "Seasonal", index: index) {
            sections.append(row)
        }

        // 3. Moonbase collections
        if let data = await jf.get("/Moonfin/Collections"),
           let rows = parseRowsResponse(data, prefix: "moonbase:collection", index: index) {
            sections.append(contentsOf: rows)
        }

        // Warm poster badges & anime markers in the background.
        let ids = Array(Set(sections.flatMap(\.items).compactMap(\.libraryItemID)).prefix(120))
        if !ids.isEmpty {
            Task { await refreshBadges(for: ids) }
        }

        return sections
    }

    private func parseRowsResponse(_ data: Data, prefix: String, index: JellyfinLibraryIndex?) -> [CatalogSection]? {
        let rawList: [Any]
        if let arr = BunoJSON.array(data) {
            rawList = arr
        } else if let obj = BunoJSON.object(data) {
            rawList = (obj["rows"] as? [Any]) ?? (obj["Rows"] as? [Any])
                ?? (obj["collections"] as? [Any]) ?? (obj["Collections"] as? [Any])
                ?? (obj["items"] as? [Any]) ?? (obj["Items"] as? [Any]) ?? []
        } else {
            return nil
        }

        var out: [CatalogSection] = []
        for (idx, elem) in rawList.enumerated() {
            guard let row = elem as? JSONObject else { continue }
            let rowId = row.str("id") ?? row.str("Id") ?? "\(idx)"
            let name = row.str("title") ?? row.str("Title") ?? row.str("name") ?? row.str("Name") ?? "Moonbase"
            let entries = parseEntries(from: row, index: index)
            if !entries.isEmpty {
                out.append(CatalogSection(id: "buno:\(prefix):\(rowId)", name: name, items: entries))
            }
        }
        return out
    }

    private func parseSingleRow(_ data: Data, id: String, fallbackTitle: String, index: JellyfinLibraryIndex?) -> CatalogSection? {
        guard let obj = BunoJSON.object(data) else { return nil }
        let name = obj.str("title") ?? obj.str("Title") ?? obj.str("name") ?? obj.str("Name") ?? fallbackTitle
        let entries = parseEntries(from: obj, index: index)
        guard !entries.isEmpty else { return nil }
        return CatalogSection(id: id, name: name, items: entries)
    }

    private func parseEntries(from container: JSONObject, index: JellyfinLibraryIndex?) -> [CatalogEntry] {
        let items = (container["items"] as? [Any]) ?? (container["Items"] as? [Any]) ?? []
        var out: [CatalogEntry] = []
        var seen = Set<String>()
        for case let item as JSONObject in items {
            let provider = item[obj: "ProviderIds"] ?? item[obj: "providerIds"] ?? [:]
            let imdb = item.str("imdbId") ?? item.str("ImdbId") ?? provider.str("Imdb") ?? provider.str("imdb")
            let tmdbStr = item.str("tmdbId") ?? item.str("TmdbId") ?? provider.str("Tmdb") ?? provider.str("tmdb")
            let rawType = (item.str("Type") ?? item.str("type") ?? item.str("mediaType") ?? "Movie").lowercased()
            let kind: CatalogKind = (rawType == "series" || rawType == "tv" || rawType == "show") ? .series : .movie
            let titleName = item.str("Name") ?? item.str("name") ?? item.str("Title") ?? item.str("title") ?? ""
            guard !titleName.isEmpty, let id = imdb ?? tmdbStr.map({ "tmdb:\($0)" }), seen.insert(id).inserted else { continue }
            var title = CatalogTitle(id: id, kind: kind, name: titleName)
            title.tmdbID = tmdbStr.flatMap(Int.init)
            title.year = item.int("ProductionYear") ?? item.int("year")
            let libId = item.str("Id") ?? item.str("jellyfinId")
            let entry = index?.entry(title) ?? CatalogEntry(title: title, libraryItemID: libId)
            out.append(entry)
        }
        return out
    }

    // MARK: Poster Badges & Anime Markers

    func refreshBadges(for itemIDs: [String]) async {
        guard active, let jf, !itemIDs.isEmpty else { return }
        let csv = itemIDs.prefix(100).joined(separator: ",")
        // built aside and published once, so cards re-render one time, not once per key.
        var badges = self.badges
        defer { if badges != self.badges { self.badges = badges } }
        if let data = await jf.get("/Moonfin/PosterBadges/Items", ["ids": csv]),
           let obj = BunoJSON.object(data) {
            for (k, v) in obj {
                var labels: [String] = []
                if let list = v as? [Any] {
                    for elem in list {
                        if let s = elem as? String, !s.isEmpty { labels.append(s) }
                        else if let d = elem as? JSONObject, let l = d.str("label") ?? d.str("text") ?? d.str("name") { labels.append(l) }
                    }
                } else if let d = v as? JSONObject, let l = d.str("label") ?? d.str("badge") {
                    labels.append(l)
                }
                if !labels.isEmpty { badges[k] = labels }
            }
        }
        if let data = await jf.get("/Moonfin/AnimeMarkers/Series", ["ids": csv]),
           let obj = BunoJSON.object(data) {
            for (k, v) in obj {
                if BunoJSON.bool(v) == true || (v as? JSONObject) != nil {
                    var list = badges[k] ?? []
                    if !list.contains("ANIME") { list.append("ANIME") }
                    badges[k] = list
                }
            }
        }
    }

    // MARK: Settings, PIN & Access Window

    func refreshStatus() async {
        guard active, let jf else { return }
        if let data = await jf.get("/Moonfin/AccessWindow"),
           let obj = BunoJSON.object(data) {
            let allowed = BunoJSON.bool(obj["allowed"]) ?? BunoJSON.bool(obj["Allowed"]) ?? true
            let msg = obj.str("message") ?? obj.str("reason") ?? (allowed ? "Access open" : "Restricted window")
            accessWindowSummary = msg
        }
        if let data = await jf.get("/Moonfin/Settings/Resolved"),
           let obj = BunoJSON.object(data) {
            resolvedSettingsSummary = "\(obj.count) resolved keys synced from Moonbase."
        }
        if let data = await jf.get("/Moonfin/Messages") {
            let list: [Any] = BunoJSON.array(data) ?? BunoJSON.object(data)?[arr: "messages"] ?? []
            messages = list.compactMap { item in
                guard let m = item as? JSONObject else { return nil }
                return Message(
                    id: m.str("id") ?? UUID().uuidString,
                    title: m.str("title") ?? "Message",
                    body: m.str("body") ?? m.str("text") ?? "",
                    createdAt: String((m.str("createdAt") ?? "").prefix(10))
                )
            }
        }
        if let data = await jf.get("/Moonfin/Notifications/Prefs"),
           let obj = BunoJSON.object(data) {
            let enabled = BunoJSON.bool(obj["enabled"]) ?? BunoJSON.bool(obj["Enabled"]) ?? true
            notificationsSummary = enabled ? "Notifications enabled" : "Notifications muted"
        }
        if let data = await jf.get("/Moonfin/MdbList/WatchingNow"),
           let obj = BunoJSON.object(data) {
            watchingNowCount = obj.int("count") ?? obj.int("watchers")
        }
        await refreshReminders()
    }

    func verifyPin(_ pin: String) async -> Bool {
        guard active, let jf else { return false }
        let res = await jf.post("/Moonfin/Pin/Verify", json: ["pin": pin])
        guard let res, (200..<300).contains(res.status) else { return false }
        if let obj = BunoJSON.object(res.data), let ok = BunoJSON.bool(obj["valid"]) ?? BunoJSON.bool(obj["ok"]) {
            return ok
        }
        return true
    }

    func sendTestNotification() async -> Bool {
        guard active, let jf else { return false }
        let res = await jf.post("/Moonfin/Notifications/Test")
        return (res?.status ?? 500) < 300
    }

    // MARK: Calendar Reminders

    func refreshReminders() async {
        guard active, let jf, let data = await jf.get("/Moonfin/Calendar/Reminders") else { return }
        let list: [Any] = BunoJSON.array(data) ?? BunoJSON.object(data)?[arr: "reminders"] ?? []
        reminders = list.compactMap { item in
            guard let r = item as? JSONObject else { return nil }
            let id = r.str("id") ?? r.str("Id") ?? UUID().uuidString
            let title = r.str("title") ?? r.str("Title") ?? "Reminder"
            let date = String((r.str("date") ?? r.str("airDate") ?? r.str("remindAt") ?? "").prefix(10))
            return Reminder(id: id, title: title, date: date, itemId: r.str("itemId"))
        }
    }

    @discardableResult
    func addReminder(title: String, date: String) async -> Bool {
        guard active, let jf else { return false }
        let res = await jf.post("/Moonfin/Calendar/Reminders", json: ["title": title, "date": date])
        let ok = (res?.status ?? 500) < 300
        if ok { await refreshReminders() }
        return ok
    }

    @discardableResult
    func deleteReminder(id: String) async -> Bool {
        guard active, let jf, let req = jf.request("/Moonfin/Calendar/Reminders/\(id)", method: "DELETE"),
              let res = await BunoHTTP.send(req) else { return false }
        let ok = (200..<300).contains(res.status)
        if ok { reminders.removeAll { $0.id == id } }
        return ok
    }

    // MARK: MDBList & Seerr Proxy Fallbacks

    func mdbListRatings(imdbID: String) async -> [String: String] {
        guard active, let jf, let data = await jf.get("/Moonfin/MdbList/Ratings", ["imdbId": imdbID]),
              let obj = BunoJSON.object(data) else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in obj {
            if let s = BunoJSON.string(v) { out[k] = s }
        }
        return out
    }

    /// Proxies a Seerr request through Moonbase when direct Seerr API key isn't configured.
    func proxySeerrRequest(mediaType: String, tmdbID: Int) async -> (ok: Bool, status: Int) {
        guard active, BunoMoonbase.shared.jellyseerrEnabled, let jf else { return (false, 0) }
        var body: JSONObject = ["mediaType": mediaType, "mediaId": tmdbID]
        if mediaType == "tv" { body["seasons"] = "all" }
        guard let res = await jf.post("/Moonfin/Seerr/Api/v1/request", json: body) else { return (false, 0) }
        return ((200..<300).contains(res.status), res.status)
    }
}
