import Foundation
@testable import NavigatorKit
import Testing

struct LibraryPagingTests {
    @Test func pageMathsCoversTheVisibleRange() {
        #expect(LibraryPaging.page(of: 0, pageSize: 60) == 0)
        #expect(LibraryPaging.page(of: 59, pageSize: 60) == 0)
        #expect(LibraryPaging.page(of: 60, pageSize: 60) == 1)
        #expect(LibraryPaging.pages(covering: 50..<130, total: 1000, pageSize: 60) == [0, 1, 2])
        #expect(LibraryPaging.pages(covering: 990..<1100, total: 1000, pageSize: 60) == [16])
        #expect(LibraryPaging.pages(covering: 10..<10, total: 1000, pageSize: 60).isEmpty)
        #expect(LibraryPaging.pages(covering: 0..<10, total: 0, pageSize: 60).isEmpty)
    }

    @Test func theWindowGrowsBothWaysWithinTheLibrary() {
        #expect(LibraryPaging.window(around: 100..<130, lead: 45, total: 1000) == 55..<175)
        #expect(LibraryPaging.window(around: 10..<40, lead: 45, total: 1000) == 0..<85)
        #expect(LibraryPaging.window(around: 980..<1000, lead: 45, total: 1000) == 935..<1000)
    }

    @Test func pagesNearestTheMiddleLoadFirst() {
        #expect(LibraryPaging.nearestFirst([0, 1, 2, 3, 4], visible: 130..<160, pageSize: 60) == [2, 1, 3, 0, 4])
    }
}

/// A fake server: answers pages from a list of names, after an optional
/// gate, and records what it was asked.
private actor FakeLibrary {
    var requests: [(query: LibraryQuery, start: Int)] = []
    var gates: [Int: CheckedContinuation<Void, Never>] = [:]
    var held: Set<Int> = []
    let total: Int

    init(total: Int) { self.total = total }

    func hold(_ start: Int) { held.insert(start) }

    func release(_ start: Int) {
        held.remove(start)
        gates.removeValue(forKey: start)?.resume()
    }

    func page(_ query: LibraryQuery, start: Int, limit: Int) async throws -> LibraryPage {
        requests.append((query, start))
        if held.contains(start) {
            await withCheckedContinuation { gates[start] = $0 }
        }
        try Task.checkCancellation()
        let end = min(total, start + limit)
        let items = (start..<max(start, end)).map { LibraryGridItem(id: "\(query.libraryID)-\($0)", kind: .movie, name: "Title \($0)") }
        return LibraryPage(items: items, total: total)
    }

    var starts: [Int] { requests.map(\.start) }
}

@MainActor
struct LibraryPageStoreTests {
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    @Test func theFirstPageGivesTheTotalAndItsItems() async {
        let server = FakeLibrary(total: 1000)
        let store = LibraryPageStore { query, start, limit in try await server.page(query, start: start, limit: limit) }
        await store.reset(LibraryQuery(libraryID: "lib"))
        #expect(store.total == 1000)
        #expect(store.phase == .loaded)
        #expect(store.item(at: 0)?.id == "lib-0")
        #expect(store.item(at: 59)?.id == "lib-59")
        #expect(store.item(at: 60) == nil)
    }

    @Test func showingRowsLoadsThePagesAroundThemOnly() async {
        let server = FakeLibrary(total: 10_000)
        let store = LibraryPageStore(maxConcurrentPages: 8) { query, start, limit in try await server.page(query, start: start, limit: limit) }
        await store.reset(LibraryQuery(libraryID: "lib"))
        store.show(visible: 5000..<5030)
        await settle()
        let starts = Set(await server.starts)
        // 30 visible, 45 either side: items 4955 to 5075, pages 82 to 84.
        #expect(starts == [0, 4920, 4980, 5040])
        #expect(store.item(at: 5000)?.id == "lib-5000")
        #expect(store.item(at: 3000) == nil)
    }

    @Test func aFlingLoadsItsLandingPagesFirst() async throws {
        let server = FakeLibrary(total: 10_000)
        let store = LibraryPageStore(maxConcurrentPages: 1) { query, start, limit in try await server.page(query, start: start, limit: limit) }
        await store.reset(LibraryQuery(libraryID: "lib"))
        store.show(visible: 100..<130)
        store.land(on: 8000..<8030)
        await settle()
        let starts = await server.starts
        // the landing page goes ahead of the page the scroll passes on the way.
        let landing = try #require(starts.firstIndex(of: 7980))
        #expect(landing < (starts.firstIndex(of: 120) ?? .max))
        #expect(store.item(at: 8000)?.id == "lib-8000")
    }

    @Test func aViewChangeKeepsTheCountAndReloadsOnlyForOtherArt() async {
        let server = FakeLibrary(total: 10_000)
        let store = LibraryPageStore(maxConcurrentPages: 8) { query, start, limit in try await server.page(query, start: start, limit: limit) }
        var query = LibraryQuery(libraryID: "lib")
        await store.reset(query)
        store.show(visible: 5000..<5030)
        await settle()
        let loaded = await server.starts.count
        // posters to list: the same art, so nothing reloads.
        query.layout = .list
        store.restyle(query)
        await settle()
        #expect(store.total == 10_000)
        #expect(store.item(at: 5000)?.id == "lib-5000")
        #expect(await server.starts.count == loaded)
        // list to landscape: other art, so the pages around the place reload.
        query.layout = .landscape
        store.restyle(query)
        #expect(store.total == 10_000)
        #expect(store.phase == .loaded)
        await settle()
        let reloaded = await server.requests.dropFirst(loaded)
        #expect(reloaded.allSatisfy { $0.query.layout == .landscape })
        #expect(Set(reloaded.map(\.start)) == [4920, 4980, 5040])
        #expect(store.item(at: 5000)?.id == "lib-5000")
    }

    @Test func pagesFarFromViewAreCancelled() async {
        let server = FakeLibrary(total: 10_000)
        await server.hold(3000)
        let store = LibraryPageStore { query, start, limit in try await server.page(query, start: start, limit: limit) }
        await store.reset(LibraryQuery(libraryID: "lib"))
        store.show(visible: 3000..<3030)
        await settle()
        #expect(store.loadingPages.contains(50))
        store.show(visible: 9000..<9030)
        #expect(!store.loadingPages.contains(50))
        await server.release(3000)
        await settle()
        #expect(store.item(at: 3000) == nil)
    }

    @Test func aPageFromAnOlderQueryIsDropped() async {
        let server = FakeLibrary(total: 1000)
        await server.hold(300)
        let store = LibraryPageStore { query, start, limit in try await server.page(query, start: start, limit: limit) }
        await store.reset(LibraryQuery(libraryID: "old"))
        store.show(visible: 300..<330)
        await settle()
        let oldGeneration = store.generation
        await store.reset(LibraryQuery(libraryID: "new"))
        #expect(store.generation == oldGeneration + 1)
        await server.release(300)
        await settle()
        #expect(store.item(at: 300) == nil)
        #expect(store.item(at: 0)?.id == "new-0")
        store.show(visible: 300..<330)
        await settle()
        #expect(store.item(at: 300)?.id == "new-300")
    }

    @Test func aFailedFirstPageReportsTheError() async {
        struct Offline: LocalizedError { var errorDescription: String? { "Offline" } }
        let store = LibraryPageStore { _, _, _ in throw Offline() }
        await store.reset(LibraryQuery(libraryID: "lib"))
        #expect(store.phase == .failed("Offline"))
        #expect(store.total == nil)
    }

    @Test func anEmptyLibraryLoadsWithAZeroTotal() async {
        let server = FakeLibrary(total: 0)
        let store = LibraryPageStore { query, start, limit in try await server.page(query, start: start, limit: limit) }
        await store.reset(LibraryQuery(libraryID: "lib"))
        #expect(store.total == 0)
        #expect(store.phase == .loaded)
        store.show(visible: 0..<0)
        #expect(store.loadingPages.isEmpty)
    }
}
