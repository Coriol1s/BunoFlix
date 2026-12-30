import NavigatorKit
import NuvioKit
import SwiftUI

// parity: ask.page-context
// parity: title.page
/// A movie or show page (`mobile/components/details/media-detail-screen.tsx`).
///
/// The backdrop runs under the status bar with progressive blur and the
/// theme scrim; the wordmark sits at its foot. Below come the facts, Play
/// with Shuffle and Like, the synopsis and credits, then for shows the
/// season menu and episode rail, the cast, related titles and networks.
/// A floating header keeps Back in reach and fades in a compact title once
/// the wordmark scrolls under it.
///
/// The episode route opens the same page with that episode's season shown
/// and the episode selected for Play.
///
/// A catalog title (signed out, or not in the library) gets the same page
/// from Cinemeta or TMDB, as on mobile. Signed out, Play and the episode
/// cards offer sign in.
struct TitleScreen: View {
    let item: MediaItem
    var episode: EpisodeCoordinates?
    /// What Play can do on a catalog page. nil for a library title.
    var access: CatalogAccess?
    /// Nuvio mode: the library's own copy of a catalog title.
    var libraryItem: MediaItem?
    /// Checks the library again after a failed check.
    var retry: () -> Void = {}
    /// The art the tapped hero or card already shows. It wins over the
    /// details' art, so the page never redraws it.
    var artwork: TitleArtwork?
    /// Reports the logo the page shows, so a page that replaces it can keep it.
    var onLogo: ((URL?) -> Void)?

    @Environment(AppModel.self) private var app
    @Environment(AppRouter.self) private var router
    // a regular width ipad shows the floating tab bar, whose row back joins.
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(PlaybackController.self) private var playback
    @Environment(MetadataSettings.self) private var metadataSettings: MetadataSettings?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale

    @State private var model: TitleModel
    @State private var nuvio = NuvioStore.shared
    @State private var modes = AppModeStore.shared
    @State private var header = TitleHeaderState()
    /// Whether the header's scroll edge effect shows. Kept apart from
    /// `header` so the page body updates only when it changes.
    @State private var scrollEdgeShown = false
    /// The metadata revision the page opened with. The handed-over artwork
    /// came from that source, so a later Settings change drops it.
    @State private var openedRevision: Int?
    @State private var streams: StreamRequest?
    /// The button or card the stream page zooms out of and back into.
    @State private var streamSource: String?
    /// The top inset from before the stream page opened. The stream page
    /// hides the tab bar, which removes the iPad bar's inset; holding the
    /// old value keeps the title page under it from shifting.
    @State private var openTopInset: CGFloat = 0
    @State private var resolving = false
    /// The control that started the current version lookup.
    @State private var resolvingSource: String?
    @State private var playError: String?
    @State private var logoAnalysis: WordmarkAnalysis?
    @State private var showsSignIn = false
    #if os(iOS)
    @State private var downloadState = TitleDownloadState()
    @Environment(DownloadManager.self) private var downloads
    @Environment(HapticsService.self) private var haptics
    @State private var seerrTitle = SeerrTitleModel()
    @Environment(SeerrAccount.self) private var seerr: SeerrAccount?
    @Environment(\.scenePhase) private var scenePhase
    @State private var sonarrPickerTVDB: Int?
    @State private var sonarrResolving = false
    @State private var rights = BunoAdminAPI.Rights()
    @State private var adminTarget: BunoAdminTarget?
    @State private var deleting: BunoAdminTarget?
    @State private var deleteRunning = false
    @State private var adminMessage: String?
    #endif
    /// A match, edit or new artwork was saved while the page is open, so the
    /// art handed over by the card is out of date.
    @State private var adminChanged = false

    init(item: MediaItem, episode: EpisodeCoordinates? = nil, artwork: TitleArtwork? = nil) {
        self.item = item
        self.episode = episode
        self.artwork = artwork
        _model = State(initialValue: TitleModel(summary: item, episode: episode))
    }

    /// A catalog title's page.
    init(catalog: CatalogEntry, access: CatalogAccess, artwork: TitleArtwork? = nil, libraryItem: MediaItem? = nil,
         onLogo: ((URL?) -> Void)? = nil, retry: @escaping () -> Void) {
        self.libraryItem = libraryItem
        item = catalog.title.mediaSummary
        self.access = access
        self.artwork = artwork
        self.onLogo = onLogo
        self.retry = retry
        _model = State(initialValue: TitleModel(summary: catalog.title.mediaSummary, catalog: catalog, nuvio: access == .nuvio))
    }

    private var metadata: MetadataClient { metadataSettings?.client ?? MetadataClient() }

    private func titleToolbar(_ page: TitlePageGeometry) -> TitleToolbar {
        TitleToolbar(
            header: header,
            page: page,
            title: model.item.name,
            logoURL: logoURL,
            plainTitle: plainLogoTitle,
            waitsForPlainTitle: plainLogoTitle == nil && model.isLoadingDetails,
            back: { dismiss() }
        )
    }

    #if os(iOS)
    private var endEdges: Edge.Set { [.top, .bottom] }
    private func endClearance(_ metrics: LayoutMetrics, _ proxy: GeometryProxy) -> CGFloat {
        metrics.endClearance(bottomInset: proxy.safeAreaInsets.bottom)
    }
    #else
    // tvos has no tab bar at the bottom; keep the system inset.
    private var endEdges: Edge.Set { .top }
    private func endClearance(_ metrics: LayoutMetrics, _ proxy: GeometryProxy) -> CGFloat { Spacing.xxl }
    #endif

    /// The window's top safe area (the status bar), without the inset the
    /// iPad floating tab bar adds. Back moves into the tab bar's row.
    private var windowTopInset: CGFloat? { Self.windowTopInset }

    /// The key window's top safe area, shared with the downloaded title page.
    static var windowTopInset: CGFloat? {
        #if os(iOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.keyWindow?.safeAreaInsets.top
        #else
        nil
        #endif
    }

    private var trackedTMDB: Int? { model.tmdbID ?? artwork?.tmdbID }

    private var mainGeometry: some View {
        GeometryReader { proxy in
            let metrics = LayoutMetrics(container: proxy)
            let topInset = streams == nil ? proxy.safeAreaInsets.top : openTopInset
            let page = TitlePageGeometry(metrics: metrics, topInset: topInset, windowTopInset: windowTopInset,
                                         tabBarOnTop: sizeClass == .regular, logo: logoAnalysis)
            ZStack(alignment: .top) {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        hero(page)
                        // same clearance as home, so the last rail never
                        // ends under the tab bar.
                        details(page)
                            .padding(.bottom, endClearance(metrics, proxy))
                    }
                    .coordinateSpace(.named(TitleHeaderState.space))
                    .underHeaderScrollEdge(height: page.toolbar.height)
                }
                .scrollIndicators(.hidden)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
                    header.offset = offset
                    let shown = header.progress(toolbarHeight: page.toolbar.height).surface > 0
                    if shown != scrollEdgeShown { withAnimation(.easeOut(duration: 0.2)) { scrollEdgeShown = shown } }
                }
                .accessibilityIdentifier("title-scroll")
                .headerScrollEdge(height: page.toolbar.height, shown: scrollEdgeShown) {
                    titleToolbar(page)
                }
                // runs under the bottom bars too; the padding above clears
                // them.
                .ignoresSafeArea(edges: endEdges)

            }
            .sheet(isPresented: $showsSignIn) {
                #if os(iOS)
                // As Home: a dialog on wide windows and a drawer on phones.
                SignInView(presentation: metrics.isRoomy ? .dialog : .sheet)
                #else
                SignInView()
                #endif
            }
        }
    }

    var body: some View {
        withAdmin(withDataHandlers(withIOSHandlers(mainGeometry.background(Palette.background))))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("title-\(item.id)")
    }

    private func withIOSHandlers<V: View>(_ content: V) -> some View {
        #if os(iOS)
        content
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { top in
                if streams == nil { openTopInset = top }
            }
            .toolbar(.hidden, for: .navigationBar)
            .background { InteractivePopGesture(isEnabled: true) }
            // Ask Buno uses this title while it is on screen.
            .askContext(AskContext(page: model))
            .onChange(of: trackedTMDB, initial: true) { _, tmdb in
                guard let tmdb else { return }
                let kindKey = model.isSeries ? "tv" : "movie"
                BunoTaste.shared.recordOpen("\(kindKey):\(tmdb)")
            }
            .onChange(of: downloadState.versionChoice?.id) {
                guard let choice = downloadState.versionChoice else { return }
                downloadState.versionChoice = nil
                var request = StreamRequest(target: choice.item, model: model, selection: choice.selection)
                request.purpose = .download
                streamSource = choice.zoomSource
                streams = request
            }
            .onChange(of: downloadState.batch) {
                guard let scope = downloadState.batch else { return }
                downloadState.batch = nil
                guard let account = app.downloadAccount, let service = app.service else { return }
                downloadState.episodes.start(scope, series: model.item, account: account, anchor: model.playTarget?.id,
                                             service: service, metadata: metadata, downloads: downloads, haptics: haptics,
                                             state: downloadState)
            }
            .onChange(of: downloadState.episodes.choice?.id) {
                guard let choice = downloadState.episodes.choice else { return }
                downloadState.episodes.choice = nil
                var request = StreamRequest(target: choice.item, model: model, selection: choice.selection)
                request.purpose = .download
                request.heading = choice.heading
                request.note = choice.note
                request.artwork = model.item.backdrop ?? model.item.poster
                request.providerArtwork = model.usesLibraryMetadata ? nil : model.details?.metadata.flatMap { ArtworkURL.hero($0).first }
                streamSource = StreamZoom.download
                streams = request
            }
            .onChange(of: streams?.id) { old, new in
                if new == nil, let old, downloadState.episodes.awaiting == old {
                    downloadState.episodes.cancelChoice()
                }
            }
            .alert("Could not download", isPresented: Binding(
                get: { downloadState.errorMessage != nil },
                set: { if !$0 { downloadState.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { downloadState.errorMessage = nil }
            } message: {
                Text(downloadState.errorMessage ?? "")
            }
            .task(id: seerrRefresh) {
                guard seerrRefresh.active, let type = seerrType else { return }
                await seerrTitle.refresh(account: seerr, metadata: metadata, title: seerrLookup, type: type)
            }
        #else
        content
        #endif
    }

    private func withDataHandlers<V: View>(_ content: V) -> some View {
        content
            .navigationDestination(isPresented: streamsShown) {
                if let streams { streamPage(streams) }
            }
            .task(id: "\(item.id)-\(metadataSettings?.titleRevision ?? 0)") {
                if model.isCatalog {
                    await model.loadCatalog(metadata: metadata)
                    return
                }
                guard let service = app.service else { return }
                await model.load(service: service, metadata: metadata)
                #if os(iOS)
                // nothing came: try again over new connections instead of leaving the page empty.
                for wait in [1, 4] where model.loadedDetails == nil && !Task.isCancelled {
                    await BunoNetwork.shared.recover()
                    try? await Task.sleep(for: .seconds(wait))
                    guard !Task.isCancelled, let service = app.service else { return }
                    await model.load(service: service, metadata: metadata)
                }
                #endif
            }
            .onChange(of: app.phase) {
                if app.phase == .signedIn { showsSignIn = false }
            }
            .onChange(of: nuvio.watchRevision) { model.refreshNuvio() }
            .onChange(of: app.watchProgressRevision) {
                guard !model.isCatalog, let service = app.service else { return }
                model.selectedEpisode = nil
                Task { await model.load(service: service, metadata: metadata, warmOnly: true) }
            }
            .onAppear {
                if openedRevision == nil { openedRevision = metadataSettings?.titleRevision ?? 0 }
            }
            .onChange(of: logoURL, initial: true) { onLogo?(logoURL) }
            .task(id: logoURL) {
                guard let logoURL else { return }
                logoAnalysis = ImagePipeline.shared.cachedWordmark(logoURL)
                if logoAnalysis == nil { logoAnalysis = await ImagePipeline.shared.wordmark(for: logoURL) }
            }
            .task(id: "\(model.playTarget?.id ?? "")|\(playback.request == nil)") { await prefetchPlayTarget() }
    }

    /// Starts Play's lookup after the page has been open for
    /// `PlaybackPrefetchPolicy.titleDwell`. Leaving sooner cancels it.
    private func prefetchPlayTarget() async {
        guard access == nil, playback.request == nil, let target = model.playTarget, let service = app.service,
              PlaybackPrefetch.shared.allowed(by: app.playbackPreferences) else { return }
        guard (try? await Task.sleep(for: PlaybackPrefetchPolicy.titleDwell)) != nil else { return }
        PlaybackPrefetch.shared.prepare(target, sourceID: nil, service: service)
    }

    /// The handed-over logo, then the metadata source's (Cinemeta or TMDB,
    /// as Settings chooses), then the server's, as mobile merges the
    /// provider's title over the library summary.
    private var logoURL: URL? {
        Self.logoURL(artwork: handedArtwork, details: model.details, item: model.item, service: app.service)
    }

    /// The hero's or card's artwork while the metadata source is the one the
    /// page opened with. After Settings changes it, the page draws the new
    /// source's logo and backdrop instead.
    private var handedArtwork: TitleArtwork? {
        if adminChanged || BunoServerCopy.shared.ownsPage(model.summary.id) { return nil }
        guard let openedRevision, openedRevision != metadataSettings?.titleRevision ?? 0 else { return artwork }
        return nil
    }

    /// The page's logo. `TitlePrefetch` loads the same one ahead of time.
    static func logoURL(artwork: TitleArtwork?, details: TitleDetails?, item: MediaItem, service: JellyfinService?) -> URL? {
        artwork?.logo ?? details?.metadata?.logo ?? item.logo.flatMap { service?.imageURL($0, maxWidth: 1280) }
    }

    /// The title's identity for its light-mode plain logo: the hero's or
    /// card's first, so the page draws that logo from its first frame, then
    /// the details'.
    private var plainLogoTitle: PlainLogoTitle? {
        PlainLogoTitle(kind: model.isSeries ? .series : .movie, imdbID: artwork?.imdbID, tmdbID: artwork?.tmdbID)
            ?? model.plainLogoTitle
    }

    /// The page's backdrop for a header `pixels` wide. `TitlePrefetch` loads
    /// the same one ahead of time.
    static func backdropURL(artwork: TitleArtwork?, details: TitleDetails?, item: MediaItem,
                            service: JellyfinService?, pixels: CGFloat) -> URL? {
        let backdrop = item.backdrop ?? item.poster
        return artwork?.backdrop
            ?? details?.metadata?.backdrop
            ?? backdrop.flatMap { service?.imageURL($0, maxWidth: ArtworkSize.tier(forPixels: pixels)) }
            ?? details?.metadata?.poster
    }

    /// The handed-over backdrop, then the metadata source's, then the server's
    /// backdrop or poster, then the catalog poster: the order of `backdropURL`,
    /// with every later choice kept as a fallback. A handed-over Metahub
    /// backdrop asks for the original size, which Metahub does not have for
    /// many new titles (a 404), so the page moves on to the metadata
    /// source's backdrop, then the server's art.
    private func backdropSources(_ page: TitlePageGeometry) -> [URL] {
        let pixels = max(page.metrics.width, page.artworkHeight * 16 / 9) * displayScale
        let backdrop = model.item.backdrop ?? model.item.poster
        let candidates = [
            handedArtwork?.backdrop,
            model.details?.metadata?.backdrop,
            backdrop.flatMap { app.service?.imageURL($0, maxWidth: ArtworkSize.tier(forPixels: pixels)) },
            model.details?.metadata?.poster,
        ].compactMap { $0 }
        var seen = Set<URL>()
        return candidates.filter { seen.insert($0).inserted }
    }

    // MARK: Hero

    private func hero(_ page: TitlePageGeometry) -> some View {
        TitleIdentity(
            header: header,
            url: logoURL,
            title: model.item.name,
            plainTitle: plainLogoTitle,
            waitsForPlainTitle: plainLogoTitle == nil && model.isLoadingDetails,
            // No text title while the details may still bring a logo.
            waitsForLogo: logoURL == nil && model.isLoadingDetails,
            page: page
        )
        .padding(.top, page.topInset + 48)
        .padding(.bottom, page.identityGap)
        .frame(maxWidth: .infinity, minHeight: page.artworkHeight, alignment: .bottom)
        .background(alignment: .top) {
            TitleBackdrop(
                header: header,
                sources: backdropSources(page),
                identity: model.item.id,
                height: page.artworkHeight + page.overlap - 4
            )
        }
        .overlay(alignment: .bottom) {
            // Hides the seam where the artwork's fade meets the page.
            Palette.background
                .frame(height: 5)
                .offset(y: page.overlap)
                .allowsHitTesting(false)
        }
        .zIndex(-1)
    }

    // MARK: Details

    private func details(_ page: TitlePageGeometry) -> some View {
        let metrics = page.metrics
        let roomy = page.roomy
        return VStack(alignment: .leading, spacing: roomy ? 32 : 20) {
            VStack(alignment: roomy ? .leading : .center, spacing: 20) {
                // The Home hero's line under the logo, so the title keeps the
                // same identity from the hero to its page. It sits the hero's
                // gap under the logo, closer than the facts sit under it, so
                // it reads with the logo.
                VStack(alignment: roomy ? .leading : .center, spacing: Spacing.l) {
                    MetadataLine(parts: identityLine, role: roomy ? .metadataWide : .metadata,
                                 alignment: roomy ? .leading : .center)
                        .padding(.top, metrics.heroIdentityGap - page.identityGap)
                    TitleFacts(content: .init(model: model), centered: !roomy)
                }
                .frame(maxWidth: .infinity, alignment: roomy ? .leading : .center)
                actions
                .frame(maxWidth: TitleLayout.actionsMaxWidth(roomy: roomy).map { CGFloat($0) })
                if let playError {
                    Text(playError)
                        .navigatorFont(.notice)
                        .foregroundStyle(Palette.destructive)
                }
                if let overview = model.details?.overview ?? model.item.overview, !overview.isEmpty {
                    Synopsis(text: overview)
                } else if model.isLoadingDetails {
                    ProgressView()
                        .tint(Palette.mutedForeground)
                        .accessibilityLabel("Loading title details")
                } else {
                    Synopsis(text: "No description is available.")
                }
                credits(width: page.bodyWidth)
            }
            .frame(maxWidth: TitleLayout.contentMaxWidth(roomy: roomy).map { CGFloat($0) }, alignment: roomy ? .leading : .center)
            .frame(maxWidth: .infinity, alignment: roomy ? .leading : .center)
            .padding(.horizontal, metrics.gutter)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("title-content")

            if model.isSeries, !model.seasons.isEmpty {
                episodeRail(metrics: metrics)
            }
            if let cast = model.details?.cast, !cast.isEmpty {
                CastRail(people: cast, metrics: metrics)
            }
            // the movie's collection, then titles like it, as on the web app.
            if let collection = model.collection {
                CollectionRail(collection: collection, metrics: metrics)
            }
            if !model.related.isEmpty {
                RelatedRail(items: model.related, metrics: metrics)
            } else if !model.relatedCatalog.isEmpty {
                RelatedRail(catalog: model.relatedCatalog, metrics: metrics)
            }
            if model.isSeries, let networks = model.details?.networks, !networks.isEmpty {
                NetworkCredits(networks: networks, metrics: metrics)
            }
        }
    }

    /// The media type and up to two genres, as on the Home hero.
    private var identityLine: [String] {
        var item = model.item
        if let genres = model.details?.genres, !genres.isEmpty { item.genres = genres }
        return HeroPresentation.metadata(for: item, rating: false)
    }

    @ViewBuilder
    private func credits(width: CGFloat) -> some View {
        let crew = model.details?.crew ?? []
        let creators = Self.names(crew, credit: "Creator")
        let directors = Self.names(crew, credit: "Director")
        let writers = Self.names(crew, credit: "Writer")
        if !creators.isEmpty || !directors.isEmpty || !writers.isEmpty {
            // A short credits block reads with the synopsis above it, so it
            // sits 12 points under it, not the section's 20.
            TitleCredits(creators: creators, directors: directors, writers: writers, width: width)
                .padding(.top, -Spacing.s)
        }
    }

    /// Unique names for one credit; the downloaded title page shares it.
    static func names(_ people: [TitlePerson], credit: String) -> [String] {
        var seen = Set<String>()
        return people.filter { $0.credit == credit }.map(\.name).filter { seen.insert($0.lowercased()).inserted }
    }

    private var actions: some View {
        let episode = model.playEpisode
        let resume = model.resumeSeconds
        let verb = resume == nil ? "Play" : "Resume"
        // A started title shows its progress and time left instead of the
        // resume time.
        let progress = access == .unknown ? nil : model.resumeProgress
        let detail: String? = if let episode, progress != nil {
            // The button shows only the bar and time; VoiceOver reads this.
            "S\(episode.coordinates.season) E\(episode.coordinates.episode)"
        } else if let episode {
            TitleFormat.episodeCode(season: episode.coordinates.season, episode: episode.coordinates.episode)
        } else if let resume, progress == nil {
            "from \(TitleFormat.playbackTime(seconds: resume))"
        } else { nil }
        return TitleActions(
            verb: access == .unknown ? "Try again" : verb,
            detail: access == .unknown ? nil : detail,
            isLoading: (resolving && resolvingSource != StreamZoom.play) || access == .checking,
            canPlay: model.playTarget != nil || access == .signedOut || access == .unknown,
            showsShuffle: model.isSeries,
            canShuffle: !model.seasonEpisodes.isEmpty,
            liked: model.liked,
            progress: progress,
            watched: model.canMarkWatched ? model.isWatched : nil,
            missing: access == .missing,
            play: { request(model.playTarget, from: StreamZoom.play, intent: access == nil || access == .nuvio ? .playDefault : .automatic) },
            shuffle: shuffle,
            like: model.toggleLike,
            toggleWatched: toggleWatched,
            chooseStream: access == nil || access == .nuvio ? { request(model.playTarget, from: StreamZoom.play, intent: .choose) } : nil,
            isChoosing: resolving && resolvingSource == StreamZoom.play,
            secondary: downloadAction,
            // a missing title's pill; a library show asks for more seasons from the season header
            request: access == .missing ? requestAction : nil,
            admin: adminMenu,
            nuvio: access == .nuvio,
            other: otherSource
        )
    }

    /// Another place to play from: the library while in Nuvio mode, the
    /// addons while in BunoFlix.
    private var otherSource: (title: String, symbol: String, open: () -> Void)? {
        #if os(iOS)
        if access == .nuvio {
            guard let libraryItem else { return nil }
            if libraryItem.kind == .movie {
                return (title: "Play from library", symbol: "server.rack", open: { router.open(.player(libraryItem, artwork: handedArtwork)) })
            }
            return (title: "Open in library", symbol: "server.rack", open: { router.open(.series(libraryItem), artwork: handedArtwork) })
        }
        guard modes.offersSources, let title = addonTitle else { return nil }
        return (title: "Other sources", symbol: "puzzlepiece.extension", open: {
            guard let item = model.playTarget else { return }
            playback.play(title, item: item, artwork: sourceArtwork, startSeconds: model.resumeSeconds, choosing: true)
        })
        #else
        return nil
        #endif
    }

    /// What Play starts, as addons name it: by the title's IMDb ID.
    private var addonTitle: NuvioTitle? {
        let catalogID = model.catalog.map(\.title.id)
        guard let target = model.playTarget,
              let id = [catalogID, model.details?.imdbID, model.details?.metadata?.id].compactMap({ $0 }).first(where: AddonTitles.isIMDb)
        else { return nil }
        guard model.isSeries else { return NuvioTitle(contentID: id, isMovie: true, name: model.item.name, tmdbID: model.tmdbID) }
        guard let season = target.seasonNumber, let episode = target.episodeNumber else { return nil }
        return NuvioTitle(contentID: id, isMovie: false, name: model.item.name, videoID: "\(id):\(season):\(episode)",
                          season: season, episode: episode, tmdbID: model.tmdbID)
    }

    /// The page's backdrop and logo, for the player's loading screen.
    private var sourceArtwork: PlayerArtwork {
        handedArtwork ?? PlayerArtwork(backdrop: model.details?.metadata?.backdrop, logo: logoURL)
    }

    // MARK: Admin

    #if os(iOS)
    private var titleTarget: BunoAdminTarget {
        BunoAdminTarget(itemID: model.summary.id, name: model.item.name, kind: model.summary.kind)
    }

    private func openTool(_ tool: BunoAdminTarget.Tool, _ target: BunoAdminTarget) {
        haptics.play(.selection)
        var target = target
        target.tool = tool
        adminTarget = target
    }

    /// Identify, edit, artwork and delete, for accounts that may.
    private var adminMenu: AnyView? {
        guard access == nil, !model.isCatalog, app.service != nil, rights.any else { return nil }
        return AnyView(
            Menu {
                if rights.admin {
                    Button("Identify", systemImage: "magnifyingglass") { openTool(.identify, titleTarget) }
                    Button("Edit metadata", systemImage: "square.and.pencil") { openTool(.edit, titleTarget) }
                    Button("Change artwork", systemImage: "photo") { openTool(.artwork, titleTarget) }
                }
                if rights.delete {
                    Divider()
                    Button(role: .destructive) { deleting = titleTarget } label: {
                        DestructiveMenuLabel("Delete from server", systemImage: "trash")
                    }
                }
            } label: {
                if deleteRunning {
                    ProgressView()
                } else {
                    Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold))
                }
            }
            .menuStyle(.button)
            .glassIconButton()
            .menuOrder(.fixed)
            .disabled(deleteRunning)
            .accessibilityLabel("Admin controls")
            .accessibilityIdentifier("title-admin")
        )
    }

    private func episodeAdmin(_ episode: SeriesEpisode) -> BunoEpisodeAdmin? {
        guard rights.any else { return nil }
        let code = "S\(episode.coordinates.season) E\(episode.coordinates.episode)"
        let target = BunoAdminTarget(itemID: episode.item.id, name: "\(code) · \(episode.item.name)", kind: .episode)
        return BunoEpisodeAdmin(
            edit: rights.admin ? { openTool(.edit, target) } : nil,
            artwork: rights.admin ? { openTool(.artwork, target) } : nil,
            delete: rights.delete ? { deleting = target } : nil
        )
    }

    /// Reloads the page and Home after a change on the server.
    private func reloadAfterAdmin(_ tool: BunoAdminTarget.Tool, _ target: BunoAdminTarget) {
        if tool == .identify { BunoServerCopy.shared.clear(target.itemID) }
        if target.itemID == model.summary.id { adminChanged = true }
        guard let service = app.service else { return }
        Task {
            await model.load(service: service, metadata: metadata)
            await app.homeStore.refresh()
        }
    }

    private func delete(_ target: BunoAdminTarget) {
        guard let jellyfin = app.buno else { return }
        deleteRunning = true
        Task {
            defer { deleteRunning = false }
            do {
                try await BunoAdminAPI(jellyfin: jellyfin).delete(target.itemID)
                haptics.play(.success)
                if target.itemID == model.summary.id {
                    dismiss()
                    await app.homeStore.refresh()
                } else {
                    reloadAfterAdmin(.edit, target)
                }
            } catch {
                haptics.play(.failure)
                adminMessage = error.localizedDescription
            }
        }
    }

    private func deleteWarning(_ target: BunoAdminTarget) -> String {
        let what = switch target.kind {
        case .movie: "The movie's files are"
        case .series: "Every season and episode of this show is"
        case .episode: "The episode's file is"
        }
        return "\(what) erased from the server's disk for everyone. This can't be undone."
    }

    private func withAdmin<V: View>(_ content: V) -> some View {
        content
            .task(id: "\(model.summary.id)-\(app.service != nil)-\(access == nil)") {
                guard access == nil, !model.isCatalog, let jellyfin = app.buno else { return }
                rights = await BunoAdminAPI(jellyfin: jellyfin).rights(for: model.summary.id)
            }
            .sheet(item: $adminTarget) { target in
                if let jellyfin = app.buno {
                    BunoAdminSheet(target: target, jellyfin: jellyfin) { reloadAfterAdmin($0, target) }
                }
            }
            .alert(deleting.map { "Delete \($0.name)?" } ?? "", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), presenting: deleting) { target in
                Button("Delete", role: .destructive) { delete(target) }
                Button("Cancel", role: .cancel) {}
            } message: { target in
                Text(deleteWarning(target))
            }
            .alert("That didn't work", isPresented: Binding(
                get: { adminMessage != nil }, set: { if !$0 { adminMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(adminMessage ?? "")
            }
    }
    #else
    private var adminMenu: AnyView? { nil }
    private func withAdmin<V: View>(_ content: V) -> some View { content }
    #endif

    #if os(iOS)
    /// Movie and show pages only; an episode never asks Seerr.
    private var seerrType: SeerrMediaType? {
        switch model.summary.kind {
        case .movie: .movie
        case .series: .tv
        case .episode: nil
        }
    }

    /// The title as the TMDB lookup needs it: a catalog title's own IDs, or a
    /// library title's IMDb and TMDB IDs once its details arrive.
    private var seerrLookup: CatalogTitle {
        var title = model.catalog?.title ?? CatalogTitle(
            id: model.details?.imdbID ?? model.details?.metadata?.id ?? model.item.id,
            kind: model.isSeries ? .series : .movie, name: model.item.name)
        title.tmdbID = title.tmdbID ?? model.tmdbID
        return title
    }

    private var seerrRefresh: SeerrRefresh {
        SeerrRefresh(revision: seerr?.revision ?? 0, active: scenePhase == .active, id: seerrLookup.id,
                     tmdbID: seerrLookup.tmdbID)
    }

    private var requestAction: AnyView? {
        guard let type = seerrType, seerrTitle.isVisible, let status = seerrTitle.status else { return nil }
        let missing = access == .missing
        // in the library, only a show with seasons left to ask for needs seerr; play already covers the rest
        guard missing || (type == .tv && status.isRequestable(for: .tv)) else { return nil }
        return AnyView(SeerrRequestPill(model: seerrTitle, type: type, title: seerrLookup, seasonHeader: !missing))
    }
    #else
    private var requestAction: AnyView? { nil }
    #endif

    /// Download, in the row under Play.
    private var downloadAction: AnyView? {
        #if os(iOS)
        guard access == nil, app.service != nil, let target = model.playTarget else { return nil }
        return AnyView(
            TitleDownloadButton(item: target, state: downloadState, zoomSource: StreamZoom.download,
                                batch: model.isSeries && target.kind == .episode
                                    ? TitleBatchOptions(next: model.playEpisode?.coordinates, season: model.season,
                                                      seasonName: model.seasons.first { $0.number == model.season }?.name) : nil)
                .zoomSource(StreamZoom.download, cornerRadius: ControlMetrics.minHeight / 2, style: .circular,
                            clipsContent: false)
        )
        #else
        return nil
        #endif
    }

    private func episodeRail(metrics: LayoutMetrics) -> EpisodeRail {
        var rail = EpisodeRail(
            model: model,
            metrics: metrics,
            fallback: app.artworkURL(model.item.backdrop, points: 272, scale: displayScale),
            play: { playEpisode($0) },
            selectSeason: { selectSeason($0) }
        )
        #if os(iOS)
        rail.access = access
        // Library titles only: a catalog page has no versions to choose yet.
        if access == .nuvio {
            rail.chooseVersion = { chooseEpisodeVersion($0) }
            rail.watch = { episode in
                guard let title = NuvioCatalog.title(for: episode.item, tmdbID: model.tmdbID) else { return }
                nuvio.setWatched(!episode.userData.isPlayed, [title])
            }
        }
        if access == nil, app.service != nil {
            rail.chooseVersion = { chooseEpisodeVersion($0) }
            rail.admin = { episodeAdmin($0) }
        }
        // Downloads on the episode cards and season row: library titles
        // only, while signed in.
        rail.downloadState = access == nil && app.service != nil ? downloadState : nil
        rail.seasonAction = combinedSeasonAction
        #endif
        return rail
    }

    #if os(iOS)
    private var combinedSeasonAction: AnyView? {
        guard access != .nuvio else { return nil }
        let seasonRequest = access == .missing ? nil : requestAction
        let canPickSonarr = model.isSeries && BunoConfig.shared.sonarrDirect && (model.tmdbID ?? artwork?.tmdbID) != nil
        guard seasonRequest != nil || canPickSonarr else { return nil }
        return AnyView(
            HStack(spacing: Spacing.s) {
                if let seasonRequest { seasonRequest }
                if canPickSonarr {
                    Button {
                        guard !sonarrResolving, let tmdb = model.tmdbID ?? artwork?.tmdbID else { return }
                        sonarrResolving = true
                        haptics.play(.selection)
                        Task {
                            defer { sonarrResolving = false }
                            if let tvdb = await BunoArr.tvdbId(forTMDB: tmdb) {
                                sonarrPickerTVDB = tvdb
                            } else {
                                haptics.play(.failure)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if sonarrResolving { ProgressView().controlSize(.mini) }
                            else { Image(systemName: "checklist") }
                            Text("Pick Episodes")
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(sonarrResolving)
                    .sheet(isPresented: Binding(
                        get: { sonarrPickerTVDB != nil },
                        set: { if !$0 { sonarrPickerTVDB = nil } }
                    )) {
                        if let tvdb = sonarrPickerTVDB {
                            BunoEpisodePickerSheet(title: model.item.name, tvdbId: tvdb)
                        }
                    }
                }
            }
        )
    }
    #endif

    private func toggleWatched() {
        if access == .nuvio {
            model.setWatchedInNuvio(!model.isWatched)
            return
        }
        guard let service = app.service else { return }
        let watched = !model.isWatched
        Task {
            do {
                try await model.setWatched(watched, service: service, metadata: metadata)
            } catch {
                haptics.play(.failure)
                playError = watched ? "Could not mark as watched." : "Could not mark as unwatched."
            }
        }
    }

    private var streamsShown: Binding<Bool> {
        Binding(get: { streams != nil }, set: { if !$0 { streams = nil } })
    }

    // MARK: Playback

    private func selectSeason(_ season: Int) {
        let service = app.service
        model.choose(season: season, loads: service != nil)
        Task {
            if let service { await model.loadEpisodes(service: service, season: season) }
            if let tmdbID = model.tmdbID { await model.loadSeasonFacts(metadata: metadata, tmdbID: tmdbID, season: season) }
        }
    }

    /// A tap plays the episode's default version, as Play does. It leaves
    /// Play alone: Play continues where you are, not what you tapped.
    private func playEpisode(_ episode: SeriesEpisode) {
        model.railFocus = nil
        request(episode.item, from: StreamZoom.episode(episode.coordinates), intent: access == nil || access == .nuvio ? .playDefault : .automatic)
    }

    /// The episode's versions on the stream page, from its context menu.
    private func chooseEpisodeVersion(_ episode: SeriesEpisode) {
        model.railFocus = nil
        request(episode.item, from: StreamZoom.episode(episode.coordinates), intent: .choose)
    }

    private func shuffle() {
        guard let pick = EpisodeShuffle.choose(from: model.seasonEpisodes, current: model.playEpisode?.coordinates,
                                               coordinates: \.coordinates, releaseDate: \.releaseDate) else { return }
        model.railFocus = pick.coordinates
        request(pick.item, from: StreamZoom.shuffle, intent: access == nil || access == .nuvio ? .playDefault : .automatic)
    }

    /// Opens the stream page when the title has several versions, or plays
    /// the only one. A catalog page offers sign in, or checks the library
    /// again after a failed check.
    /// What a play request does with the title's versions.
    private enum StreamIntent {
        /// Play the server's default version at once (Play).
        case playDefault
        /// Always open the Streams page (the chevron beside Play).
        case choose
        /// Open the Streams page only when there are several versions.
        case automatic
    }

    /// Plays or opens the Streams page, as `intent` says. A catalog page
    /// offers sign in, or checks the library again after a failed check.
    private func request(_ target: MediaItem?, from source: String, intent: StreamIntent = .automatic) {
        switch access {
        case .signedOut?:
            showsSignIn = true
            return
        case .unknown?:
            retry()
            return
        case .checking?, .missing?:
            return
        case .nuvio?:
            guard let target, let title = NuvioCatalog.title(for: target, tmdbID: model.tmdbID) else { return }
            playback.play(title, item: target, artwork: sourceArtwork, choosing: intent == .choose)
            return
        case nil:
            break
        }
        guard let target, let service = app.service, !resolving else { return }
        if intent == .playDefault {
            // The player resolves the server's default version itself.
            playError = nil
            router.open(.player(target, mediaSourceID: nil))
            return
        }
        resolving = true
        resolvingSource = source
        playError = nil
        Task {
            defer { resolving = false }
            do {
                // ready already when the page prefetched it.
                let selection = try await PlaybackPrefetch.shared.versions(for: target, service: service)
                if selection.sources.count > 1 || (intent == .choose && !selection.sources.isEmpty) {
                    streamSource = source
                    streams = StreamRequest(target: target, model: model, selection: selection)
                } else {
                    router.open(.player(target, mediaSourceID: selection.sources.first?.id))
                }
            } catch {
                playError = "Could not load streams."
            }
        }
    }

    private func streamPage(_ streams: StreamRequest) -> some View {
        StreamScreen(request: streams, close: { self.streams = nil }, choose: { choose($0, $1) }, download: streamDownload)
            .id(streams.id)
            .navigationBackground()
            .zoomDestination(streamSource)
    }

    /// Download from the Streams page's touch and hold menu. The page
    /// stays open, and the card's ring shows the transfer.
    private var streamDownload: ((StreamRequest, JellyfinMediaSource) -> Void)? {
        #if os(iOS)
        guard access == nil, app.service != nil else { return nil }
        return { request, source in
            guard let service = app.service else { return }
            downloadState.download(request.item, source: source, service: service, metadata: metadata,
                                   downloads: downloads, haptics: haptics)
        }
        #else
        return nil
        #endif
    }

    private func choose(_ request: StreamRequest, _ source: JellyfinMediaSource) {
        #if os(iOS)
        if request.purpose == .download, downloadState.episodes.awaiting == request.item.id {
            downloadState.episodes.choose(source, for: request.item)
            streams = nil
            return
        }
        if request.purpose == .download {
            // The Download pill under the page shows the progress. A file
            // already on the device is not saved twice.
            let saved = downloads.records(for: app.downloadAccount).contains {
                $0.item.id == request.item.id && $0.mediaSourceID == source.id
            }
            if !saved, let service = app.service {
                downloadState.download(request.item, source: source, service: service, metadata: metadata,
                                       downloads: downloads, haptics: haptics)
            }
            streams = nil
            return
        }
        #endif
        router.open(.player(request.item, mediaSourceID: source.id))
        // The player covers the page; close the streams under it.
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            streams = nil
        }
    }
}

// MARK: Geometry

/// Sizes for one layout pass of the title page.
struct TitlePageGeometry {
    let metrics: LayoutMetrics
    let topInset: CGFloat
    let roomy: Bool
    let tablet: Bool
    let artworkHeight: CGFloat
    let overlap: CGFloat
    let identityGap: CGFloat
    let bodyWidth: CGFloat
    let toolbar: ArtworkToolbar
    let wordmarkSlot: CGSize
    let compact: (inset: Double, width: Double, height: Double)

    init(metrics: LayoutMetrics, topInset: CGFloat, windowTopInset: CGFloat? = nil, tabBarOnTop: Bool = false, logo: WordmarkAnalysis?) {
        self.metrics = metrics
        self.topInset = topInset
        let width = Double(metrics.width)
        roomy = TitleLayout.isRoomy(width: width)
        tablet = TitleLayout.isTablet(width: width, height: Double(metrics.height))
        artworkHeight = TitleLayout.artworkHeight(width: width, height: Double(metrics.height), roomy: roomy)
        overlap = TitleLayout.artworkOverlap(roomy: roomy, height: Double(metrics.height))
        identityGap = TitleLayout.identityGap(roomy: roomy)
        let gutter = TitleLayout.gutter(width: width)
        bodyWidth = max(1, width - 2 * gutter)
        let windowTop = windowTopInset.map(Double.init)
        toolbar = ArtworkToolbar(topInset: Double(topInset), fontScale: 1, gutter: gutter, tablet: tablet,
                                 windowTopInset: windowTop, tabBarOnTop: tabBarOnTop)
        wordmarkSlot = Wordmark.detailSize(availableWidth: Double(bodyWidth), roomy: roomy, aspect: logo?.aspect, bounds: logo?.bounds)
        var compact = TitleLayout.compactWordmark(safeWidth: width, gutter: gutter, roomy: roomy, aspect: logo?.aspect, bounds: logo?.bounds, leadingTablet: tablet)
        if ArtworkToolbar.sharesTabBarRow(topInset: Double(topInset), windowTopInset: windowTop, tablet: tablet, tabBarOnTop: tabBarOnTop) {
            // The compact title shares the row with the centered tab bar, so
            // it stops 12 points before the bar.
            let room = width / 2 - ArtworkToolbar.tabBarHalfWidth - Spacing.m - compact.inset
            compact.width = max(80, min(compact.width, room))
        }
        self.compact = compact
    }
}

/// The scroll position and the large title's frame, kept apart from the
/// page so only the backdrop, the wordmark and the header redraw while
/// scrolling.
@MainActor
@Observable
final class TitleHeaderState {
    nonisolated static let space = "title-content"
    var offset: CGFloat = 0
    var titleFrame: CGRect = .zero

    func progress(toolbarHeight: Double) -> (surface: Double, title: Double) {
        ArtworkToolbar.progress(scrollY: Double(offset), titleTop: Double(titleFrame.minY),
                                titleHeight: Double(titleFrame.height), toolbarHeight: toolbarHeight)
    }
}

// MARK: Backdrop and identity

/// The title backdrop. A pull past the top stretches it from its bottom
/// edge, as the Home hero does. Scrolling up moves the image slower than
/// the page, under the fixed fade.
struct TitleBackdrop: View {
    let header: TitleHeaderState
    let sources: [URL]
    let identity: String
    let height: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(header: TitleHeaderState, url: URL?, identity: String, height: CGFloat) {
        self.init(header: header, sources: url.map { [$0] } ?? [], identity: identity, height: height)
    }

    init(header: TitleHeaderState, sources: [URL], identity: String, height: CGFloat) {
        self.header = header
        self.sources = sources
        self.identity = identity
        self.height = height
    }

    var body: some View {
        let pull = max(0, -header.offset)
        ProgressiveArtwork(sources: sources, quality: .full, identity: identity,
                           parallax: reduceMotion ? nil : .fixed(Motion.backdropParallaxOffset(scrolled: header.offset)))
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .overlay {
                if colorScheme == .dark {
                    LinearGradient(stops: [
                        .init(color: .black.opacity(0.44), location: 0),
                        .init(color: .clear, location: 0.32),
                        .init(color: .clear, location: 0.62),
                        .init(color: Palette.background, location: 0.96),
                        .init(color: Palette.background, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                }
            }
            .clipped()
            .scaleEffect(reduceMotion ? 1 : 1 + pull / max(1, height), anchor: .bottom)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The wordmark at the foot of the backdrop. It fades out as the compact
/// title fades in.
struct TitleIdentity: View {
    let header: TitleHeaderState
    let url: URL?
    let title: String
    let plainTitle: PlainLogoTitle?
    let waitsForPlainTitle: Bool
    let waitsForLogo: Bool
    let page: TitlePageGeometry

    var body: some View {
        let progress = header.progress(toolbarHeight: page.toolbar.height)
        TitleWordmark(
            url: url,
            title: title,
            plainTitle: plainTitle,
            waitsForPlainTitle: waitsForPlainTitle,
            waitsForLogo: waitsForLogo,
            slot: page.wordmarkSlot,
            alignment: page.roomy ? .bottomLeading : .bottom,
            canvasWidth: min(page.metrics.width * 0.96, page.roomy ? 520 : page.metrics.width),
            fallbackRole: .detailWordmarkFallback
        )
        .opacity(1 - progress.title)
        .accessibilityHidden(progress.title >= 0.5)
        .accessibilityIdentifier("title-name")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TitleHeaderState.space)) } action: { header.titleFrame = $0 }
        .padding(.horizontal, page.metrics.gutter)
        .frame(maxWidth: .infinity, alignment: page.roomy ? .leading : .center)
    }
}

/// Back, the account pill, the header surface and the compact title.
struct TitleToolbar: View {
    let header: TitleHeaderState
    let page: TitlePageGeometry
    let title: String
    let logoURL: URL?
    let plainTitle: PlainLogoTitle?
    let waitsForPlainTitle: Bool
    let back: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let toolbar = page.toolbar
        let progress = header.progress(toolbarHeight: toolbar.height)
        ZStack(alignment: .topLeading) {
            HeaderSurface(color: Palette.background, progress: progress.surface, fade: toolbar.paddingBottom)
            compactTitle(progress: progress.title)
                .padding(.top, toolbar.paddingTop)
                .padding(.bottom, toolbar.paddingBottom)
                .padding(.horizontal, page.compact.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: page.tablet ? .leading : .center)
                .opacity(progress.title)
                .offset(y: reduceMotion ? 0 : 4 * (1 - progress.title))
                .allowsHitTesting(false)
                .accessibilityHidden(progress.title < 0.5)
            BackControl(action: { back() })
                .padding(.leading, toolbar.backGutter - (ControlMetrics.minHeight - ControlMetrics.compactHeight) / CGFloat(2))
                .padding(.top, toolbar.paddingTop)
            // mirrors back: the compact title already keeps the same room on both sides. the account
            // pill (ask and the profile picture, or the picture alone) sits here as on the tab roots,
            // so the account is one tap away on title pages too.
            TitleAccountControl()
                // in a box as tall as back's touch target, so their centers match.
                .frame(height: ControlMetrics.minHeight)
                // the pill has no touch margin around its glass, unlike back, so it sits on the gutter itself.
                .padding(.trailing, toolbar.backGutter)
                .padding(.top, toolbar.paddingTop)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(height: toolbar.height)
        .ignoresSafeArea(edges: .top)
    }

    @ViewBuilder
    private func compactTitle(progress: Double) -> some View {
        if logoURL != nil {
            TitleWordmark(
                url: logoURL,
                title: title,
                plainTitle: plainTitle,
                waitsForPlainTitle: waitsForPlainTitle,
                slot: CGSize(width: page.compact.width, height: page.compact.height),
                alignment: page.tablet ? .leading : .center,
                fallbackRole: TypeRole.bodyMedium.face(.semibold)
            )
            .accessibilityIdentifier("title-compact-name")
        } else {
            Text(title)
                .navigatorFont(TypeRole.bodyMedium.face(.semibold))
                .foregroundStyle(Palette.foreground)
                .lineLimit(2)
                .multilineTextAlignment(page.tablet ? .leading : .center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("title-compact-name")
        }
    }
}

// MARK: Related

/// "More like this": titles similar to this one, as poster cards. A
/// catalog page lists catalog titles, which open their own catalog page.
private struct RelatedRail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var displayScale
    private let items: [MediaItem]
    private let catalog: [CatalogEntry]
    let metrics: LayoutMetrics

    init(items: [MediaItem], metrics: LayoutMetrics) {
        self.items = items
        catalog = []
        self.metrics = metrics
    }

    init(catalog: [CatalogEntry], metrics: LayoutMetrics) {
        items = []
        self.catalog = catalog
        self.metrics = metrics
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text("More like this")
                .navigatorFont(.railTitle)
                .foregroundStyle(Palette.foreground)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, metrics.gutter)
            if catalog.isEmpty {
                HorizontalRail(items: items, metrics: metrics) { item in
                    MediaCard(item: item, width: metrics.posterWidth)
                }
            } else {
                HorizontalRail(items: catalog, metrics: metrics) { entry in
                    MediaCard(item: entry.title.mediaSummary, width: metrics.posterWidth, catalog: entry, artworkTitle: entry.title)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("title-recommendations")
        .task(id: catalog.map(\.id)) {
            // card art before the cards scroll in, so they draw composed.
            let client = model.metadataSettings.client
            await client.prefetchCardArtwork(catalog.map(\.title))
            guard !Task.isCancelled else { return }
            await CardArtWarmer.warm(rows: [catalog.map(\.title)], client: client, cardWidth: metrics.posterWidth,
                                     scale: displayScale, lookedUp: true)
        }
    }
}

// MARK: Collection

// parity: title.collection
/// The movie's TMDB collection (such as Dune Collection), named by the
/// collection, oldest first, without this movie. 16:9 cards with each
/// movie's backdrop, as the web app's collection row, so it reads apart
/// from the poster rail under it.
private struct CollectionRail: View {
    let collection: MovieCollection
    let metrics: LayoutMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text(collection.name)
                .navigatorFont(.railTitle)
                .foregroundStyle(Palette.foreground)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, metrics.gutter)
            HorizontalRail(items: collection.parts, metrics: metrics) { part in
                // its own zoom source: the same movie can also be in More like this below.
                MediaCard(item: part.title.mediaSummary, width: metrics.continueWidth, titleLines: 2,
                          catalog: CatalogEntry(title: part.title), zoomSource: "collection-\(part.id)",
                          landscape: true, landscapeBackdrop: part.backdrop)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("title-collection")
    }
}

// MARK: Catalog access

/// What Play can do on a catalog title's page.
enum CatalogAccess: Equatable {
    /// No server: Play and the episode cards offer sign in.
    case signedOut
    /// Looking for the title in the signed-in library.
    case checking
    /// The library does not have the title.
    case missing
    /// The library could not be checked. Play tries again.
    case unknown
    /// Nuvio mode: Play looks for the title in the addons and plugins.
    case nuvio
}

/// Zoom source IDs for the stream page: the control the person tapped.
enum StreamZoom {
    static let play = "streams-play"
    static let shuffle = "streams-shuffle"
    static let download = "streams-download"

    static func episode(_ coordinates: EpisodeCoordinates) -> String {
        "streams-episode-\(coordinates.season)-\(coordinates.episode)"
    }
}

#if os(iOS)
/// What a title page reads its Seerr state again for.
private struct SeerrRefresh: Hashable {
    var revision: Int
    var active: Bool
    var id: String
    var tmdbID: Int?
}
#endif
