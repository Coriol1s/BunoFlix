import NavigatorKit
import SwiftUI

// parity: search.titles
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var displayScale
    @Environment(AppRouter.self) private var router
    @Environment(HapticsService.self) private var haptics
    @ScaledMetric(relativeTo: .body) private var textScale = 1.0

    @State private var store = SearchStore()
    @State private var query = ""
    @State private var searchAttempt = 0
    @State private var lastSearch: SearchRequest?
    @State private var discoveryAttempt = 0
    @State private var finishedDiscovery: DiscoveryRequest?
    @State private var discoveryFailed = false
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @FocusState private var editing: Bool
    #if os(iOS)
    // BunoFlix: Seerr's lists and search results, beside the library's.
    @Environment(SeerrAccount.self) private var seerr: SeerrAccount?
    @State private var hub = SeerrHub.shared
    @State private var requestItem: SeerrMediaItem?
    #endif

    var body: some View {
        let discovery = DiscoveryRequest(revision: model.metadataSettings.titleRevision, attempt: discoveryAttempt)
        let request = SearchRequest(term: term, discoveryRevision: discovery.revision,
                                    service: library.map(ObjectIdentifier.init), attempt: searchAttempt)
        GeometryReader { proxy in
            let layout = SearchLayout(metrics: LayoutMetrics(size: proxy.size), textScale: textScale)
            VStack(spacing: 0) {
                toolbar(layout: layout, phase: phase(for: request))
                    .padding(.top, Spacing.m + windowTopInset)
                    .padding(.bottom, Spacing.xxl)
                    .padding(.horizontal, layout.gutter)
                ScrollView {
                    VStack(alignment: .leading, spacing: Spacing.m) {
                        #if os(iOS)
                        if model.nuvioMode {
                            NuvioSearchRails(term: term, width: layout.cardWidth, gap: layout.gap) { editing = false }
                        }
                        if term.isEmpty, seerr?.session != nil, !model.nuvioMode {
                            VStack(alignment: .leading, spacing: Spacing.xxl) {
                                SeerrRail(title: "Trending series", items: hub.trendingShows(), gutter: 0,
                                          loading: hub.loadingDiscover, width: layout.cardWidth) { open($0) }
                                SeerrRail(title: "Popular shows", items: hub.rails[.popularShows] ?? [], gutter: 0,
                                          width: layout.cardWidth) { open($0) }
                                SeerrRail(title: "Popular movies", items: hub.rails[.popularMovies] ?? [], gutter: 0,
                                          width: layout.cardWidth) { open($0) }
                                SeerrRail(title: "Coming soon", items: hub.rails[.upcomingMovies] ?? [], gutter: 0,
                                          width: layout.cardWidth) { open($0) }
                                SeerrRail(title: "New shows coming", items: hub.rails[.upcomingShows] ?? [], gutter: 0,
                                          width: layout.cardWidth) { open($0) }
                            }
                            .padding(.bottom, Spacing.xl)
                        }
                        if !term.isEmpty, hub.searchTerm == term, !model.nuvioMode {
                            let extra = hub.searchResults.filter { $0.state != .available }
                            SeerrRail(title: "Request from Seerr", items: extra, gutter: 0, width: layout.cardWidth) { open($0) }
                                .padding(.bottom, Spacing.l)
                        }
                        #endif
                        if term.isEmpty {
                            Text(discoveryTitle)
                                .navigatorFont(.sectionTitle)
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityIdentifier("search-discovery-heading")
                        }
                        results(layout: layout, phase: phase(for: request), discoveryReady: finishedDiscovery?.revision == discovery.revision)
                        .task(id: cardTitles.map(\.id)) {
                            // card art for the grid as results arrive, so cards draw composed.
                            let client = model.metadataSettings.client
                            await client.prefetchCardArtwork(cardTitles)
                            guard !Task.isCancelled else { return }
                            // the grid is one long row, so decode the first two screens.
                            await CardArtWarmer.warm(rows: [cardTitles], client: client, cardWidth: layout.cardWidth,
                                                                     scale: displayScale, memory: 24, lookedUp: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, layout.gutter)
                    .padding(.bottom, Spacing.xxl)
                }
                .scrollPosition($scrollPosition)
                .scrollDismissesKeyboard(.immediately)
                .accessibilityIdentifier("search-results")
            }
        }
        #if os(iOS)
        // Mobile pads Search by the window's inset (the status bar) only, so
        // on iPad the heading sits level with the floating tab bar.
        .ignoresSafeArea(.container, edges: .top)
        #endif
        .foregroundStyle(Palette.foreground)
        .background(Palette.background)
        .task(id: discovery) { await loadDiscovery(discovery) }
        #if os(iOS)
        .task(id: seerr?.revision ?? 0) { if !model.nuvioMode { await hub.loadDiscover(seerr) } }
        .task(id: term) { if !model.nuvioMode { await hub.search(seerr, term: term) } }
        .sheet(item: $requestItem) { item in BunoRequestSheet(item: item) }
        #endif
        .task(id: request) {
            guard lastSearch != request else { return }
            await store.search(request.term, metadata: model.metadataSettings.client, library: library)
            if !Task.isCancelled { lastSearch = request }
        }
        .onChange(of: term) { scrollPosition.scrollTo(edge: .top) }
        .onChange(of: router.tab) { _, tab in
            if !tab.isSearch { editing = false }
        }
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        .toolbarVisibility(editing ? .hidden : .automatic, for: .tabBar)
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("search")
    }

    /// Nuvio mode searches without the library.
    private var library: JellyfinService? { model.nuvioMode ? nil : model.service }
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    #if os(iOS)
    private func open(_ item: SeerrMediaItem) {
        editing = false
        requestItem = item
    }
    #endif

    /// The window's top safe area, without the iPad tab bar's inset.
    private var windowTopInset: CGFloat {
        #if os(iOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.keyWindow?.safeAreaInsets.top ?? 0
        #else
        0
        #endif
    }

    private var discoveryTitle: String {
        store.discovery?.name ?? (model.metadataSettings.preferences.provider == .tmdb ? "Trending movies" : "Popular movies")
    }

    private func phase(for request: SearchRequest) -> SearchStore.Phase {
        if request.term.isEmpty { return .idle }
        if store.results.term != request.term { return .loading }
        if lastSearch != request, store.phase == .idle { return .loading }
        return store.phase
    }

    private func toolbar(layout: SearchLayout, phase: SearchStore.Phase) -> some View {
        let toolbarLayout = layout.horizontalToolbar
            ? AnyLayout(HStackLayout(spacing: Spacing.xl))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.l))
        return VStack(alignment: .leading, spacing: Spacing.l) {
            ScreenHeader(title: "Search")
            toolbarLayout {
                field.frame(width: layout.fieldWidth)
                if !term.isEmpty, store.results.term == term, [.results, .empty, .filteredEmpty].contains(store.phase) {
                    filters.frame(width: layout.filterWidth)
                } else if phase == .loading {
                    // A skeleton the filters' own size, so the results grid
                    // does not drop when the filters arrive.
                    filters.frame(width: layout.filterWidth)
                        .hidden()
                        .overlay { Capsule().fill(Palette.skeleton) }
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private var field: some View {
        HStack(spacing: 10) {
            LucideIcon(.search, size: 20)
                .foregroundStyle(Palette.mutedForeground)
            TextField(
                "Search movies and TV shows",
                text: Binding(get: { query }, set: { query = String($0.prefix(300)) }),
                prompt: Text("Search titles").foregroundStyle(Palette.mutedForeground)
            )
            .font(TypeRole.body.size(17).font)
            .focused($editing)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .onSubmit { editing = false }
            .accessibilityIdentifier("search-input")
            if !query.isEmpty {
                Button {
                    haptics.play(.selection)
                    query = ""
                } label: {
                    LucideIcon(.x, size: 22)
                        .foregroundStyle(Palette.mutedForeground)
                        .frame(width: ControlMetrics.minHeight, height: ControlMetrics.minHeight)
                        .contentShape(Rectangle())
                }
                .cardButton()
                .accessibilityLabel("Clear search")
                .accessibilityIdentifier("search-clear")
            }
        }
        .padding(.leading, Spacing.l)
        .padding(.trailing, query.isEmpty ? Spacing.l : Spacing.xs)
        .frame(minHeight: 52)
        .tint(Palette.primary)
        .background {
            Color.clear
                .glassSurface(in: Capsule(), fallback: .fill(Palette.muted))
                .allowsHitTesting(false)
        }
    }

    private var filters: some View {
        #if os(iOS)
        Picker("Result type", selection: Binding(get: { store.filter }, set: { selectFilter($0) })) {
            ForEach(SearchFilter.allCases, id: \.self) { filter in
                filterLabel(filter)
                    .tag(filter)
            }
        }
        .pickerStyle(.segmented)
        .controlSize(.large)
        .frame(minHeight: ControlMetrics.railHeight)
        .accessibilityIdentifier("search-filters")
        #else
        HStack(spacing: Spacing.s) {
            ForEach(SearchFilter.allCases, id: \.self) { filter in
                Button { selectFilter(filter) } label: { filterLabel(filter) }
                    .navigatorButton(store.filter == filter ? .secondary : .outline)
            }
        }
        .accessibilityIdentifier("search-filters")
        #endif
    }

    private func filterLabel(_ filter: SearchFilter) -> some View {
        let label: String
        let count: Int
        switch filter {
        case .all: (label, count) = ("All", store.results.all.count)
        case .movie: (label, count) = ("Movies", store.results.movieCount)
        case .series: (label, count) = ("TV shows", store.results.seriesCount)
        }
        return Text(label)
            .navigatorFont(.control)
            .accessibilityLabel("\(label), \(count) \(count == 1 ? "title" : "titles")")
            .accessibilityIdentifier("search-filter-\(filter.rawValue)")
    }

    private func selectFilter(_ filter: SearchFilter) {
        guard filter != store.filter else { return }
        haptics.play(.selection)
        store.selectFilter(filter)
        scrollPosition.scrollTo(edge: .top)
    }

    /// The titles the grid shows: the results, else the discovery row.
    private var cardTitles: [CatalogTitle] {
        let results = store.results.items(for: store.filter)
        return (results.isEmpty ? store.discovery?.items ?? [] : results).map(\.title)
    }

    @ViewBuilder
    private func results(layout: SearchLayout, phase: SearchStore.Phase, discoveryReady: Bool) -> some View {
        switch phase {
        case .idle:
            if !discoveryReady {
                skeletons(layout: layout, label: "Loading movies", identifier: "search-loading-discovery")
            } else if let discovery = store.discovery, !discovery.items.isEmpty {
                grid(discovery.items, layout: layout)
                if discoveryFailed { discoveryRetry(message: "Could not refresh movies.") }
            } else if discoveryFailed {
                discoveryRetry(message: "Movies are unavailable.")
            } else {
                Text("No movies to show. Search for a title.")
                    .navigatorFont(.caption)
                    .foregroundStyle(Palette.mutedForeground)
            }
        case .results:
            let entries = store.results.items(for: store.filter)
            // While more results arrive, skeleton cards finish the last row
            // and add one more, in the grid itself, so nothing shifts.
            grid(entries, layout: layout,
                 placeholders: store.isSearching ? (layout.columns - entries.count % layout.columns) % layout.columns + layout.columns : 0)
            if store.isSearching {
                Color.clear
                    .frame(height: 0)
                    .accessibilityElement()
                    .accessibilityLabel("Finding more titles")
                    .accessibilityIdentifier("search-loading-more")
            }
        case .loading:
            skeletons(layout: layout, label: "Searching titles", identifier: "search-loading")
        case .failed, .filteredEmpty, .empty:
            emptyState(phase)
        }
    }

    private func discoveryRetry(message: String) -> some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text(message)
                .navigatorFont(.caption)
                .foregroundStyle(Palette.mutedForeground)
            Button("Try again") { discoveryAttempt += 1 }
                .navigatorButton(.secondary)
                .accessibilityIdentifier("search-discovery-retry")
        }
    }

    private func grid(_ entries: [CatalogEntry], layout: SearchLayout, placeholders: Int = 0) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.fixed(layout.cardWidth), spacing: layout.gap, alignment: .topLeading), count: layout.columns),
            alignment: .leading,
            spacing: Spacing.xxl
        ) {
            ForEach(entries) { entry in
                MediaCard(item: entry.title.mediaSummary, width: layout.cardWidth, showType: layout.cardWidth >= 132,
                          titleLines: 2, catalog: entry, onOpen: { editing = false }, artworkTitle: entry.title)
            }
            ForEach(0..<placeholders, id: \.self) { _ in
                PosterCardSkeleton(width: layout.cardWidth)
                    .accessibilityHidden(true)
            }
        }
    }

    /// A full grid of skeleton cards, enough rows to fill the screen, in the
    /// results grid's own columns and spacing, so the cards land in place.
    private func skeletons(layout: SearchLayout, label: String, identifier: String) -> some View {
        grid([], layout: layout, placeholders: layout.columns * layout.skeletonRows)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
    }

    private func emptyState(_ phase: SearchStore.Phase) -> some View {
        let title: String
        let hint: String
        switch phase {
        case .failed: (title, hint) = ("Search is unavailable", "Check your connection and try again.")
        case .filteredEmpty: (title, hint) = ("No results for this type", "Choose another result type.")
        default: (title, hint) = ("No titles found", "Try another title or spelling.")
        }
        return VStack(spacing: Spacing.m) {
            LucideIcon(.search, size: 24)
                .foregroundStyle(Palette.mutedForeground)
                .frame(width: 48, height: 48)
                .background(Palette.muted, in: RoundedRectangle(cornerRadius: Radius.largeButton))
            Text(title)
                .navigatorFont(.sectionTitle)
                .accessibilityAddTraits(.isHeader)
            Text(hint)
                .navigatorFont(.caption)
                .foregroundStyle(Palette.mutedForeground)
                .frame(maxWidth: 320)
            FlowLayout(spacing: Spacing.s) {
                if phase == .failed {
                    Button("Try again") { searchAttempt += 1 }
                        .navigatorButton(.outline)
                        .accessibilityIdentifier("search-retry")
                }
                if phase == .filteredEmpty {
                    Button("Show all types") { selectFilter(.all) }
                        .navigatorButton(.outline)
                        .accessibilityIdentifier("search-show-all")
                }
                Button("Browse titles") {
                    editing = false
                    router.goHome()
                }
                .navigatorButton(.secondary)
                .accessibilityIdentifier("search-browse")
            }
            .padding(.top, Spacing.xs)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, Spacing.s)
        .padding(.vertical, Spacing.xxxl)
        .frame(maxWidth: .infinity, minHeight: 260)
        .accessibilityIdentifier("search-empty-state")
    }

    private func loadDiscovery(_ request: DiscoveryRequest) async {
        guard finishedDiscovery != request else { return }
        do {
            try await store.loadDiscovery(metadata: model.metadataSettings.client)
            try Task.checkCancellation()
            discoveryFailed = false
        } catch {
            guard !Task.isCancelled else { return }
            discoveryFailed = true
        }
        finishedDiscovery = request
    }
}

private struct SearchRequest: Equatable {
    let term: String
    let discoveryRevision: Int
    let service: ObjectIdentifier?
    let attempt: Int
}

private struct DiscoveryRequest: Equatable {
    let revision: Int
    let attempt: Int
}

private struct SearchLayout {
    let metrics: LayoutMetrics
    let textScale: CGFloat

    private var grid: PosterGridLayout { PosterGridLayout(metrics: metrics, textScale: textScale) }
    var gutter: CGFloat { grid.gutter }
    var gap: CGFloat { grid.gap }
    var width: CGFloat { grid.width }
    var columns: Int { grid.columns }
    var cardWidth: CGFloat { grid.cardWidth }

    /// Rows of skeleton cards that fill a screen below the search field.
    var skeletonRows: Int {
        let row = cardWidth * 1.5 + 48 + Spacing.xxl
        return max(3, Int(ceil(metrics.height / row)))
    }

    var horizontalToolbar: Bool { width >= 720 && textScale <= 1.3 }
    var filterWidth: CGFloat {
        if LayoutMetrics.isTV { return 530 }
        if horizontalToolbar { return 320 }
        return min(width, width >= 600 ? 360 * max(1, textScale) : 560)
    }
    var fieldWidth: CGFloat {
        min(560, horizontalToolbar ? width - filterWidth - Spacing.xl : width)
    }
}

extension CatalogTitle {
    var mediaSummary: MediaItem {
        MediaItem(id: id, kind: kind == .movie ? .movie : .series, name: name,
                  overview: overview, year: year, officialRating: certification,
                  communityRating: imdbRating, genres: genres ?? [])
    }
}
