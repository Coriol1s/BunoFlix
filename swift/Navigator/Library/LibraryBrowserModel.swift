#if os(iOS)
// the library tab is iphone and ipad only; apple tv browses from home and search.
import NavigatorKit
import SwiftUI

/// The library tab's state for one user: their libraries, the selected one,
/// its saved sort, filters and view, the page store, the letter index for
/// the A to Z scrubber and the filter choices.
@MainActor
@Observable
final class LibraryBrowserModel {
    enum ViewsPhase: Equatable {
        case loading
        case loaded
        case failed
    }

    let source: any LibraryBrowseSource
    let userID: String
    /// The server's address, which the letter index support is kept under.
    let server: String
    let store: LibraryPageStore
    /// The one view of a pushed collection page. It keeps no tab choice and
    /// judges no server, since a few titles say too little.
    let only: LibraryView?
    var isPushed: Bool { only != nil }

    private(set) var views: [LibraryView] = []
    private(set) var viewsPhase = ViewsPhase.loading
    private(set) var selectedID: String?
    private(set) var preferences = LibraryPreferences.defaults
    /// Where each letter starts, for the current sort and filters. Nil
    /// until counted, and for any sort but title.
    private(set) var letters: LibraryLetterIndex?
    private(set) var filterOptions: LibraryFilterOptions?
    private(set) var filterOptionsFailed = false
    /// False on servers whose name bounds are wrong (10.11.0 to 10.11.2) or
    /// that ignore them or the title sort. Starts from what the last visit
    /// found, and true on a new server, so the first frame already keeps
    /// the letter lane and the grid does not reflow when the counts land.
    private(set) var supportsNameBounds: Bool
    /// The counts failed, so the rail leaves instead of staying without
    /// letters it can jump to.
    private(set) var lettersFailed = false
    /// A letter touched on the rail before its counts arrived. The grid
    /// jumps to it when they land.
    private(set) var pendingLetter: String?
    /// The first item on screen when scrolling last came to rest. Rotation
    /// and window resizing bring it back to the top.
    var anchorIndex = 0

    @ObservationIgnored private let preferenceStore = LibraryPreferencesStore()
    /// False on Jellyfin 10.11.0 to 10.11.2, whatever the counts say.
    @ObservationIgnored private var versionAllowsLetters = true
    @ObservationIgnored private var lettersTask: Task<Void, Never>?
    @ObservationIgnored private var optionsTask: Task<Void, Never>?
    @ObservationIgnored private var queryTask: Task<Void, Never>?
    @ObservationIgnored private var debounce: Task<Void, Never>?

    init(source: any LibraryBrowseSource, userID: String, server: String, only: LibraryView? = nil) {
        self.source = source
        self.userID = userID
        self.server = server
        self.only = only
        supportsNameBounds = LibraryPreferencesStore().honorsLetters(server: server) ?? true
        store = LibraryPageStore { query, start, limit in try await source.libraryPage(query, startIndex: start, limit: limit) }
    }

    var selectedView: LibraryView? { views.first { $0.id == selectedID } }

    /// What the chosen chip lists. A collection page has no chip row, so its
    /// one view says.
    var content: LibraryContent {
        selectedView?.content ?? selectedID.map(LibraryContent.of) ?? .titles
    }

    /// True when filters narrow the list. Box sets take none, so a saved
    /// filter shows no dot there.
    var filtersActive: Bool { content.offersFilters && preferences.filters.isActive }

    var query: LibraryQuery? {
        selectedID.map { LibraryQuery(libraryID: $0, preferences: preferences, content: content) }
    }

    /// Whether the grid keeps a lane for the letter index. It does not wait
    /// for the letters, so the cells do not shift when they arrive.
    var reservesLetterLane: Bool {
        preferences.sort == .title && supportsNameBounds
    }

    /// The rail shows from the first frame for a title sort on a server
    /// whose name bounds work, before the counts arrive. It leaves for an
    /// empty result or when the counts fail.
    var showsLetterIndex: Bool {
        reservesLetterLane && !lettersFailed && store.total != 0
    }

    // MARK: Loading

    /// Loads the libraries and opens the saved one, or the first real
    /// library. A collection page opens its one view.
    func start() async {
        guard viewsPhase != .loaded || views.isEmpty else { return }
        if let only {
            // one fixed view: no chips and no library request.
            views = [only]
            viewsPhase = .loaded
            select(only.id, remember: false)
            return
        }
        viewsPhase = .loading
        async let version = try? source.libraryServerVersion()
        do {
            let found = BunoUIPrefs.arrangeLibraries(try await source.libraryViews())
            if !LibraryLetterIndex.supportsNameBounds(serverVersion: await version ?? nil) {
                versionAllowsLetters = false
                markLettersUnsupported(save: true)
            }
            views = found
            viewsPhase = .loaded
            let saved = preferenceStore.selectedLibraryID(userID: userID)
            // with nothing saved the first real library opens, not a merged chip, as before the chips existed.
            if let view = found.first(where: { $0.id == saved }) ?? found.first(where: { !$0.isMerged }) ?? found.first {
                select(view.id, remember: false)
            }
        } catch {
            guard !Task.isCancelled else { return }
            viewsPhase = .failed
        }
    }

    /// Opens a library with its saved choices.
    func select(_ id: String, remember: Bool = true) {
        guard id != selectedID || store.query == nil else { return }
        selectedID = id
        if remember, !isPushed { preferenceStore.setSelectedLibraryID(id, userID: userID) }
        preferences = preferenceStore.preferences(userID: userID, libraryID: id)
        // a saved sort the content has no use for (box sets sort two ways) falls back to the title sort.
        if !content.sorts.contains(preferences.sort) { preferences.select(.title) }
        filterOptions = nil
        filterOptionsFailed = false
        anchorIndex = 0
        apply(resultChanged: true)
        loadFilterOptions()
    }

    /// Pull to refresh: the pages, the letters and the filter choices again.
    /// It also asks the server again whether it can place letters.
    func refresh() async {
        guard selectedID != nil else {
            await start()
            return
        }
        supportsNameBounds = versionAllowsLetters
        loadLetters()
        loadFilterOptions()
        await store.reload()
    }

    func retry() {
        if viewsPhase == .failed {
            Task { await start() }
        } else {
            Task { await store.retry() }
        }
    }

    // MARK: Choices

    func setSort(_ sort: LibrarySort) {
        change { $0.select(sort) }
    }

    func setOrder(_ order: LibrarySortOrder) {
        change { $0.order = order }
    }

    func setLayout(_ layout: LibraryLayout) {
        change { $0.layout = layout }
    }

    /// Filters apply as they change, after a short pause, so tapping several
    /// chips in a row runs one query.
    func setFilters(_ filters: LibraryFilters) {
        guard filters != preferences.filters else { return }
        preferences.filters = filters
        save()
        debounce?.cancel()
        debounce = Task {
            // long enough to cover a quick run of taps, short enough to feel live.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            apply(resultChanged: true)
        }
    }

    func clearFilters() {
        debounce?.cancel()
        change { $0.filters = .none }
    }

    private func change(_ update: (inout LibraryPreferences) -> Void) {
        let before = query
        update(&preferences)
        guard query != before else { return }
        save()
        apply(resultChanged: before?.resultKey != query?.resultKey)
    }

    private func save() {
        guard let selectedID else { return }
        preferenceStore.save(preferences, userID: userID, libraryID: selectedID)
    }

    /// Runs the current query. A change to the matches or their order
    /// starts from the top and counts the letters again. A change of view
    /// alone keeps the count, the letters and the place, since only the art
    /// and cell sizes differ.
    private func apply(resultChanged: Bool) {
        guard let query else { return }
        guard resultChanged else {
            store.restyle(query)
            return
        }
        anchorIndex = 0
        loadLetters()
        queryTask?.cancel()
        queryTask = Task { await store.reset(query) }
    }

    private func loadLetters(first: String? = nil) {
        lettersTask?.cancel()
        letters = nil
        lettersFailed = false
        if first == nil { pendingLetter = nil }
        guard let query, query.sort == .title, supportsNameBounds else { return }
        lettersTask = Task {
            do {
                let index = try await source.libraryLetterIndex(query, first: first)
                guard !Task.isCancelled, self.query?.resultKey == query.resultKey else { return }
                letters = index
                if query.filters == .none, !isPushed { preferenceStore.setHonorsLetters(true, server: server) }
            } catch is LibraryLettersUnavailable {
                guard !Task.isCancelled, self.query?.resultKey == query.resultKey else { return }
                // a filtered library can look like a server that ignores the bounds
                // (every match under one letter), so only an unfiltered one is saved.
                markLettersUnsupported(save: query.filters == .none)
            } catch {
                guard !Task.isCancelled, self.query?.resultKey == query.resultKey else { return }
                lettersFailed = true
                pendingLetter = nil
            }
        }
    }

    /// A touch on the rail before the counts are in. The jump waits for
    /// them, and the counts restart once with this letter's first, so the
    /// wait is one wave of requests, not five.
    func jumpWhenCounted(_ letter: String) {
        let firstTouch = pendingLetter == nil
        pendingLetter = letter
        if firstTouch { loadLetters(first: letter) }
    }

    /// The pending letter, once, for the grid to jump to.
    func takePendingLetter() -> String? {
        defer { pendingLetter = nil }
        return pendingLetter
    }

    /// Leaves the rail out for this server. The grid gives up the lane
    /// once, and with `save`, later visits keep none.
    private func markLettersUnsupported(save: Bool) {
        lettersTask?.cancel()
        supportsNameBounds = false
        letters = nil
        pendingLetter = nil
        if save, !isPushed { preferenceStore.setHonorsLetters(false, server: server) }
    }

    func loadFilterOptions() {
        // box sets have no filters, so there is nothing to ask for.
        guard let selectedID, content.offersFilters else { return }
        let content = content
        optionsTask?.cancel()
        filterOptionsFailed = false
        optionsTask = Task {
            do {
                let options = try await source.libraryFilterOptions(libraryID: selectedID, content: content)
                guard !Task.isCancelled, self.selectedID == selectedID else { return }
                filterOptions = options
                // a saved choice the library no longer has would hide every title.
                let kept = preferences.filters.keeping(options)
                if kept != preferences.filters {
                    preferences.filters = kept
                    save()
                    apply(resultChanged: true)
                }
            } catch {
                guard !Task.isCancelled, self.selectedID == selectedID else { return }
                filterOptionsFailed = true
            }
        }
    }
}
#endif
