import Foundation

/// The latest that happened with one title.
public struct NuvioHistory: Hashable, Sendable {
    public var contentID: String
    public var isMovie: Bool
    public var last: Date
    public var season: Int?
    public var episode: Int?
    public var finished: Bool
    /// How much of the latest video was watched, 0 to 1.
    public var fraction: Double
    /// Videos of this title watched to the end.
    public var finishedCount: Int

    /// Begun and left: a movie barely started, or a show given up within
    /// its first two episodes.
    public func isDropped(now: Date = .now) -> Bool {
        guard !finished, fraction > 0.02 else { return false }
        let days = now.timeIntervalSince(last) / 86_400
        return isMovie ? fraction < 0.6 && days > 30 : finishedCount <= 2 && days > 45
    }
}

extension NuvioStore {
    /// Everything watched here or on the account, one entry per title,
    /// newest first.
    public var history: [NuvioHistory] {
        var out: [String: NuvioHistory] = [:]
        var done: [String: Set<String>] = [:]
        func add(_ id: String, _ type: String, _ season: Int?, _ episode: Int?, _ time: Int, _ finished: Bool, _ fraction: Double) {
            if finished { done[id, default: []].insert(NuvioProgress.key(id, season, episode)) }
            let last = Date(timeIntervalSince1970: Double(time) / 1000)
            if let old = out[id], old.last > last || old.last == last && old.finished { return }
            out[id] = NuvioHistory(contentID: id, isMovie: type == "movie", last: last, season: season, episode: episode,
                                   finished: finished, fraction: fraction, finishedCount: 0)
        }
        for p in state.progress.values {
            add(p.contentID, p.type, p.season, p.episode, p.lastWatched, p.isFinished, p.fraction)
        }
        // a show marked watched as a whole has no season.
        for w in state.watched.values { add(w.contentID, w.type, w.season, w.episode, w.watchedAt, true, 1) }
        return out.values.map {
            var entry = $0
            entry.finishedCount = done[$0.contentID]?.count ?? 0
            return entry
        }.sorted { $0.last == $1.last ? $0.contentID < $1.contentID : $0.last > $1.last }
    }

    public func history(of contentID: String) -> NuvioHistory? { history.first { $0.contentID == contentID } }
}
