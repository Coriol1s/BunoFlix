import NavigatorKit
import SwiftUI

// parity: home.rails
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var playback
    @AppStorage("navigator.jellyfin-sign-in-offered") private var offeredSignIn = false
    @State private var showsSignIn = false
    /// The store on screen. Signing in or out, or a setting that changes the
    /// rows, swaps in a new store with nothing to show yet. Home keeps the
    /// old rows until the new store has content and its first hero backdrop
    /// is ready (or an error), then crossfades, instead of dropping to the
    /// loading skeleton or a blank hero and back.
    @State private var shownStore: HomeStore?
    /// The new store whose first hero backdrop is warmed, or that gave up
    /// waiting for it.
    @State private var readyStore: ObjectIdentifier?
    @State private var warmMetrics: LayoutMetrics?
    /// False until the first rows' hero and Continue Watching art is warm.
    /// Until then the skeleton covers the rows, which lay out and start
    /// loading underneath it.
    @State private var launched = false

    private var displayedStore: HomeStore {
        let next = model.homeStore
        guard let shownStore, shownStore !== next, shownStore.content != nil, next.error == nil,
              next.content == nil || readyStore != ObjectIdentifier(next) else { return next }
        return shownStore
    }

    var body: some View {
        GeometryReader { proxy in
            let metrics = LayoutMetrics(container: proxy)
            let store = displayedStore
            ZStack {
                HomeFeed(store: store, signedIn: (model.service != nil || store.isNuvio) && store === model.homeStore, metrics: metrics,
                         topInset: proxy.safeAreaInsets.top, bottomInset: proxy.safeAreaInsets.bottom) {
                    showsSignIn = true
                }
                .id(ObjectIdentifier(store))
                .transition(.opacity)
                if !launched {
                    HomeLaunchSkeleton(metrics: metrics)
                        .transition(.opacity)
                }
            }
            .animation(Motion.easeOut(0.3), value: ObjectIdentifier(store))
            .onChange(of: metrics, initial: true) { warmMetrics = $1 }
            .sheet(isPresented: $showsSignIn, onDismiss: { offeredSignIn = true }) {
                #if os(iOS)
                // Mobile shows a dialog on wide windows and a drawer on phones.
                SignInView(presentation: metrics.isRoomy ? .dialog : .sheet)
                #else
                SignInView()
                #endif
            }
        }
        .background(Palette.background.ignoresSafeArea())
        .task(id: ObjectIdentifier(model.homeStore)) { await model.homeStore.load() }
        .onChange(of: ObjectIdentifier(displayedStore), initial: true) { shownStore = displayedStore }
        .task(id: WarmKey(store: ObjectIdentifier(model.homeStore), hasContent: model.homeStore.content != nil)) {
            await warmFirstHero()
        }
        .onChange(of: model.homeStore.error != nil, initial: true) { _, failed in
            // an error message replaces the rows, so there is nothing to warm.
            if failed { finishLaunch() }
        }
        .task(id: model.phase) {
            if model.phase == .signedOut, !offeredSignIn, !model.nuvioMode {
                showsSignIn = true
            } else if model.phase == .signedIn {
                showsSignIn = false
            }
        }
        .onChange(of: playback.request) { previous, current in
            guard previous != nil, current == nil, model.phase == .signedIn, !model.nuvioMode else { return }
            Task { await model.homeStore.refresh() }
        }
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
    }
}

private struct WarmKey: Hashable {
    let store: ObjectIdentifier
    let hasContent: Bool
}

extension HomeView {
    /// Makes the new store's first hero backdrop ready to draw whole, so the
    /// crossfade lands on artwork and not on a blank hero. The first Continue
    /// Watching backdrops and the logos over them warm with it, so they draw
    /// on the first frame instead of a moment after it. A store swap waits at
    /// most 1.5 seconds, while the old rows stay on screen; launch waits at
    /// most 0.8 seconds under the skeleton. Then the new rows show anyway.
    fileprivate func warmFirstHero() async {
        let next = model.homeStore
        guard let content = next.content, readyStore != ObjectIdentifier(next) else { return }
        if shownStore !== next || !launched, let metrics = warmMetrics {
            let metadata = model.metadataSettings.client
            // the provider copy in memory, as the hero and cards draw it.
            func merged(_ entry: CatalogEntry) -> CatalogTitle {
                CatalogTitle.merge(entry.title, entry.memoryDetail(metadata: metadata)) ?? entry.title
            }
            let hero = BunoHero.pick(content).first.map(merged)
            let backdrop = hero.flatMap { ArtworkURL.hero($0).first }
            let resumes = content.continueWatching.filter { $0.state == .resume }.prefix(3).map { merged($0.entry) }
            // the first source each continue watching card tries, as ContinueCard orders them.
            let resumeBackdrops = resumes.compactMap {
                (ArtworkURL.candidates([$0.textlessBackdrop], usage: .episode)
                    + ArtworkURL.candidates([$0.backdrop, $0.poster], usage: .episode)).first
            }
            let logos = Array(Set([hero?.logo].compactMap { $0 } + resumes.compactMap {
                $0.logo ?? URL(string: "https://images.metahub.space/logo/medium/\($0.id)/img")
            }))
            let heroSize = CGSize(width: metrics.width, height: metrics.heroHeight)
            let resumeSize = CGSize(width: metrics.continueWidth, height: (metrics.continueWidth * 9 / 16).rounded())
            let wait: Duration = launched ? .seconds(1.5) : .milliseconds(800)
            // unstructured, so a slow download keeps filling the cache after the wait ends.
            let warm = Task {
                await withTaskGroup(of: Void.self) { group in
                    if let backdrop {
                        group.addTask { await ProgressiveArtwork.prewarm(backdrop, quality: .carousel, size: heroSize) }
                    }
                    for url in resumeBackdrops {
                        group.addTask { await ProgressiveArtwork.prewarm(url, quality: .resume, size: resumeSize) }
                    }
                    for logo in logos {
                        group.addTask { _ = await ImagePipeline.shared.wordmark(for: logo) }
                    }
                }
            }
            await TaskDeadline.wait(for: warm, within: wait)
        }
        guard !Task.isCancelled, model.homeStore === next else { return }
        readyStore = ObjectIdentifier(next)
        finishLaunch()
    }

    /// Dissolves the launch skeleton into the rows under it.
    fileprivate func finishLaunch() {
        guard !launched else { return }
        // opacity only, so it fades under reduce motion too.
        withAnimation(Motion.easeOut(0.3)) { launched = true }
    }
}

/// The launch cover: the loading hero and a rail, laid out as the empty
/// feed draws them, over the background.
private struct HomeLaunchSkeleton: View {
    let metrics: LayoutMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HomeLoadingHero(metrics: metrics)
            HomeLoadingRail(metrics: metrics)
                .padding(.top, metrics.isRoomy ? 16 : 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.background)
        #if os(iOS)
        .ignoresSafeArea(edges: [.top, .bottom])
        #endif
        .allowsHitTesting(false)
    }
}

private struct HomeFeed: View {
    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var displayScale
    @Environment(HapticsService.self) private var haptics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Continue Watching cards hidden while their removal is sent.
    @State private var leaving: Set<ContinueWatchingEntry.ID> = []
    @State private var removalError: String?
    // BunoFlix: Settings > Home rows bumps this so the rows re-arrange at once.
    @AppStorage(BunoUIPrefs.Key.homeRowsChanged) private var rowsRevision = 0
    @AppStorage(BunoUIPrefs.Key.moonbaseRows) private var moonbaseRows = true
    @AppStorage(BunoUIPrefs.Key.nextUp) private var showNextUp = false
    @AppStorage(BunoHero.Key.source) private var heroSource = "recent"
    @AppStorage(BunoHero.Key.followed) private var heroFollowed = true
    @AppStorage(BunoHero.Key.skipWatched) private var heroSkipWatched = true
    let store: HomeStore
    let signedIn: Bool
    let metrics: LayoutMetrics
    let topInset: CGFloat
    let bottomInset: CGFloat
    let signIn: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero
                if let content = store.content {
                    if signedIn, !resumeEntries.isEmpty {
                        MediaSection(title: "Continue Watching", id: "continue", metrics: metrics, items: resumeEntries,
                                     gutter: metrics.homeRailGutter) { entry in
                            ContinueCard(entry: entry, width: metrics.continueWidth) { remove(entry) }
                                .transition(Motion.exit(reduceMotion: reduceMotion))
                        }
                        .padding(.top, firstRailGap)
                        .padding(.bottom, 16)
                    }
                    let _ = (rowsRevision, moonbaseRows, heroSource, heroFollowed, heroSkipWatched)
                    catalogs(BunoUIPrefs.arrangeHome(content.sections))
                } else if store.error == nil {
                    HomeLoadingRail(metrics: metrics)
                        .padding(.top, firstRailGap)
                }
            }
            #if os(iOS)
            // over the hero and scrolling away with it, like the hero's own
            // controls; a fixed button would sit on the rails with no header.
            .accountButtonOverlay(topInset: topInset, scrollSpace: .named(HomeScrollSpace.viewport))
            #endif
            .padding(.bottom, endClearance)
        }
        .coordinateSpace(.named(HomeScrollSpace.viewport))
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollIndicators(.hidden)
        #if os(iOS)
        .onScrollPhaseChange { _, phase in setScrolling(phase != .idle) }
        .onDisappear { setScrolling(false) }
        #endif
        #if os(iOS)
        .ignoresSafeArea(edges: [.top, .bottom])
        #endif
        .accessibilityIdentifier("home")
        .alert("Could not update Continue Watching", isPresented: Binding(
            get: { removalError != nil },
            set: { if !$0 { removalError = nil } }
        )) {
            Button("OK") { removalError = nil }
        } message: {
            Text(removalError ?? "")
        }
    }

    #if os(iOS)
    private func setScrolling(_ scrolling: Bool) {
        TitlePrefetch.shared.isScrolling = scrolling
        ScrollRateBooster.shared.isOn = scrolling
    }
    #endif

    private var resumeEntries: [ContinueWatchingEntry] {
        store.content?.continueWatching.filter {
            ($0.state == .resume || ((showNextUp || store.isNuvio) && $0.state == .nextUp)) && !leaving.contains($0.id)
        } ?? []
    }

    // the card leaves as soon as the menu closes, not after the server
    // replies; a failed request brings it back
    private func remove(_ entry: ContinueWatchingEntry) {
        guard !leaving.contains(entry.id) else { return }
        withAnimation(reduceMotion ? Motion.easeOut(0.2) : Motion.removal) {
            _ = leaving.insert(entry.id)
        }
        Task {
            do {
                try await store.removeFromContinueWatching(entry)
            } catch {
                withAnimation(reduceMotion ? Motion.easeOut(0.2) : Motion.removal) {
                    _ = leaving.remove(entry.id)
                }
                haptics.play(.failure)
                removalError = error.localizedDescription
                return
            }
            haptics.play(.remove)
            // the store dropped it already; clear the id so the title can
            // come back the next time it is watched
            leaving.remove(entry.id)
        }
    }

    /// Mobile's content inset: clear of the floating tab bar at the bottom,
    /// or just the home indicator when the tabs sit at the top (roomy iPad).
    private var endClearance: CGFloat { metrics.endClearance(bottomInset: bottomInset) }

    private var firstRailGap: CGFloat { metrics.isRoomy ? 16 : 8 }
    private var railGap: CGFloat { metrics.isRoomy ? 32 : 20 }

    @ViewBuilder private var hero: some View {
        if let featured = store.content.map(BunoHero.pick), !featured.isEmpty {
            HeroCarousel(items: featured, metrics: metrics, signIn: signIn)
        } else if store.error != nil {
            HomeMessage(
                title: signedIn && !store.isNuvio ? "Could not load your library" : "Featured titles are unavailable",
                message: "Check your connection and try again."
            ) {
                Button("Try again") { Task { await store.refresh() } }
                    .navigatorButton(.primary)
                    .accessibilityIdentifier("home-retry")
            }
        } else if store.content == nil {
            HomeLoadingHero(metrics: metrics)
        } else if store.isNuvio {
            HomeMessage(title: "Nothing to show yet", message: "Add an addon with catalogs in the Addons tab.") { EmptyView() }
        } else {
            HomeMessage(
                title: signedIn ? "Nothing in your library yet" : "Browse movies and TV shows",
                message: signedIn ? "Add movies and shows to your Jellyfin server. Navigator shows titles that have an IMDb ID." : nil
            ) { EmptyView() }
        }
    }

    private func catalogs(_ sections: [CatalogSection]) -> some View {
        // lazy: rows below the fold are built (and their cards look art up) only as they scroll in.
        LazyVStack(alignment: .leading, spacing: railGap) {
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: Spacing.m) {
                    if section.id == "buno:mood" {
                        BunoMoodChipBar(gutter: metrics.homeRailGutter) {
                            model.homeStore.refreshExtraSections()
                        }
                    }
                    if !section.items.isEmpty {
                        MediaSection(title: section.name, id: railID(section), metrics: metrics,
                                     items: section.items, gutter: metrics.homeRailGutter) { entry in
                            // A title the library lacks opens the provider's title page.
                            MediaCard(item: entry.homeItem, width: metrics.posterWidth,
                                      catalog: entry.libraryItemID == nil ? entry : nil,
                                      catalogPoster: entry.title.poster, preferPressScale: true,
                                      zoomSource: "\(section.id)-\(entry.id)",
                                      artworkTitle: showsServerArtwork(section) ? nil : entry.title)
                        }
                        // Mobile rails keep 4 points under the cards for the press lift.
                        .padding(.bottom, 4)
                    }
                }
            }
        }
        .padding(.top, sections.isEmpty ? 0 : firstRailGap)
        .padding(.bottom, Spacing.s)
        .task(id: "\(sections.map(\.id))-\(sections.map(\.items.count))-\(model.metadataSettings.tmdbRevision)") {
            await warmPosters(sections)
        }
    }

    /// Gets every rail's card art ready (`CardArtWarmer`). A second pass
    /// picks up card art that landed after the rows published.
    private func warmPosters(_ sections: [CatalogSection]) async {
        let all = sections.filter { !showsServerArtwork($0) }.map { Array($0.items.prefix(10)).map(\.title) }
        func warm(_ rows: [[CatalogTitle]]) async {
            await CardArtWarmer.warm(rows: rows, client: model.metadataSettings.client, cardWidth: metrics.posterWidth,
                                     scale: displayScale)
        }
        // the first screens at once, then the rest, so no row is still loading when it scrolls in.
        await warm(Array(all.prefix(4)))
        for start in stride(from: 4, to: all.count, by: 3) {
            guard !Task.isCancelled else { return }
            await warm(Array(all[start..<min(start + 3, all.count)]))
        }
        guard (try? await Task.sleep(for: .seconds(4))) != nil else { return }
        await warm(all)
    }

    /// With Jellyfin as the source, the library rows show the server's own
    /// posters as it draws them.
    private func showsServerArtwork(_ section: CatalogSection) -> Bool {
        section.id.hasPrefix("jellyfin:") && model.metadataSettings.preferences.usesLibraryMetadata
    }

    private func railID(_ section: CatalogSection) -> String {
        switch section.id {
        case "jellyfin:recent-movies": "movies"
        case "jellyfin:recent-shows": "shows"
        default: section.id
        }
    }

}

enum HomeScrollSpace: Hashable {
    case viewport
}

private struct BunoMoodChipBar: View {
    let gutter: CGFloat
    let onSelect: () -> Void
    @Environment(AppSettings.self) private var settings
    @Environment(HapticsService.self) private var haptics
    @State private var selected = BunoRanker.shared.mood

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.s) {
                ForEach(BunoRanker.moods, id: \.id) { item in
                    let isSelected = selected == item.id
                    Button {
                        guard selected != item.id else { return }
                        selected = item.id
                        BunoRanker.shared.mood = item.id
                        haptics.play(.selection)
                        onSelect()
                    } label: {
                        ZStack(alignment: .bottomLeading) {
                            Image("mood-\(item.id)")
                                .resizable()
                                .scaledToFill()
                                .frame(width: 124, height: 66)
                                .clipped()
                            LinearGradient(
                                colors: [.clear, .black.opacity(0.75)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            Text(item.label)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .padding(.horizontal, 10)
                                .padding(.bottom, 8)
                        }
                        .frame(width: 124, height: 66)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(
                                    isSelected ? settings.accent.highlightColor : Color.white.opacity(0.16),
                                    lineWidth: isSelected ? 2.5 : 0.75
                                )
                        )
                        .shadow(color: isSelected ? settings.accent.highlightColor.opacity(0.35) : .clear, radius: 6, y: 2)
                        .scaleEffect(isSelected ? 1.03 : 1)
                        .animation(.spring(duration: 0.25, bounce: 0.2), value: isSelected)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("buno-mood-\(item.id)")
                }
            }
            .padding(.horizontal, gutter)
            .padding(.vertical, 4)
        }
        .onAppear { selected = BunoRanker.shared.mood }
    }
}

private extension AccentPreference {
    var highlightColor: Color {
        switch self {
        case .blue: .blue
        case .monochrome: .white
        case .purple: .purple
        case .indigo: .indigo
        case .teal: .teal
        case .green: .green
        case .orange: .orange
        case .red: .red
        case .pink: .pink
        }
    }
}

private struct HomeMessage<Action: View>: View {
    let title: String
    let message: String?
    @ViewBuilder let action: Action

    var body: some View {
        VStack(spacing: Spacing.l) {
            Text(title)
                .navigatorFont(.sectionTitle)
                .accessibilityAddTraits(.isHeader)
            if let message {
                Text(message)
                    .navigatorFont(.caption)
                    .foregroundStyle(Palette.mutedForeground)
            }
            action
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, Spacing.xxxl)
        .padding(.top, 64)
        .frame(maxWidth: .infinity, minHeight: 380)
    }
}

private struct HomeLoadingHero: View {
    let metrics: LayoutMetrics

    var body: some View {
        VStack(alignment: metrics.isWide ? .leading : .center, spacing: 18) {
            // no logo block: logos vary in shape, so a block where one lands
            // reads as one more blink when it swaps. the fixed-size facts,
            // play button and dot rail keep their silhouettes.
            placeholder(min(metrics.logoSize.width, 190), height: 12, radius: 6)
            placeholder(128, height: 48, radius: 24)
            placeholder(142, height: 28, radius: 14)
        }
        .padding(.horizontal, metrics.heroPadding)
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity)
        .frame(height: metrics.heroHeight, alignment: metrics.isWide ? .bottomLeading : .bottom)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading featured titles")
        .accessibilityIdentifier("home-loading-hero")
    }

    private func placeholder(_ width: CGFloat, height: CGFloat, radius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(Palette.skeleton)
            .frame(width: width, height: height)
    }
}

private struct HomeLoadingRail: View {
    let metrics: LayoutMetrics

    private var shade: Color { Palette.skeleton }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            RoundedRectangle(cornerRadius: 5).fill(shade)
                .frame(width: 144, height: 18)
            HStack(spacing: metrics.railSpacing) {
                ForEach(0..<Int(ceil(metrics.width / (metrics.posterWidth + metrics.railSpacing))), id: \.self) { _ in
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        RoundedRectangle(cornerRadius: Radius.medium).fill(shade)
                            .frame(width: metrics.posterWidth, height: metrics.posterWidth * 1.5)
                        RoundedRectangle(cornerRadius: Spacing.xs).fill(shade)
                            .frame(width: metrics.posterWidth * 0.8, height: 12)
                    }
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.leading, metrics.homeRailGutter)
        .frame(width: metrics.width, alignment: .leading)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading catalogs")
        .accessibilityIdentifier("home-loading-catalogs")
    }
}

extension CatalogEntry {
    /// The title's public metadata, as mobile's title query reads it: the
    /// cached copy at once, then a fresh one. Home copy (genres, logo) comes
    /// from this, not from the library summary.
    /// `metadata` is the selected provider's client, so the copy matches the
    /// title page.
    @MainActor
    func loadHomeDetail(metadata: MetadataClient, _ update: (CatalogTitle) -> Void) async {
        // With Jellyfin as the source, a library title already carries the
        // server's copy and artwork. A provider copy would replace them.
        if metadata.usesLibraryMetadata, libraryItemID != nil { return }
        if let cached = await metadata.cachedTitle(kind: title.kind, imdbID: title.id), !Task.isCancelled {
            update(cached)
        }
        if let fresh = try? await metadata.title(kind: title.kind, imdbID: title.id), !Task.isCancelled {
            update(fresh)
        }
    }

    /// The provider copy already in memory, so a hero slide or card made
    /// again draws it on its first frame. Nil where `loadHomeDetail` keeps
    /// the server's copy.
    @MainActor
    func memoryDetail(metadata: MetadataClient) -> CatalogTitle? {
        if metadata.usesLibraryMetadata, libraryItemID != nil { return nil }
        return metadata.memoryTitle(kind: title.kind, imdbID: title.id)
    }

    /// The router still accepts the library summary used by the title and player screens.
    var homeItem: MediaItem {
        MediaItem(id: libraryItemID ?? title.id, kind: title.kind == .movie ? .movie : .series,
                  name: title.name, overview: title.overview, year: title.year, officialRating: title.certification,
                  communityRating: title.imdbRating, genres: title.genres ?? [])
    }
}
