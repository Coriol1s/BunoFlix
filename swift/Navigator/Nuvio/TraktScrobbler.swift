import Foundation
import NavigatorKit
import NuvioKit

/// Tells Trakt what Nuvio mode plays, with BunoFlix's own Trakt sign-in.
/// Library plays aren't sent: the server's Trakt plugin does that.
@MainActor
final class TraktScrobbler {
    static let shared = TraktScrobbler()

    enum Action: String { case start, pause, stop }

    private static let unsentKey = "buno.trakt.unsent"
    /// Calls go out one at a time, in order.
    private var last: Task<Void, Never>?

    private init() {}

    /// `progress` is 0 to 1. Trakt marks a title watched when it stops past 80%.
    func send(_ action: Action, _ title: NuvioTitle, progress: Double) {
        guard BunoConfig.shared.traktSignedIn, var body = Self.item(title) else { return }
        let percent = min(100, max(0, progress * 100))
        body["progress"] = (percent * 100).rounded() / 100
        let watchedAt = Date.now.formatted(.iso8601)
        let before = last
        last = Task {
            await before?.value
            let status = await post("/scrobble/\(action.rawValue)", body)
            // 409 means Trakt has this play already.
            if action == .stop, percent >= 80, status == 0 || status == 429 || status >= 500 {
                keep(title, watchedAt)
            } else if (200..<300).contains(status) {
                await sendUnsent()
            }
        }
    }

    /// Plays that finished while Trakt couldn't be reached.
    func sendUnsent() async {
        let unsent = UserDefaults.standard.stringArray(forKey: Self.unsentKey) ?? []
        guard !unsent.isEmpty, BunoConfig.shared.traktSignedIn else { return }
        let items = unsent.compactMap { BunoJSON.object(Data($0.utf8)) }
        let status = await post("/sync/history", [
            "movies": items.compactMap { $0[obj: "movie"] }, "shows": items.compactMap { $0[obj: "show"] },
        ])
        guard (200..<300).contains(status) else { return }
        let now = UserDefaults.standard.stringArray(forKey: Self.unsentKey) ?? []
        UserDefaults.standard.set(Array(now.dropFirst(unsent.count)), forKey: Self.unsentKey)
    }

    private func keep(_ title: NuvioTitle, _ watchedAt: String) {
        guard let ids = Self.ids(title) else { return }
        let item: JSONObject
        if title.isMovie {
            item = ["movie": ["ids": ids, "watched_at": watchedAt]]
        } else if let season = title.season, let episode = title.episode {
            item = ["show": ["ids": ids, "seasons": [["number": season, "episodes": [["number": episode, "watched_at": watchedAt]]]]]]
        } else { return }
        let unsent = UserDefaults.standard.stringArray(forKey: Self.unsentKey) ?? []
        UserDefaults.standard.set(Array((unsent + [BunoJSON.encode(item)]).suffix(200)), forKey: Self.unsentKey)
    }

    private static func ids(_ title: NuvioTitle) -> JSONObject? {
        var ids: JSONObject = [:]
        if AddonTitles.isIMDb(title.contentID) { ids["imdb"] = title.contentID }
        if let tmdb = title.tmdbID { ids["tmdb"] = tmdb }
        return ids.isEmpty ? nil : ids
    }

    private static func item(_ title: NuvioTitle) -> JSONObject? {
        guard let ids = ids(title) else { return nil }
        if title.isMovie { return ["movie": ["ids": ids]] }
        guard let season = title.season, let episode = title.episode else { return nil }
        return ["show": ["ids": ids], "episode": ["season": season, "number": episode]]
    }

    /// The answer's status, or 0 when Trakt couldn't be reached.
    private func post(_ path: String, _ body: JSONObject) async -> Int {
        let config = BunoConfig.shared
        await config.traktEnsureFresh()
        guard let url = URL(string: "https://api.trakt.tv" + path) else { return 0 }
        return await BunoHTTP.send(BunoHTTP.request(url, method: "POST", headers: config.traktHeaders, json: body))?.status ?? 0
    }
}
