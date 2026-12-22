import Foundation
import NavigatorKit
import Observation

/// Extended Moonbase (`/Moonfin/*`) plugin features beyond Watch Parties.
/// All calls are silently no-ops unless `BunoMoonbase.shared.installed` is true.
@MainActor
@Observable
final class BunoMoonbaseExtras {
    static let shared = BunoMoonbaseExtras()

    /// A "Remind me" kept until the episode or movie lands in the library. The
    /// plugin tells titles apart by ID, so a reminder is always made from one.
    struct Reminder: Identifiable, Equatable, Sendable {
        /// The plugin's own key, which it works out the same way.
        var id: String {
            if kind == "episode" { return "episode:\(tvdbID ?? 0):\(season ?? 0):\(episode ?? 0)" }
            if let tmdbID, tmdbID > 0 { return "movie:\(tmdbID)" }
            return "movie:imdb:\(imdbID ?? "")"
        }
        let kind: String
        let title: String
        var subtitle: String?
        var tvdbID: Int?
        var tmdbID: Int?
        var imdbID: String?
        var season: Int?
        var episode: Int?

        /// Enough IDs for the plugin to take it.
        var isValid: Bool {
            kind == "episode" ? (tvdbID ?? 0) > 0 && season != nil && episode != nil : (tmdbID ?? 0) > 0 || imdbID?.isEmpty == false
        }

        var detail: String {
            guard kind == "episode", let season, let episode else { return "Movie" }
            return "S\(season)E\(episode)" + (subtitle.map { " \u{00B7} \($0)" } ?? "")
        }
    }

    struct Message: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let body: String
        let createdAt: String
    }

    /// Cached Moonbase poster badges and anime markers keyed by Jellyfin item ID or IMDb ID.
    var badges: [String: [String]] = [:]
    /// Moonbase's notifications for this account, newest first.
    var history: [Message] = []
    var accessWindowSummary = ""
    var messages: [Message] = []
    var notificationsSummary = ""
    var reminders: [Reminder] = []

    private init() {}

    private var jf: BunoJellyfin? { BunoMoonbase.shared.jellyfin }
    private var active: Bool { BunoMoonbase.shared.installed && jf != nil }

    // MARK: Home row

    private static let holidays = [
        "christmas": "Christmas", "halloween": "Halloween", "thanksgiving": "Thanksgiving",
        "valentines": "Valentine's Day", "diwali": "Diwali",
    ]

    /// Moonbase's seasonal row: films in the library for the holiday near
    /// today, then ones it suggests. Empty outside the holidays.
    func loadExtraHomeSections(index: JellyfinLibraryIndex?) async -> [CatalogSection] {
        guard active, let jf else { return [] }
        var query: [String: String] = [:]
        if let country = Locale.current.region?.identifier, country.count == 2 { query["country"] = country }
        guard let obj = BunoJSON.object(await jf.get("/Moonfin/Seasonal/Row", query)), let holiday = obj.str("holiday") else { return [] }

        var entries: [CatalogEntry] = []
        var seen = Set<String>()
        // the cards carry no IMDb IDs, which this app keys titles by, so ask Jellyfin for them.
        let owned = obj[arr: "items"].compactMap { ($0 as? JSONObject).flatMap { $0.str("Id") ?? $0.str("id") } }
        if !owned.isEmpty {
            let data = await jf.get("/Users/\(jf.session.userID)/Items", ["ids": owned.prefix(40).joined(separator: ","), "fields": "ProviderIds"])
            for case let item as JSONObject in BunoJSON.object(data)?[arr: "Items"] ?? [] {
                guard let id = item.str("Id"), let name = item.str("Name") else { continue }
                let ids = item[obj: "ProviderIds"] ?? [:]
                var title = CatalogTitle(id: ids.str("Imdb") ?? id, kind: item.str("Type") == "Series" ? .series : .movie, name: name)
                title.tmdbID = ids.int("Tmdb")
                title.year = item.int("ProductionYear")
                if let tmdb = title.tmdbID, let full = await BunoRows.resolveCatalogTitle(kind: title.kind, tmdbID: tmdb) { title = full }
                guard seen.insert(title.id).inserted else { continue }
                entries.append(CatalogEntry(title: title, libraryItemID: id))
            }
        }
        for case let item as JSONObject in obj[arr: "suggestions"].prefix(10) {
            guard let tmdb = item[obj: "providerIds"]?.int("Tmdb") ?? item.int("id"),
                  let title = await BunoRows.resolveCatalogTitle(kind: item.str("type")?.lowercased() == "series" ? .series : .movie, tmdbID: tmdb),
                  seen.insert(title.id).inserted else { continue }
            entries.append(index?.entry(title) ?? CatalogEntry(title: title, libraryItemID: nil))
        }
        guard !entries.isEmpty else { return [] }
        return [CatalogSection(id: "buno:moonbase:seasonal", name: Self.holidays[holiday] ?? holiday.capitalized, items: entries)]
    }

    // MARK: Poster badges and anime markers

    /// The labels the server's admin set up for posters, and Subbed or Dubbed
    /// for anime. Asked in one go and published once, so cards draw again one time.
    func refreshBadges(for itemIDs: [String]) async {
        guard active, BunoUIPrefs.posterBadges, let jf, !itemIDs.isEmpty else { return }
        var badges = self.badges
        // the plugin may answer with the ID written without dashes.
        func plain(_ id: String) -> String { id.replacingOccurrences(of: "-", with: "").lowercased() }
        let sent = Dictionary(itemIDs.map { (plain($0), $0) }, uniquingKeysWith: { first, _ in first })
        for start in stride(from: 0, to: min(itemIDs.count, 600), by: 100) {
            let ids = itemIDs[start..<min(start + 100, itemIDs.count)].joined(separator: ",")
            let posters = BunoJSON.object(await jf.get("/Moonfin/PosterBadges/Items", ["ids": ids, "profile": "mobile"]))
            let anime = BunoJSON.object(await jf.get("/Moonfin/AnimeMarkers/Items", ["ids": ids]))
            for id in itemIDs[start..<min(start + 100, itemIDs.count)] { badges[id] = nil }
            for (key, value) in posters?[obj: "items"] ?? [:] {
                let labels = (value as? [Any] ?? []).compactMap { ($0 as? JSONObject)?.str("label") }
                if !labels.isEmpty { badges[sent[plain(key)] ?? key] = labels }
            }
            for (key, value) in anime?[obj: "items"] ?? [:] {
                let label: String? = switch (value as? JSONObject)?.str("audio") {
                case "Subbed": "SUB"
                case "Dubbed": "DUB"
                case "SubbedAndDubbed": "SUB/DUB"
                default: nil
                }
                if let label { badges[sent[plain(key)] ?? key, default: []].append(label) }
            }
            // neither feature is on for this account, so the other pages would say the same.
            if BunoJSON.bool(posters?["enabled"]) != true, BunoJSON.bool(anime?["enabled"]) != true { break }
        }
        if badges != self.badges { self.badges = badges }
    }

    // MARK: Status, notifications and PIN

    func refreshStatus() async {
        guard let jf else { return }
        // check again first: the plugin may have been installed, or missed, since launch.
        await BunoMoonbase.shared.ping(jellyfin: jf)
        guard active else { return }
        if let obj = BunoJSON.object(await jf.get("/Moonfin/AccessWindow")) {
            let open = BunoJSON.bool(obj["allowed"]) ?? true
            func span(_ seconds: Int) -> String {
                seconds >= 172_800 ? "\(seconds / 86_400) days" : seconds >= 3_600 ? "\(seconds / 3_600) h" : "\(max(1, seconds / 60)) min"
            }
            if open {
                accessWindowSummary = obj.int("secondsUntilClose").map { "Open, closes in \(span($0))" } ?? "Always open"
            } else {
                accessWindowSummary = obj.int("secondsUntilOpen").map { "Closed, opens in \(span($0))" } ?? "Closed"
            }
        }
        if let obj = BunoJSON.object(await jf.get("/Moonfin/Notifications/Prefs")) {
            let kinds = [("notifyOnNewMedia", "new media"), ("notifyOnLibraryAdded", "requests added"), ("notifyOnNewRequests", "new requests"),
                         ("notifyOnIssues", "issues"), ("notifyOnRecordings", "recordings")]
            let on = kinds.filter { BunoJSON.bool(obj[$0.0]) == true }.map { $0.1 }
            notificationsSummary = on.isEmpty ? "Notifications are off" : "On for " + on.joined(separator: ", ")
        }
        func list(_ data: Data?, date: String) -> [Message] {
            (BunoJSON.object(data)?[arr: "items"] ?? []).compactMap { any in
                guard let m = any as? JSONObject else { return nil }
                // names come as written in the plugin for messages, and lower case for notifications.
                func text(_ key: String) -> String? { m.str(key) ?? m.str(key.prefix(1).lowercased() + key.dropFirst()) }
                return Message(id: text("Id") ?? UUID().uuidString, title: text("Title") ?? "Message", body: text("Body") ?? "",
                               createdAt: String((text(date) ?? "").prefix(10)))
            }
        }
        messages = list(await jf.get("/Moonfin/Messages"), date: "CreatedUtc")
        history = list(await jf.get("/Moonfin/Notifications/History", ["limit": "15"]), date: "CreatedUtc")
        await refreshReminders()
    }

    func verifyPin(_ pin: String) async -> (ok: Bool, message: String) {
        guard active, let jf, let res = await jf.post("/Moonfin/Pin/Verify", json: ["pin": pin]) else {
            return (false, "Couldn't reach the server.")
        }
        switch res.status {
        case 200..<300:
            let ok = BunoJSON.bool(BunoJSON.object(res.data)?["valid"]) ?? false
            return (ok, ok ? "PIN is right." : "PIN is wrong.")
        case 404: return (false, "No PIN is set for this account.")
        case 429: return (false, "Too many tries. Wait a little and try again.")
        default: return (false, "The server answered with an error (\(res.status)).")
        }
    }

    func sendTestNotification() async -> (ok: Bool, message: String) {
        guard active, let jf, let res = await jf.post("/Moonfin/Notifications/Test"), (200..<300).contains(res.status) else {
            return (false, "Could not send a notification.")
        }
        let phones = BunoJSON.object(res.data)?.int("devicesCount") ?? 0
        await refreshStatus()
        return (true, phones == 0 ? "Sent. It's in the list below; no phone is registered for push." : "Sent, also to \(phones) registered phone\(phones == 1 ? "" : "s").")
    }

    // MARK: Reminders

    func refreshReminders() async {
        guard active, let jf, let obj = BunoJSON.object(await jf.get("/Moonfin/Calendar/Reminders")) else { return }
        reminders = obj[arr: "reminders"].compactMap { any in
            guard let r = any as? JSONObject, let kind = r.str("kind") else { return nil }
            return Reminder(kind: kind, title: r.str("title") ?? "Reminder", subtitle: r.str("subtitle"), tvdbID: r.int("tvdbId"),
                            tmdbID: r.int("tmdbId"), imdbID: r.str("imdbId"), season: r.int("seasonNumber"), episode: r.int("episodeNumber"))
        }
    }

    func hasReminder(_ reminder: Reminder) -> Bool { reminders.contains { $0.id == reminder.id } }

    @discardableResult
    func addReminder(_ reminder: Reminder) async -> Bool {
        guard active, reminder.isValid, let jf else { return false }
        var body: JSONObject = ["kind": reminder.kind, "title": reminder.title]
        if let v = reminder.subtitle, !v.isEmpty { body["subtitle"] = v }
        if let v = reminder.tvdbID { body["tvdbId"] = v }
        if let v = reminder.tmdbID { body["tmdbId"] = v }
        if let v = reminder.imdbID, v.hasPrefix("tt") { body["imdbId"] = v }
        if let v = reminder.season { body["seasonNumber"] = v }
        if let v = reminder.episode { body["episodeNumber"] = v }
        let ok = (200..<300).contains(await jf.post("/Moonfin/Calendar/Reminders", json: body)?.status ?? 0)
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

    // MARK: Seerr fallback

    /// Proxies a Seerr request through Moonbase when direct Seerr API key isn't configured.
    func proxySeerrRequest(mediaType: String, tmdbID: Int) async -> (ok: Bool, status: Int) {
        guard active, BunoMoonbase.shared.seerrEnabled, let jf else { return (false, 0) }
        var body: JSONObject = ["mediaType": mediaType, "mediaId": tmdbID]
        if mediaType == "tv" { body["seasons"] = "all" }
        guard let res = await jf.post("/Moonfin/Seerr/Api/request", json: body) else { return (false, 0) }
        return ((200..<300).contains(res.status), res.status)
    }
}
