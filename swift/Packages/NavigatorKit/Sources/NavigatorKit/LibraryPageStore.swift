import Foundation
import Observation

/// Page maths for a sparse, index-addressed library.
public enum LibraryPaging {
    /// The page that holds `index`.
    public static func page(of index: Int, pageSize: Int) -> Int {
        max(0, index) / max(1, pageSize)
    }

    /// The pages that cover `range`, clamped to `total`, in order.
    public static func pages(covering range: Range<Int>, total: Int, pageSize: Int) -> [Int] {
        let lower = max(0, range.lowerBound)
        let upper = min(total, range.upperBound)
        guard upper > lower else { return [] }
        return Array(page(of: lower, pageSize: pageSize)...page(of: upper - 1, pageSize: pageSize))
    }

    /// `visible` grown by `lead` items on each side, clamped to the library.
    public static func window(around visible: Range<Int>, lead: Int, total: Int) -> Range<Int> {
        let lower = max(0, min(total, visible.lowerBound - lead))
        let upper = max(lower, min(total, visible.upperBound + lead))
        return lower..<upper
    }

    /// `pages` nearest the center of `visible` first, so the screen fills
    /// from the middle out.
    public static func nearestFirst(_ pages: [Int], visible: Range<Int>, pageSize: Int) -> [Int] {
        let center = (visible.lowerBound + visible.upperBound) / 2
        return pages.sorted { first, second in
            let a = abs(first * pageSize + pageSize / 2 - center)
            let b = abs(second * pageSize + pageSize / 2 - center)
            return a == b ? first < second : a < b
        }
    }
}

/// The library grid's data: a sparse store of pages loaded around what is
/// on screen, not the whole library. A 10,000-title library loads its first
/// page for the total, then only the pages near the visible rows.
///
/// - `show(visible:)` loads pages about 1.5 screens either side of the
///   visible items and cancels pages that have fallen far behind.
/// - `land(on:)` asks for the pages where a fling will stop before it
///   stops, so they are there when it settles.
/// - `reset(_:)` starts a new query. Every load carries the query's
///   generation, and a result from an older generation is dropped.
///
/// Loaded pages stay in memory, which is about 3 MB for 10,000 titles.
@MainActor
@Observable
public final class LibraryPageStore {
    public enum Phase: Equatable, Sendable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    public typealias Fetch = @Sendable (LibraryQuery, _ startIndex: Int, _ limit: Int) async throws -> LibraryPage

    public private(set) var query: LibraryQuery?
    public private(set) var phase: Phase = .idle
    /// The match count, from the first page.
    public private(set) var total: Int?
    /// Goes up with each new query.
    public private(set) var generation = 0
    public private(set) var pages: [Int: [LibraryGridItem]] = [:]

    public let pageSize: Int
    /// Pages loading at once. More would queue behind the visible ones.
    public let maxConcurrentPages: Int
    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private var tasks: [Int: Loading] = [:]
    @ObservationIgnored private var nextLoadingID = 0
    @ObservationIgnored private var failures: [Int: Int] = [:]
    @ObservationIgnored private var wanted: [Int] = []
    @ObservationIgnored private var keep: Range<Int> = 0..<0
    @ObservationIgnored private var visible: Range<Int> = 0..<0
    @ObservationIgnored private var firstPage: Task<Void, Never>?

    public init(pageSize: Int = LibraryQuery.pageSize, maxConcurrentPages: Int = 4, fetch: @escaping Fetch) {
        self.pageSize = pageSize
        self.maxConcurrentPages = maxConcurrentPages
        self.fetch = fetch
    }

    /// The item at `index`, or nil while its page loads.
    public func item(at index: Int) -> LibraryGridItem? {
        guard index >= 0, let page = pages[LibraryPaging.page(of: index, pageSize: pageSize)] else { return nil }
        let offset = index % pageSize
        return offset < page.count ? page[offset] : nil
    }

    /// True once `page` has arrived for the current query.
    public func isLoaded(page: Int) -> Bool { pages[page] != nil }

    /// Starts `query` from nothing: drops every page, cancels every load,
    /// and loads the first page for the total. Waits for that page.
    public func reset(_ query: LibraryQuery) async {
        cancelAll()
        generation += 1
        self.query = query
        pages = [:]
        total = nil
        phase = .loading
        keep = 0..<0
        visible = 0..<0
        await loadFirstPage()
    }

    /// The same titles in another view. The count and place stay, so the
    /// grid keeps its scroll position. Pages load again only when the new
    /// view asks for other art (landscape uses thumbs); posters and list
    /// share the poster and keep what is loaded.
    public func restyle(_ query: LibraryQuery) {
        guard let current = self.query, current.resultKey == query.resultKey, total != nil else {
            Task { await reset(query) }
            return
        }
        self.query = query
        guard current.layout.imageTypes != query.layout.imageTypes else { return }
        cancelAll()
        generation += 1
        pages = [:]
        // the grid reports its new visible rows next; load around the old ones meanwhile.
        if !visible.isEmpty { show(visible: visible) }
    }

    /// Loads the current query again, keeping the rows on screen until the
    /// new first page arrives (pull to refresh).
    public func reload() async {
        guard let query else { return }
        cancelAll()
        generation += 1
        self.query = query
        let generation = generation
        do {
            let page = try await fetch(query, 0, pageSize)
            guard generation == self.generation else { return }
            pages = [0: page.items]
            total = page.total
            phase = .loaded
            schedule()
        } catch {
            guard generation == self.generation, !(error is CancellationError) else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    /// Tries the first page again after a failure.
    public func retry() async {
        guard let query else { return }
        await reset(query)
    }

    /// The items on screen changed. Loads pages within about 1.5 screens of
    /// them and cancels loads far outside.
    public func show(visible range: Range<Int>) {
        guard let total, total > 0 else { return }
        visible = range
        let lead = max(pageSize / 2, range.count * 3 / 2)
        let window = LibraryPaging.window(around: range, lead: lead, total: total)
        // keep a wider band than we load, so a small scroll back does not cancel.
        keep = LibraryPaging.window(around: range, lead: lead * 2 + pageSize, total: total)
        let needed = LibraryPaging.pages(covering: window, total: total, pageSize: pageSize).filter { pages[$0] == nil }
        wanted = LibraryPaging.nearestFirst(needed, visible: range, pageSize: pageSize)
        cancelFar()
        schedule()
    }

    /// A fling will stop with `range` on screen. Its pages go to the front
    /// of the queue, ahead of the pages the scroll passes on the way.
    public func land(on range: Range<Int>) {
        guard let total, total > 0 else { return }
        let window = LibraryPaging.window(around: range, lead: range.count / 2, total: total)
        let landing = LibraryPaging.pages(covering: window, total: total, pageSize: pageSize).filter { pages[$0] == nil }
        let landingSet = Set(landing)
        wanted = LibraryPaging.nearestFirst(landing, visible: range, pageSize: pageSize) + wanted.filter { !landingSet.contains($0) }
        // the landing pages may sit outside the band kept for the old position.
        let lower = min(keep.lowerBound, window.lowerBound)
        let upper = max(keep.upperBound, window.upperBound)
        keep = lower..<upper
        // free slots for the landing pages: loads the fling has already passed are no use.
        let near = LibraryPaging.window(around: range, lead: range.count * 2, total: total)
        for (page, loading) in tasks where !landingSet.contains(page) && !near.overlaps(page * pageSize..<(page + 1) * pageSize) {
            loading.task.cancel()
            tasks[page] = nil
        }
        schedule()
    }

    /// Pages loading now, for tests.
    public var loadingPages: Set<Int> { Set(tasks.keys) }

    // MARK: Loading

    private func loadFirstPage() async {
        guard let query else { return }
        let generation = generation
        let task = Task { [fetch, pageSize] in
            do {
                let page = try await fetch(query, 0, pageSize)
                guard generation == self.generation else { return }
                self.pages[0] = page.items
                self.total = page.total
                self.phase = .loaded
                self.schedule()
            } catch {
                guard generation == self.generation, !Task.isCancelled, !(error is CancellationError) else { return }
                self.phase = .failed(error.localizedDescription)
            }
        }
        firstPage = task
        await task.value
    }

    private struct Loading {
        let id: Int
        let task: Task<Void, Never>
    }

    /// A page that fails this many times stays a skeleton until the next
    /// query or refresh, instead of retrying in a loop.
    private static let attempts = 3

    private func schedule() {
        guard let query, let total else { return }
        while tasks.count < maxConcurrentPages, let page = wanted.first {
            wanted.removeFirst()
            guard pages[page] == nil, tasks[page] == nil, page * pageSize < total,
                  failures[page, default: 0] < Self.attempts else { continue }
            let generation = generation
            let start = page * pageSize
            nextLoadingID += 1
            let id = nextLoadingID
            let task = Task { [fetch, pageSize] in
                let result = try? await fetch(query, start, pageSize)
                // a result for an older query must never land in this one, and
                // a cancelled load leaves the slot to whoever replaced it.
                guard generation == self.generation, self.tasks[page]?.id == id else { return }
                self.tasks[page] = nil
                if Task.isCancelled { return }
                if let result {
                    self.pages[page] = result.items
                    if result.total != self.total { self.total = result.total }
                } else {
                    self.failures[page, default: 0] += 1
                    // a failed page goes to the back of the queue to try again.
                    if self.keep.overlaps(start..<start + pageSize) { self.wanted.append(page) }
                }
                self.schedule()
            }
            tasks[page] = Loading(id: id, task: task)
        }
    }

    private func cancelFar() {
        for (page, loading) in tasks where !keep.overlaps(page * pageSize..<(page + 1) * pageSize) {
            loading.task.cancel()
            tasks[page] = nil
        }
    }

    private func cancelAll() {
        firstPage?.cancel()
        firstPage = nil
        for loading in tasks.values { loading.task.cancel() }
        tasks = [:]
        wanted = []
        failures = [:]
    }
}
