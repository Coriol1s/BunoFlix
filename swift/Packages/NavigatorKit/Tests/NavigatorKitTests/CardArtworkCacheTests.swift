import Foundation
import Testing
@testable import NavigatorKit

struct CardArtworkCacheTests {
    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "card-artwork.json")
    }

    private let poster = URL(string: "https://image.tmdb.org/t/p/w500/poster.jpg")!

    @Test func foundArtworkSurvivesARestart() async throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let cache = CardArtworkCache(file: file, saveDelay: .milliseconds(1))
        let key = CardArtworkCache.key(kind: .movie, id: "tt1", tmdbRevision: 2)
        let found = await cache.artwork(key: key) { CardArtwork(textlessPoster: poster) }
        #expect(found?.textlessPoster == poster)
        #expect(cache.cached(key)?.textlessPoster == poster)
        await cache.flush()

        let reopened = CardArtworkCache(file: file)
        #expect(reopened.cached(key) == nil)
        await reopened.restore()
        #expect(reopened.cached(key)?.textlessPoster == poster)
    }

    @Test func aFailedLookupIsNotKeptAndOneLookupServesEveryCaller() async {
        let cache = CardArtworkCache(file: nil)
        let key = "movie:tt1-0"
        #expect(await cache.artwork(key: key) { nil } == nil)
        #expect(cache.cached(key) == nil)

        let calls = Counter()
        async let first = cache.artwork(key: key) {
            calls.increment()
            try? await Task.sleep(for: .milliseconds(50))
            return CardArtwork(textlessPoster: poster)
        }
        async let second = cache.artwork(key: key) {
            calls.increment()
            return CardArtwork()
        }
        let (a, b) = await (first, second)
        #expect(calls.value == 1)
        #expect(a == b)
    }

    @Test func oldAndEmptyEntriesExpire() {
        let now = Date(timeIntervalSince1970: 10_000_000)
        let full = CardArtwork(textlessPoster: poster)
        let day: TimeInterval = 24 * 60 * 60
        #expect(CardArtworkCache.valid(.init(artwork: full, savedAt: now - 29 * day), now: now))
        #expect(!CardArtworkCache.valid(.init(artwork: full, savedAt: now - 31 * day), now: now))
        #expect(CardArtworkCache.valid(.init(artwork: CardArtwork(), savedAt: now - 6 * day), now: now))
        #expect(!CardArtworkCache.valid(.init(artwork: CardArtwork(), savedAt: now - 8 * day), now: now))
        // a clock set back does not keep an entry from the future.
        #expect(!CardArtworkCache.valid(.init(artwork: full, savedAt: now + day), now: now))
    }

    @Test func theCacheKeepsTheNewestEntries() async {
        let cache = CardArtworkCache(file: nil)
        let start = Date(timeIntervalSince1970: 1_000)
        for index in 0...CardArtworkCache.maxEntries {
            _ = await cache.artwork(key: "movie:tt\(index)-0", now: start + Double(index)) { CardArtwork(textlessPoster: poster) }
        }
        #expect(cache.cached("movie:tt0-0") == nil)
        #expect(cache.cached("movie:tt\(CardArtworkCache.maxEntries)-0") != nil)
    }

    @Test func prefetchLooksUpEachMissingTitleOnceWithBoundedRequests() async {
        let session = SlowTMDBProtocol.session()
        let cards = CardArtworkCache(file: nil)
        let client = MetadataClient(preferences: .init(provider: .jellyfin, tmdbToken: "token"), session: session, cards: cards)
        var titles = (1...20).map { index in
            var title = CatalogTitle(id: "tt\(index)", kind: .movie, name: "Movie \(index)")
            title.tmdbID = index
            return title
        }
        // a duplicate, and a title that already carries its textless art.
        titles.append(titles[0])
        var tmdb = CatalogTitle(id: "tt99", kind: .movie, name: "TMDB")
        tmdb.textlessPoster = poster
        titles.append(tmdb)

        await client.prefetchCardArtwork(titles)
        #expect(SlowTMDBProtocol.started == 20)
        #expect(SlowTMDBProtocol.peak <= MetadataClient.cardArtworkWidth)
        #expect(SlowTMDBProtocol.peak > 1)
        #expect(client.cachedCardArtwork(for: titles[3])?.textlessPoster != nil)

        // found titles are not asked for again.
        await client.prefetchCardArtwork(titles)
        #expect(SlowTMDBProtocol.started == 20)
    }

    @Test func homeRowsLookUpTheirVisibleCardsFirst() {
        func row(_ id: String, _ count: Int) -> CatalogSection {
            CatalogSection(id: id, name: id, items: (0..<count).map {
                CatalogEntry(title: CatalogTitle(id: "tt\(id.count)\($0)", kind: .movie, name: "Movie"))
            })
        }
        let content = LibraryHomeContent(featured: [], sections: [row("jellyfin:recent-movies", 10), row("catalog:x", 12)])
        let server = HomeStore.cardArtworkTitles(content, usesLibraryMetadata: true)
        #expect(server.first.count == 8)
        #expect(server.rest.count == 4)
        let provider = HomeStore.cardArtworkTitles(content, usesLibraryMetadata: false)
        #expect(provider.first.count == 16)
        #expect(provider.rest.count == 6)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

/// Answers TMDB image requests after a short delay and records how many
/// were in flight at once.
private final class SlowTMDBProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var inFlight = 0
    nonisolated(unsafe) private static var peakCount = 0
    nonisolated(unsafe) private static var startedCount = 0

    static var peak: Int { lock.withLock { peakCount } }
    static var started: Int { lock.withLock { startedCount } }

    static func session() -> URLSession {
        lock.withLock {
            inFlight = 0
            peakCount = 0
            startedCount = 0
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SlowTMDBProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.withLock {
            Self.inFlight += 1
            Self.startedCount += 1
            Self.peakCount = max(Self.peakCount, Self.inFlight)
        }
        let request = request
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.03) { [self] in
            Self.lock.withLock { Self.inFlight -= 1 }
            let id = request.url?.pathComponents.dropLast().last ?? "0"
            let body = #"{"id": \#(id), "posters": [{"file_path": "/p\#(id).jpg", "iso_639_1": null}], "backdrops": [], "logos": []}"#
            guard let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                 headerFields: ["Content-Type": "application/json"]) else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
