import NavigatorKit
import SwiftUI

/// What the stream page shows: the item that plays, its versions and the
/// identity at the top of the page.
struct StreamRequest: Identifiable {
    let item: MediaItem
    let selection: StreamSelection
    let title: String
    let isMovie: Bool
    let episodeCode: String?
    let episodeTitle: String?
    let facts: TitleFacts.Content
    let synopsis: String?
    /// The synopsis is the show's because the episode has none ("About the show").
    let synopsisIsShow: Bool
    var artwork: ImageRef?
    var providerArtwork: URL?
    let logo: ImageRef?
    let providerLogo: URL?
    /// For the plain logo light mode draws (`PlainLogos`).
    let plainTitle: PlainLogoTitle?
    /// Play opens the player; download saves the chosen file.
    var purpose = Purpose.play
    /// Replaces the server heading, as for a batch of episodes.
    var heading: String?
    /// A line under the heading that explains the choice.
    var note: String?

    enum Purpose { case play, download }

    var id: String { item.id }
    var hasArtwork: Bool { providerArtwork != nil || artwork != nil }
}

extension StreamRequest {
    /// The movie, or the requested episode of the show on screen.
    @MainActor
    init(target: MediaItem, model: TitleModel, selection: StreamSelection) {
        let show = model.item
        let provider = model.usesLibraryMetadata ? nil : model.details?.metadata
        let providerName = provider?.name.trimmingCharacters(in: .whitespacesAndNewlines)
        item = target
        self.selection = selection
        title = providerName?.isEmpty == false ? providerName! : show.name
        isMovie = !model.isSeries
        let showArtwork = show.backdrop ?? show.poster
        let providerHero = provider.flatMap { ArtworkURL.hero($0).first }
        logo = show.logo
        providerLogo = provider?.logo
        plainTitle = model.plainLogoTitle
        guard model.isSeries else {
            artwork = showArtwork
            providerArtwork = providerHero
            episodeCode = nil
            episodeTitle = nil
            facts = TitleFacts.Content(model: model)
            synopsis = model.details?.overview ?? show.overview
            synopsisIsShow = false
            return
        }
        // Play's episode can be in a season other than the one on screen.
        let episode = model.episodesBySeason.values.joined().first { $0.id == target.id }
        // the page is about one episode, so it shows that episode's still
        artwork = episode?.image ?? showArtwork
        let catalog = episode.flatMap(model.catalogEpisode)
        providerArtwork = ArtworkURL.candidates([catalog?.thumbnail], usage: .episode).first ?? providerHero
        let coordinates = episode?.coordinates ?? EpisodeCoordinates(season: target.seasonNumber ?? 0, episode: target.episodeNumber ?? 0)
        episodeCode = coordinates.map { TitleFormat.episodeCode(season: $0.season, episode: $0.episode) }
        episodeTitle = catalog?.name ?? target.name
        var facts = TitleFacts.Content()
        if let day = TitleFormat.day(catalog?.releaseDate) ?? episode?.releaseDate {
            facts.release = TitleFormat.releaseDate(day)
        }
        facts.runtime = TitleFormat.runtime(catalog?.runtimeLabel) ?? target.runtimeMinutes.flatMap { TitleFormat.runtime("\($0)") }
        if let imdb = TitleFormat.rating(catalog?.imdbRating) {
            facts.imdb = imdb
        } else if let rating = TitleFormat.rating(catalog?.rating) {
            facts.rating = (rating, catalog?.ratingSource?.rawValue ?? "Episode")
        }
        facts.certification = model.details?.certification ?? show.officialRating
        self.facts = facts
        let own = (catalog?.overview ?? target.overview)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let own, !own.isEmpty {
            synopsis = own
            synopsisIsShow = false
        } else {
            synopsis = model.details?.overview ?? show.overview
            synopsisIsShow = synopsis != nil
        }
    }
}

// parity: streams.picker
/// The stream (version) page for a title with several files
/// (`mobile/components/details/stream-results-screen.tsx`).
///
/// It covers the title page: on a phone the artwork, the identity, the
/// heading with Refresh and Filters and the cards scroll together under a
/// collapsing header; on a roomy, tall window the identity stays in a
/// column beside the results over the full backdrop. It rises from the
/// bottom while it settles from 94% (260 ms) and sinks back on close
/// (200 ms). A pan from a side edge, or anywhere on the iPad identity,
/// carries it away. Back closes the filter pane first.
struct StreamScreen: View {
    let request: StreamRequest
    let close: () -> Void
    let choose: (StreamRequest, JellyfinMediaSource) -> Void
    /// Saves a version from the touch and hold menu, in play mode.
    var download: ((StreamRequest, JellyfinMediaSource) -> Void)?

    @Environment(AppModel.self) private var app
    #if os(iOS)
    @Environment(DownloadManager.self) private var downloads
    #endif
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Seeded once from the request; Refresh replaces it.
    @State private var selection: StreamSelection
    @State private var filters: Set<String> = []
    @State private var filterPane = false
    @State private var refreshing = false
    @State private var header = TitleHeaderState()
    /// Whether the header's scroll edge effect shows. Kept apart from
    /// `header` so the page body updates only when it changes.
    @State private var scrollEdgeShown = false
    /// The filter page's scroll edge: it shows only once the filters
    /// scroll under the header, so the page has no divider at rest.
    @State private var filterEdgeShown = false
    @State private var logoAnalysis: WordmarkAnalysis?
    private static let space = "stream-content"

    init(request: StreamRequest, close: @escaping () -> Void, choose: @escaping (StreamRequest, JellyfinMediaSource) -> Void,
         download: ((StreamRequest, JellyfinMediaSource) -> Void)? = nil) {
        self.request = request
        self.close = close
        self.choose = choose
        self.download = download
        _selection = State(initialValue: request.selection)
    }

    private var results: [JellyfinMediaSource] { selection.filtered(options: filters) }

    private var logoURL: URL? {
        request.providerLogo ?? request.logo.flatMap { app.service?.imageURL($0, maxWidth: 1280) }
    }

    var body: some View {
        GeometryReader { proxy in
            let page = StreamPageGeometry(proxy: proxy, hasArtwork: request.hasArtwork,
                                          fontScale: TypeRole.body.fontScale(at: dynamicTypeSize), logo: logoAnalysis)
            // The page lays out edge to edge and pads by the insets itself.
            pageBody(page)
                .background(Palette.background)
                #if os(tvOS)
                .onExitCommand(perform: back)
                #endif
                .ignoresSafeArea()
                // on a phone the filters are a page of their own, pushed
                // over the list, so the system swipe back previews the
                // list and closes them. the ipad keeps them in its column.
                .navigationDestination(isPresented: Binding(
                    get: { filterPane && page.columns == nil },
                    set: { if !$0 { filterPane = false } }
                )) { filterPage }
        }
        .background(Palette.background)
        // A pushed page: the system back swipe, swipe down and pinch close
        // it (the zoom from the tapped control). It keeps its own Back and
        // hides the tab bar, which returns as soon as a pop starts.
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        .background { InteractivePopGesture(isEnabled: !filterPane) }
        .background { TabBarHiddenWhileShown() }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { back() }
        .accessibilityIdentifier("stream-selector")
        .task(id: logoURL) {
            guard let logoURL else { return }
            logoAnalysis = ImagePipeline.shared.cachedWordmark(logoURL)
            if logoAnalysis == nil { logoAnalysis = await ImagePipeline.shared.wordmark(for: logoURL) }
        }
        // the top of the list is what most people pick: look those streams
        // up and warm their first bytes while the list is read. filters
        // change the top, so they restart it.
        .task(id: results.prefix(PlaybackPrefetchPolicy.streamCount).map(\.id)) { await prefetchTopStreams() }
    }

    /// Prepares the first streams in the shown order after
    /// `PlaybackPrefetchPolicy.streamDwell`. Download pages skip it.
    private func prefetchTopStreams() async {
        guard request.purpose == .play, let service = app.service,
              PlaybackPrefetch.shared.allowed(by: app.playbackPreferences) else { return }
        let top = results.prefix(PlaybackPrefetchPolicy.streamCount).map(\.id)
        guard !top.isEmpty, (try? await Task.sleep(for: PlaybackPrefetchPolicy.streamDwell)) != nil else { return }
        for id in top {
            PlaybackPrefetch.shared.prepare(request.item, sourceID: id, service: service)
        }
    }

    @ViewBuilder
    private func pageBody(_ page: StreamPageGeometry) -> some View {
        ZStack(alignment: .top) {
            if page.fullBackdrop {
                FullBackdrop(sources: artworkSources(page), identity: request.item.id, columns: page.columns != nil)
            }
            if let columns = page.columns {
                HStack(alignment: .top, spacing: columns.gap) {
                    TabletIdentity(request: request, page: page, logoURL: logoURL)
                        .frame(width: columns.leftWidth)
                    resultsPane(page, columns: columns)
                }
                .padding(.leading, page.insets.leading + columns.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                singleColumn(page)
            }
            // The single column and the filter page carry the header as
            // their scroll view's bar.
            if page.columns != nil {
                toolbar(page)
            }
        }
    }

    // MARK: Phone

    private func singleColumn(_ page: StreamPageGeometry) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                phoneHeader(page)
                if !request.isMovie {
                    VStack(alignment: .leading, spacing: Spacing.m) {
                        TitleFacts(content: request.facts)
                        if request.synopsisIsShow {
                            Text("About the show")
                                .navigatorFont(.caption)
                                .foregroundStyle(Palette.mutedForeground)
                        }
                        if let synopsis = request.synopsis, !synopsis.isEmpty {
                            Synopsis(text: synopsis, identifier: "stream-overview")
                        }
                    }
                    .padding(.horizontal, page.sidePadding)
                    .padding(.bottom, Spacing.xl)
                }
                resultList(columns: false)
                    .padding(.horizontal, page.sidePadding)
            }
            .padding(.bottom, page.insets.bottom + 20)
            .coordinateSpace(.named(Self.space))
            .underHeaderScrollEdge(height: page.toolbar.height)
        }
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
            header.offset = offset
            let shown = header.progress(toolbarHeight: page.toolbar.height).surface > 0
            if shown != scrollEdgeShown { withAnimation(.easeOut(duration: 0.2)) { scrollEdgeShown = shown } }
        }
        .headerScrollEdge(height: page.toolbar.height, shown: scrollEdgeShown) { toolbar(page, filterPane: false) }
        .accessibilityIdentifier("stream-results")
    }

    /// The phone's filter page, pushed over the list. Its header keeps
    /// the collapsed bar with "Filters" as its title.
    private var filterPage: some View {
        GeometryReader { proxy in
            let page = StreamPageGeometry(proxy: proxy, hasArtwork: request.hasArtwork,
                                          fontScale: TypeRole.body.fontScale(at: dynamicTypeSize), logo: logoAnalysis)
            ScrollView {
                filterContent(page, minHeight: page.window.height - page.toolbar.height - 12 - page.insets.bottom - 24)
                    .padding(.top, page.toolbar.height + 12)
                    .padding(.bottom, page.insets.bottom + 24)
                    .padding(.horizontal, page.sidePadding)
                    .underHeaderScrollEdge(height: page.toolbar.height)
            }
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 0 } action: { _, scrolled in
                withAnimation(.easeOut(duration: 0.2)) { filterEdgeShown = scrolled }
            }
            .headerScrollEdge(height: page.toolbar.height, shown: filterEdgeShown) { toolbar(page, filterPane: true) }
            .background(Palette.background)
            .ignoresSafeArea()
        }
        .background(Palette.background)
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        // the bar is hidden, so the swipe back needs the same help the
        // stream page gets. no tab bar helper here: popping this page
        // returns to the list, which keeps the tab bar hidden.
        .background { InteractivePopGesture(isEnabled: true) }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { back() }
        .accessibilityIdentifier("stream-filters")
    }

    private func phoneHeader(_ page: StreamPageGeometry) -> some View {
        let artwork = request.hasArtwork && !page.fullBackdrop
        return StreamLargeTitle(request: request, header: header, page: page, logoURL: logoURL, space: Self.space)
            .padding(.horizontal, page.sidePadding)
            .padding(.top, page.toolbar.height + 12)
            .padding(.bottom, request.isMovie ? 24 : 16)
            .frame(maxWidth: .infinity, minHeight: page.artworkHeight, alignment: .bottom)
            .background(alignment: .top) {
                if artwork {
                    StreamArtworkStage(header: header, sources: artworkSources(page), identity: request.item.id)
                }
            }
    }

    // MARK: iPad

    private func resultsPane(_ page: StreamPageGeometry, columns: StreamLayout.TabletColumns) -> some View {
        let trailing = page.insets.trailing + columns.inset
        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                if filterPane {
                    filterContent(page, minHeight: page.window.height - page.insets.top - 16 - page.insets.bottom - 20)
                        .padding(.top, 8)
                } else {
                    resultList(columns: true)
                }
            }
            .frame(width: columns.rightWidth, alignment: .leading)
            .padding(.trailing, trailing)
            .padding(.top, page.insets.top + 8)
            .padding(.bottom, page.insets.bottom + 20)
        }
        .scrollIndicators(.hidden)
        // The cards start at the column's leading edge, so clipping would
        // cut their glass shadow there.
        .scrollClipDisabled()
        .frame(width: columns.rightWidth + trailing)
        .accessibilityIdentifier("stream-tablet-results")
    }

    // MARK: Shared parts

    private func filterContent(_ page: StreamPageGeometry, minHeight: CGFloat) -> some View {
        StreamFilterPane(
            groups: selection.filterGroups,
            selected: $filters,
            resultCount: results.count,
            contentWidth: page.contentWidth,
            showsHeading: page.columns != nil,
            minHeight: minHeight,
            apply: { setFilterPane(false) }
        )
    }

    /// The server heading, with Refresh and Filters at its trailing edge:
    /// the controls sit on the row of the list they act on, so they take
    /// no row of their own.
    ///
    /// On a phone the controls ride in the header across from Back, where
    /// they stay in reach as the page scrolls. The iPad columns keep them
    /// here, because the header there spans the identity column.
    @ViewBuilder
    private func listHeading(controlsInHeading: Bool) -> some View {
        let title = VStack(alignment: .leading, spacing: Spacing.xxs) {
            Text(request.heading ?? (request.purpose == .download ? "Download from \(selection.serverName)" : selection.serverName))
                .navigatorFont(TypeRole.bodyMedium.face(.bold))
                .foregroundStyle(Palette.foreground)
                .accessibilityAddTraits(.isHeader)
            if let note = request.note {
                Text(note)
                    .navigatorFont(.caption)
                    .foregroundStyle(Palette.mutedForeground)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if controlsInHeading {
            HStack(alignment: .center, spacing: Spacing.s) {
                title.frame(maxWidth: .infinity, alignment: .leading)
                listControls
            }
            // The 40-point glass sits 4 points inside its 48-point row, so
            // this leaves 12 visible points over the first card, the gap
            // between cards.
            .padding(.bottom, Spacing.s)
        } else {
            title.padding(.vertical, Spacing.s)
        }
    }

    /// Refresh, then Filters. On iOS they share one glass capsule, as
    /// neighboring bar buttons do, so the header reads as one control on
    /// each side.
    @ViewBuilder
    private var listControls: some View {
        #if os(tvOS)
        separateControls
        #else
        StreamControlGroup(refreshing: refreshing, filterCount: filters.count, refresh: refresh) {
            setFilterPane(true)
        }
        #endif
    }

    /// Refresh, then Filters: an icon until a filter is on, then the
    /// inverted glass with the count.
    private var separateControls: some View {
        HStack(spacing: filters.isEmpty ? 0 : Spacing.xs) {
            Button(action: refresh) {
                Group {
                    if refreshing {
                        ProgressView()
                    } else {
                        LucideIcon(.refreshCw, size: 18)
                    }
                }
            }
            .glassIconButton(compact: true)
            .disabled(refreshing)
            .accessibilityLabel(refreshing ? "Finding streams" : "Refresh streams")
            .accessibilityIdentifier("stream-refresh")

            FilterButton(count: filters.count) { setFilterPane(true) }
        }
        // The glass sits inside a larger hit area, so the outset lines
        // the visible circle up with the cards' trailing edge.
        .padding(.trailing, -Spacing.xs)
    }

    @ViewBuilder
    private func resultList(columns: Bool) -> some View {
        let results = results
        listHeading(controlsInHeading: columns)
        if results.isEmpty {
            VStack(spacing: 10) {
                LucideIcon(.searchX, size: 30)
                    .foregroundStyle(Palette.mutedForeground)
                Text(filters.isEmpty ? "No streams found" : "No matching streams")
                    .navigatorFont(TypeRole.headline.face(.semibold))
                    .foregroundStyle(Palette.foreground)
                    .multilineTextAlignment(.center)
                Text(filters.isEmpty ? "Your Jellyfin server returned no versions for this title." : "Try a different filter.")
                    .navigatorFont(.caption)
                    .foregroundStyle(Palette.mutedForeground)
                    .multilineTextAlignment(.center)
                if !filters.isEmpty {
                    Button {
                        filters = []
                    } label: {
                        Text("Clear filters")
                            .navigatorFont(TypeRole.notice.face(.semibold))
                    }
                    .pillButton(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 32)
            .padding(.bottom, 24)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(results) { source in
                    #if os(iOS)
                    Group {
                        if request.purpose == .download {
                            // The whole card downloads, so its ring sits
                            // after the size.
                            StreamCard(source: source, hint: "Downloads this file",
                                       downloadPhase: downloadPhase(source)) { select(source) }
                        } else {
                            // A tap plays. Touch and hold offers Play or
                            // Download; once saved, the ring after the size
                            // shows the file.
                            let phase = downloadPhase(source)
                            StreamCard(source: source, downloadPhase: phase == .none ? nil : phase) { select(source) }
                                .menu {
                                    Button("Play", systemImage: "play.fill") { select(source) }
                                    if let download {
                                        Button(phase == .none ? "Download" : phase.label, systemImage: "arrow.down.circle") {
                                            download(request, source)
                                        }
                                        .disabled(phase != .none)
                                    }
                                }
                        }
                    }
                    .padding(.bottom, Spacing.m)
                    #else
                    StreamCard(source: source) { select(source) }
                        .padding(.bottom, Spacing.m)
                    #endif
                }
            }
        }
    }

    private func toolbar(_ page: StreamPageGeometry, filterPane: Bool? = nil) -> some View {
        // the list's header keeps its own state while the filter page
        // pushes over it and pops back.
        let filterPane = filterPane ?? self.filterPane
        return StreamToolbar(
            request: request,
            header: header,
            page: page,
            logoURL: logoURL,
            filterPane: filterPane,
            back: back,
            controls: page.columns == nil && !filterPane ? AnyView(listControls) : nil,
            controlsWidth: StreamControlGroup.width(filterCount: filters.count)
        )
    }

    private func artworkSources(_ page: StreamPageGeometry) -> [URL] {
        let server = app.artworkURL(request.artwork, points: max(page.window.width, page.artworkHeight * 16 / 9), scale: displayScale)
        var sources: [URL] = []
        for url in [request.providerArtwork, server].compactMap({ $0 }) where !sources.contains(url) {
            sources.append(url)
        }
        return sources
    }

    // MARK: Actions

    #if os(iOS)
    private func downloadPhase(_ source: JellyfinMediaSource) -> DownloadPhase {
        DownloadPhase(downloads.records(for: app.downloadAccount).first {
            $0.item.id == request.item.id && $0.mediaSourceID == source.id
        })
    }
    #endif

    private func select(_ source: JellyfinMediaSource) {
        choose(request, source)
    }

    private func setFilterPane(_ open: Bool) {
        if open { filterEdgeShown = false }
        // on a phone the navigation push animates it. the ipad's column
        // cross-fades, where an instant swap read as a blink. opacity
        // only, so it also suits reduce motion.
        withAnimation(.easeOut(duration: 0.25)) {
            filterPane = open
        }
    }

    private func back() {
        if filterPane {
            setFilterPane(false)
        } else {
            close()
        }
    }

    private func refresh() {
        guard let service = app.service, !refreshing else { return }
        refreshing = true
        Task {
            defer { refreshing = false }
            guard let fresh = try? await service.loadMediaSources(for: request.item, reload: true) else { return }
            selection = fresh
            let available = Set(fresh.filterGroups.flatMap { $0.options.map(\.id) })
            filters.formIntersection(available)
        }
    }
}

// MARK: Geometry

/// Sizes for one layout pass of the stream page.
struct StreamPageGeometry {
    let window: CGSize
    let insets: EdgeInsets
    let column: StreamLayout.Column
    let columns: StreamLayout.TabletColumns?
    let fullBackdrop: Bool
    let roomy: Bool
    let contentWidth: CGFloat
    let movieWordmark: CGSize
    let tabletWordmark: CGSize
    let compact: (inset: Double, width: Double, height: Double)
    let fontScale: Double

    var toolbar: ArtworkToolbar { column.toolbar }
    var artworkHeight: CGFloat { column.artworkHeight }
    var sidePadding: CGFloat { insets.leading + column.sidePadding }

    init(proxy: GeometryProxy, hasArtwork: Bool, fontScale: Double, logo: WordmarkAnalysis?) {
        insets = proxy.safeAreaInsets
        window = CGSize(width: proxy.size.width + insets.leading + insets.trailing, height: proxy.size.height + insets.top + insets.bottom)
        self.fontScale = fontScale
        let safeWidth = Double(window.width - insets.leading - insets.trailing)
        let tablet = TitleLayout.isTablet(width: Double(window.width), height: Double(window.height))
        column = StreamLayout.column(safeWidth: safeWidth, height: Double(window.height), topInset: Double(insets.top),
                                     hasArtwork: hasArtwork, fontScale: fontScale, tablet: tablet)
        columns = StreamLayout.tabletColumns(safeWidth: safeWidth, availableHeight: Double(window.height) - column.toolbar.height - Double(insets.bottom),
                                             fontScale: fontScale, tablet: tablet)
        fullBackdrop = tablet && hasArtwork
        roomy = safeWidth >= 720
        contentWidth = columns?.rightWidth ?? column.contentWidth
        movieWordmark = StreamLayout.movieWordmark(contentWidth: Double(contentWidth), roomy: roomy, windowHeight: Double(window.height),
                                                   aspect: logo?.aspect, bounds: logo?.bounds)
        tabletWordmark = StreamLayout.movieWordmark(contentWidth: columns?.leftWidth ?? Double(contentWidth), roomy: true,
                                                    windowHeight: Double(window.height), aspect: logo?.aspect, bounds: logo?.bounds)
        compact = TitleLayout.compactWordmark(safeWidth: safeWidth, gutter: column.gutter, roomy: roomy,
                                              aspect: logo?.aspect, bounds: logo?.bounds, leadingTablet: false)
    }
}

// MARK: Identity

/// The phone identity: the movie wordmark, or the episode code, title and
/// show name. It fades as the compact title takes over.
private struct StreamLargeTitle: View {
    let request: StreamRequest
    let header: TitleHeaderState
    let page: StreamPageGeometry
    let logoURL: URL?
    let space: String

    var body: some View {
        let progress = header.progress(toolbarHeight: page.toolbar.height)
        Group {
            if request.isMovie {
                TitleWordmark(url: logoURL, title: request.title, plainTitle: request.plainTitle, slot: page.movieWordmark, alignment: .bottom,
                              canvasWidth: page.contentWidth, fallbackRole: .detailWordmarkFallback, fallbackColor: Palette.foreground)
                    .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    if let code = request.episodeCode {
                        Text(code)
                            .navigatorFont(TypeRole.metadata.face(.semibold))
                            .foregroundStyle(Palette.mutedForeground)
                    }
                    Text(request.episodeTitle ?? request.title)
                        .navigatorFont(.largeTitle)
                        .foregroundStyle(Palette.foreground)
                        .accessibilityAddTraits(.isHeader)
                    if request.episodeTitle != nil {
                        Text(request.title)
                            .navigatorFont(.body)
                            .foregroundStyle(Palette.mutedForeground)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .opacity(1 - progress.title)
        .accessibilityHidden(progress.title >= 0.5)
        .accessibilityIdentifier("stream-selector-title")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { header.titleFrame = $0 }
    }
}

/// The identity column beside the iPad results: wordmark, episode, facts
/// and as much synopsis as fits.
private struct TabletIdentity: View {
    let request: StreamRequest
    let page: StreamPageGeometry
    let logoURL: URL?

    @State private var titleHeight: CGFloat?

    var body: some View {
        let lines = StreamLayout.tabletSynopsisLines(
            availableHeight: Double(page.window.height) - page.toolbar.height - Double(page.insets.bottom) - 24,
            titleHeight: titleHeight.map(Double.init) ?? Double(page.tabletWordmark.height) + (request.isMovie ? 56 : 160) * max(1, page.fontScale),
            fontScale: page.fontScale, movie: request.isMovie, showsFallbackLabel: request.synopsisIsShow
        )
        VStack(spacing: Spacing.l) {
            VStack(spacing: TitleLayout.identityGap(roomy: true)) {
                TitleWordmark(url: logoURL, title: request.title, plainTitle: request.plainTitle, slot: page.tabletWordmark, alignment: .center,
                              canvasWidth: page.columns.map { $0.leftWidth } ?? page.contentWidth,
                              fallbackRole: .detailWordmarkFallback, fallbackColor: Palette.foreground)
                    .accessibilityIdentifier("stream-selector-title")
                VStack(spacing: Spacing.s) {
                    if !request.isMovie, request.episodeCode != nil || request.episodeTitle != nil {
                        VStack(spacing: Spacing.xs) {
                            if let code = request.episodeCode {
                                Text(code)
                                    .navigatorFont(TypeRole.metadata.face(.semibold))
                                    .foregroundStyle(Palette.foreground)
                            }
                            if let title = request.episodeTitle {
                                Text(title)
                                    .navigatorFont(.streamEpisodeTitle)
                                    .foregroundStyle(Palette.foreground)
                                    .lineLimit(3)
                                    .accessibilityAddTraits(.isHeader)
                            }
                        }
                        .multilineTextAlignment(.center)
                    }
                    TitleFacts(content: request.facts, centered: true)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { titleHeight = $0 }
            if request.synopsisIsShow, lines > 0 {
                Text("About the show")
                    .navigatorFont(.caption)
                    .foregroundStyle(Palette.mutedForeground)
            }
            if let synopsis = request.synopsis, !synopsis.isEmpty, lines > 0 {
                Text(synopsis)
                    .navigatorFont(.synopsis)
                    .foregroundStyle(Palette.foreground)
                    .multilineTextAlignment(.center)
                    .lineLimit(lines)
                    .accessibilityLabel(synopsis)
            }
        }
        .padding(.top, page.toolbar.height)
        .padding(.bottom, page.insets.bottom + 24)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("stream-tablet-identity")
    }
}

// MARK: Artwork

/// The phone header artwork. A pull past the top stretches it, and
/// scrolling up moves it slower than the page, under the fixed fade. Both themes
/// blur it and fade it into the page under the large title, with the same
/// stops. Dark mode darkens the top behind the white status bar and back
/// button. Light mode lays a lighter wash over it from the top instead, so
/// the black status bar text does not sit on a dark band.
private struct StreamArtworkStage: View {
    let header: TitleHeaderState
    let sources: [URL]
    let identity: String

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let pull = max(0, -header.offset)
            let height = proxy.size.height
            ProgressiveArtwork(sources: sources, quality: .full, identity: identity,
                               parallax: reduceMotion ? nil : .fixed(Motion.backdropParallaxOffset(scrolled: header.offset)))
                .frame(width: proxy.size.width, height: height)
                .overlay {
                    LinearGradient(stops: colorScheme == .dark ? Self.darkStops : Self.lightStops, startPoint: .top, endPoint: .bottom)
                }
                .frame(width: proxy.size.width, height: height)
                .clipped()
                .scaleEffect(reduceMotion ? 1 : 1 + pull / max(1, height), anchor: .bottom)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static let darkStops: [Gradient.Stop] = [
        .init(color: .black.opacity(0xA6 / 255), location: 0),
        .init(color: .black.opacity(0x70 / 255), location: 0.12),
        .init(color: .clear, location: 0.46),
        .init(color: Palette.background, location: 0.88),
        .init(color: Palette.background, location: 1),
    ]

    /// The dark stops with a light wash in place of the dark top: it starts
    /// at the top and never clears, so the whole image reads lighter.
    private static let lightStops: [Gradient.Stop] = [
        .init(color: Palette.background.opacity(0.38), location: 0),
        .init(color: Palette.background.opacity(0.24), location: 0.12),
        .init(color: Palette.background.opacity(0.16), location: 0.46),
        .init(color: Palette.background, location: 0.88),
        .init(color: Palette.background, location: 1),
    ]
}

/// The iPad backdrop behind both columns, under a scrim that darkens (or
/// lightens) toward the results.
private struct FullBackdrop: View {
    let sources: [URL]
    let identity: String
    let columns: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        let stops: [Gradient.Stop] = dark
            ? [.init(color: .black.opacity(0xA8 / 255), location: 0), .init(color: .black.opacity(0xC4 / 255), location: 0.35), .init(color: .black.opacity(0xC4 / 255), location: 1)]
            : [.init(color: .white.opacity(0xD2 / 255), location: 0), .init(color: .white.opacity(0xD9 / 255), location: 0.35), .init(color: .white.opacity(0xD9 / 255), location: 1)]
        ProgressiveArtwork(sources: sources, quality: .full, identity: identity)
            .overlay {
                LinearGradient(stops: stops, startPoint: columns ? .leading : .top, endPoint: columns ? .trailing : .bottom)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .accessibilityIdentifier("stream-ipad-backdrop")
    }
}

// MARK: Toolbar

/// Back, the header surface and the compact title. The filter pane keeps
/// the header collapsed with "Filters" as its title.
private struct StreamToolbar: View {
    let request: StreamRequest
    let header: TitleHeaderState
    let page: StreamPageGeometry
    let logoURL: URL?
    let filterPane: Bool
    let back: () -> Void
    /// Refresh and Filters on the trailing edge, on a phone.
    var controls: AnyView?
    /// About how far the controls reach in from the trailing gutter.
    var controlsWidth: Double = 0

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let toolbar = page.toolbar
        let progress = filterPane ? (surface: 1.0, title: 1.0) : header.progress(toolbarHeight: toolbar.height)
        // A movie's collapsed title is its logo. It leads after Back, as a
        // show's text title does, so it never sits off center between Back
        // and the wider control group.
        let movieLogo = request.isMovie && !filterPane
        let surface: Color = page.fullBackdrop
            ? (colorScheme == .dark ? Color(hex: 0x0A0A0A).opacity(0xE0 / 255) : Color.white.opacity(0xF0 / 255))
            : Palette.background
        ZStack(alignment: .topLeading) {
            if page.columns == nil {
                HeaderSurface(color: surface, progress: progress.surface, fade: toolbar.paddingBottom)
            }
            HStack(spacing: Spacing.m) {
                BackControl(identifier: "stream-selector-close", label: filterPane ? "Back to streams" : "Back to title", action: { back() })
                if page.columns == nil && movieLogo {
                    TitleWordmark(url: logoURL, title: request.title, plainTitle: request.plainTitle,
                                  slot: CGSize(width: wordmarkWidth, height: page.compact.height),
                                  alignment: .leading, fallbackRole: TypeRole.bodyMedium.face(.semibold), fallbackColor: Palette.foreground)
                        .opacity(progress.title)
                        .offset(y: reduceMotion ? 0 : 4 * (1 - progress.title))
                        .allowsHitTesting(false)
                        .accessibilityHidden(progress.title < 0.5)
                } else if page.columns == nil {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(filterPane ? "Filters" : request.episodeTitle ?? request.title)
                            .navigatorFont(TypeRole.headline.face(.semibold))
                            .foregroundStyle(Palette.foreground)
                            .lineLimit(1)
                            .accessibilityAddTraits(.isHeader)
                        if !filterPane, let subtitle = request.episodeTitle != nil ? request.title : request.episodeCode {
                            Text(subtitle)
                                .navigatorFont(.caption)
                                .foregroundStyle(Palette.mutedForeground)
                                .lineLimit(1)
                        }
                    }
                    .opacity(progress.title)
                    .offset(y: reduceMotion || filterPane ? 0 : 4 * (1 - progress.title))
                    .allowsHitTesting(false)
                    .accessibilityHidden(progress.title < 0.5)
                }
                if let controls {
                    Spacer(minLength: 0)
                    controls
                }
            }
            .padding(.leading, page.insets.leading + toolbar.backGutter - (ControlMetrics.minHeight - ControlMetrics.compactHeight) / CGFloat(2))
            .padding(.trailing, page.insets.trailing + page.column.gutter)
            .padding(.top, toolbar.paddingTop)
            .frame(height: toolbar.height, alignment: .top)
        }
        // Full width, so Back keeps the leading edge when no surface fills
        // the bar, as in the iPad columns.
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: toolbar.height)
    }

    /// The room for the collapsed logo between Back and the controls.
    private var wordmarkWidth: Double {
        let toolbar = page.toolbar
        let leading = Double(page.insets.leading) + toolbar.backGutter - Double(ControlMetrics.minHeight - ControlMetrics.compactHeight) / 2
            + Double(ControlMetrics.minHeight + Spacing.m)
        // The row's spacing falls on both sides of the spacer before the
        // controls, so the logo keeps at least 24 points from them.
        let trailing = Double(page.insets.trailing) + page.column.gutter + (controls == nil ? 0 : controlsWidth + 2 * Double(Spacing.m))
        return max(1, min(page.compact.width, Double(page.window.width) - leading - trailing))
    }
}

/// The Refresh arrows turn while streams load, instead of giving way to a
/// spinner, so the control keeps its shape. A turn takes 0.8 seconds on a
/// linear clock. When the load ends, the arrows finish the turn they are
/// on and stop upright, so even a fast refresh shows one full turn. With
/// Reduce Motion the arrows dim instead.
private struct RefreshGlyph: View {
    let spinning: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start: Date?
    @State private var stop: Date?

    static let turn: TimeInterval = 0.8

    var body: some View {
        TimelineView(.animation(paused: start == nil)) { context in
            LucideIcon(.refreshCw, size: 18)
                .rotationEffect(.degrees(angle(at: context.date)))
                .opacity(reduceMotion && spinning ? 0.45 : 1)
        }
        .onChange(of: spinning, initial: true) { _, now in
            guard !reduceMotion else { return }
            if now {
                if start == nil { start = .now }
                stop = nil
            } else if let start {
                let turns = (Date.now.timeIntervalSince(start) / Self.turn).rounded(.up)
                let end = start.addingTimeInterval(max(1, turns) * Self.turn)
                stop = end
                Task {
                    try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
                    if stop == end {
                        self.start = nil
                        self.stop = nil
                    }
                }
            }
        }
    }

    private func angle(at date: Date) -> Double {
        guard let start else { return 0 }
        let now = min(date, stop ?? date)
        return now.timeIntervalSince(start) / Self.turn * 360
    }
}

/// Refresh and Filters in one compact glass capsule. With filters on, the
/// count follows the Filters icon.
private struct StreamControlGroup: View {
    let refreshing: Bool
    let filterCount: Int
    let refresh: () -> Void
    let openFilters: () -> Void

    @Environment(HapticsService.self) private var haptics

    static let segment: Double = 44
    static let inset: Double = 2

    /// About how wide the capsule is, to keep the centered logo clear.
    static func width(filterCount: Int) -> Double {
        2 * inset + 2 * segment + (filterCount > 0 ? 18 : 0)
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                haptics.play(.selection)
                refresh()
            } label: {
                RefreshGlyph(spinning: refreshing)
                    .frame(width: Self.segment, height: ControlMetrics.compactHeight)
                .contentShape(Rectangle())
            }
            .disabled(refreshing)
            .accessibilityLabel(refreshing ? "Finding streams" : "Refresh streams")
            .accessibilityIdentifier("stream-refresh")

            Button {
                haptics.play(.selection)
                openFilters()
            } label: {
                HStack(spacing: Spacing.xs) {
                    LucideIcon(.slidersHorizontal, size: 18)
                    if filterCount > 0 {
                        Text("\(filterCount)")
                            .navigatorFont(.control)
                            .monospacedDigit()
                    }
                }
                .frame(minWidth: Self.segment, minHeight: ControlMetrics.compactHeight)
                .padding(.trailing, filterCount > 0 ? Spacing.xs : 0)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(filterCount > 0 ? "Filters, \(filterCount) selected" : "Filters")
            .accessibilityAddTraits(filterCount > 0 ? .isSelected : [])
            .accessibilityIdentifier("stream-quality-filter")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.foreground)
        .padding(.horizontal, Self.inset)
        .glassSurface(in: Capsule(), interactive: true)
        // The 40-point glass keeps a 48-point row, like Back.
        .frame(height: ControlMetrics.minHeight)
    }
}

/// Filters: a compact glass icon, or the inverted glass capsule with the
/// number of filters on.
private struct FilterButton: View {
    let count: Int
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(HapticsService.self) private var haptics

    var body: some View {
        if count == 0 {
            Button {
                haptics.play(.selection)
                action()
            } label: {
                LucideIcon(.slidersHorizontal, size: 18)
            }
            .glassIconButton(compact: true)
            .accessibilityLabel("Filters")
            .accessibilityIdentifier("stream-quality-filter")
        } else {
            let colors = Palette.Action.colors(for: colorScheme)
            Button {
                haptics.play(.selection)
                action()
            } label: {
                HStack(spacing: 6) {
                    LucideIcon(.slidersHorizontal, size: 18)
                    Text("\(count)")
                        .navigatorFont(.control)
                        .monospacedDigit()
                }
                .foregroundStyle(colors.label)
                .padding(.horizontal, Spacing.m)
                .frame(height: ControlMetrics.compactHeight)
                .contentShape(Capsule())
                .glassSurface(in: Capsule(), tint: colors.fill, interactive: true, appearance: colors.glassScheme, fallback: .fill(colors.fill))
                .frame(height: ControlMetrics.minHeight)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Filters, \(count) selected")
            .accessibilityAddTraits(.isSelected)
            .accessibilityIdentifier("stream-quality-filter")
        }
    }
}
