import Foundation
import NavigatorKit
import Observation

/// Seerr data for the Requests tab and Search: discover rails, requests,
/// and the names and art request rows need. Shared, so switching tabs
/// doesn't load everything again.
@MainActor
@Observable
final class SeerrHub {
    static let shared = SeerrHub()

    struct RequestEntry: Identifiable, Equatable {
        let row: SeerrRequestRow
        var media: SeerrMediaItem?
        var id: Int { row.id }
    }

    private(set) var rails: [SeerrDiscoverFeed: [SeerrMediaItem]] = [:]
    private(set) var myRequests: [RequestEntry] = []
    private(set) var everyoneRequests: [RequestEntry] = []
    private(set) var searchResults: [SeerrMediaItem] = []
    private(set) var searchTerm = ""
    private(set) var loadingDiscover = false
    private(set) var loadingRequests = false
    var errorMessage: String?

    @ObservationIgnored private var mediaCache: [String: SeerrMediaItem] = [:]
    @ObservationIgnored private var discoverLoadedAt: Date?
    @ObservationIgnored private var sessionKey: String?

    private init() {}

    /// The Seerr user requests are made for: Settings' Seerr User ID when
    /// connected with an API key, else the signed-in account.
    func requesterID(_ session: SeerrSession) -> Int? {
        if session.method == .key, let id = Int(BunoConfig.shared.seerrUserId.bunoTrim), id > 0 { return id }
        return session.userId > 0 ? session.userId : nil
    }

    private func reset(for session: SeerrSession) {
        let key = "\(session.server)|\(session.userId)"
        guard key != sessionKey else { return }
        sessionKey = key
        rails = [:]
        myRequests = []
        everyoneRequests = []
        mediaCache = [:]
        discoverLoadedAt = nil
    }

    // MARK: Discover

    func loadDiscover(_ account: SeerrAccount?, feeds: [SeerrDiscoverFeed] = SeerrDiscoverFeed.allCases, force: Bool = false) async {
        guard let account, let session = account.session else { return }
        reset(for: session)
        if !force, let discoverLoadedAt, Date().timeIntervalSince(discoverLoadedAt) < 600,
           feeds.allSatisfy({ rails[$0] != nil }) { return }
        loadingDiscover = true
        defer { loadingDiscover = false }
        let client = account.client
        await withTaskGroup(of: (SeerrDiscoverFeed, [SeerrMediaItem]?).self) { group in
            for feed in feeds {
                group.addTask { (feed, try? await client.discover(session, feed: feed)) }
            }
            for await (feed, items) in group {
                if let items { rails[feed] = items }
            }
        }
        discoverLoadedAt = Date()
        errorMessage = rails.values.allSatisfy(\.isEmpty) ? "Couldn't load Seerr's lists. Check the connection in Settings." : nil
    }

    func trendingShows() -> [SeerrMediaItem] { (rails[.trending] ?? []).filter { $0.type == .tv } }
    func trendingMovies() -> [SeerrMediaItem] { (rails[.trending] ?? []).filter { $0.type == .movie } }

    // MARK: Search

    func search(_ account: SeerrAccount?, term: String) async {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let account, let session = account.session, trimmed.count >= 2 else {
            searchResults = []
            searchTerm = ""
            return
        }
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        let results = (try? await account.client.search(session, query: trimmed)) ?? []
        guard !Task.isCancelled else { return }
        searchTerm = trimmed
        searchResults = results
    }

    // MARK: Requests

    func loadRequests(_ account: SeerrAccount?, everyone: Bool) async {
        guard let account, let session = account.session else { return }
        reset(for: session)
        loadingRequests = true
        defer { loadingRequests = false }
        do {
            let rows = try await account.client.requests(session, requestedBy: everyone ? nil : requesterID(session))
            var entries = rows.map { RequestEntry(row: $0, media: mediaCache[Self.key($0.type, $0.tmdbID)]) }
            if everyone { everyoneRequests = entries } else { myRequests = entries }
            errorMessage = nil
            // names and art, a few at a time.
            let client = account.client
            let missing = entries.enumerated().filter { $0.element.media == nil }.map { ($0.offset, $0.element.row) }
            for chunk in stride(from: 0, to: missing.count, by: 6).map({ Array(missing[$0..<min($0 + 6, missing.count)]) }) {
                await withTaskGroup(of: (Int, SeerrMediaItem?).self) { group in
                    for (index, row) in chunk {
                        group.addTask { (index, try? await client.media(session, type: row.type, tmdbID: row.tmdbID)) }
                    }
                    for await (index, media) in group {
                        guard let media else { continue }
                        mediaCache[Self.key(media.type, media.tmdbID)] = media
                        entries[index].media = media
                    }
                }
                if everyone { everyoneRequests = entries } else { myRequests = entries }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func delete(_ account: SeerrAccount?, _ entry: RequestEntry) async {
        guard let account, let session = account.session else { return }
        do {
            try await account.client.deleteRequest(session, id: entry.id)
            myRequests.removeAll { $0.id == entry.id }
            everyoneRequests.removeAll { $0.id == entry.id }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func retry(_ account: SeerrAccount?, _ entry: RequestEntry) async {
        guard let account, let session = account.session else { return }
        do {
            try await account.client.retryRequest(session, id: entry.id)
            await loadRequests(account, everyone: false)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Full details (overview, IMDb and TVDB IDs) for the request sheet.
    func details(_ account: SeerrAccount?, _ item: SeerrMediaItem) async -> SeerrMediaItem {
        let key = Self.key(item.type, item.tmdbID)
        if let cached = mediaCache[key], cached.overview != nil || cached.imdbID != nil { return cached }
        guard let account, let session = account.session,
              let full = try? await account.client.media(session, type: item.type, tmdbID: item.tmdbID) else { return item }
        mediaCache[key] = full
        return full
    }

    static func key(_ type: SeerrMediaType, _ tmdbID: Int) -> String { "\(type.rawValue)-\(tmdbID)" }
}
