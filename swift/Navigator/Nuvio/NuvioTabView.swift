#if os(iOS)
import NavigatorKit
import NuvioKit
import SwiftUI

/// Nuvio mode's tabs: Home, Library, Addons and Search. Each has its own
/// stack, apart from BunoFlix's.
struct NuvioTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var nuvio = NuvioStore.shared
    /// The rows on screen were made for this revision.
    @State private var homeRevision: Int?

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.tab) {
            Tab(value: AppTab.nuvioHome) {
                TabStack(tab: .nuvioHome) { HomeView() }
            } label: {
                TabLabel(tab: .nuvioHome, selected: router.tab == .nuvioHome)
            }
            .accessibilityIdentifier(AppTab.nuvioHome.accessibilityIdentifier)

            Tab(value: AppTab.nuvioLibrary) {
                TabStack(tab: .nuvioLibrary) { NuvioLibraryScreen() }
            } label: {
                TabLabel(tab: .nuvioLibrary, selected: router.tab == .nuvioLibrary)
            }
            .accessibilityIdentifier(AppTab.nuvioLibrary.accessibilityIdentifier)

            Tab(value: AppTab.addons) {
                TabStack(tab: .addons) { NuvioAddonsScreen() }
            } label: {
                TabLabel(tab: .addons, selected: router.tab == .addons)
            }
            .accessibilityIdentifier(AppTab.addons.accessibilityIdentifier)

            Tab(value: AppTab.nuvioSearch, role: AppTab.searchRole(wide: sizeClass == .regular)) {
                TabStack(tab: .nuvioSearch) { SearchView() }
            } label: {
                TabLabel(tab: .nuvioSearch, selected: router.tab == .nuvioSearch)
            }
            .accessibilityIdentifier(AppTab.nuvioSearch.accessibilityIdentifier)
        }
        .tabViewStyle(.tabBarOnly)
        .tint(Palette.primary)
        .task { await Self.wake() }
        .onChange(of: NuvioCatalog.profileKey) {
            homeRevision = nuvio.homeRevision
            model.reloadNuvioHome()
        }
        // an addon was added, moved or switched off, here or on another device.
        .task(id: nuvio.homeRevision) {
            let revision = nuvio.homeRevision
            guard let shown = homeRevision else {
                homeRevision = revision
                return
            }
            guard shown != revision, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            while model.homeStore.isRefreshing {
                guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
            }
            homeRevision = revision
            await model.homeStore.refresh()
        }
        // something was watched: only Continue Watching changes.
        .task(id: nuvio.watchRevision) {
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            let entries = await NuvioCatalog.continueWatching(metadata: model.metadataSettings.client)
            guard !Task.isCancelled, model.nuvioMode else { return }
            model.homeStore.setContinueWatching(entries)
        }
    }

    /// Catches up when the app opens or comes back: the account, plays Trakt
    /// missed, the taste log, and the addons and plugins now and then.
    static func wake() async {
        guard !AppModeStore.shared.hidesNuvio else { return }
        let nuvio = NuvioStore.shared
        async let account: Void = nuvio.syncIfNeeded()
        async let trakt: Void = TraktScrobbler.shared.sendUnsent()
        async let taste: Void = BunoTaste.shared.syncGit()
        _ = await (account, trakt, taste)
        let key = "bunoflix.nuvio.addonsRead", now = Date.now.timeIntervalSince1970
        if now - UserDefaults.standard.double(forKey: key) > 12 * 3600 {
            UserDefaults.standard.set(now, forKey: key)
            await nuvio.refreshAddons()
        }
        if nuvio.pluginsEnabled { await nuvio.refreshPlugins() }
    }
}

/// Titles saved to the Nuvio library, newest first.
struct NuvioLibraryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale
    @State private var nuvio = NuvioStore.shared
    @AppStorage("bunoflix.nuvio.libraryKind") private var kind = "all"

    private var titles: [CatalogTitle] {
        nuvio.saved.filter { kind == "all" || ($0.type == "movie") == (kind == "movie") }.map { NuvioCatalog.title($0) }
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = PosterGridLayout(metrics: LayoutMetrics(size: proxy.size), textScale: dynamicTypeSize.isAccessibilitySize ? 1.5 : 1)
            let titles = titles
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    header
                    if nuvio.saved.isEmpty {
                        NuvioEmpty(symbol: "bookmark", title: "Nothing saved yet",
                                   message: "Tap the heart on a movie or show to keep it here.")
                    } else {
                        Picker("Type", selection: $kind) {
                            Text("All").tag("all")
                            Text("Movies").tag("movie")
                            Text("TV shows").tag("series")
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 420)
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(layout.cardWidth), spacing: layout.gap, alignment: .topLeading),
                                                 count: layout.columns),
                                  alignment: .leading, spacing: Spacing.xxl) {
                            ForEach(titles) { title in
                                MediaCard(item: title.mediaSummary, width: layout.cardWidth, titleLines: 2,
                                          catalog: CatalogEntry(title: title), artworkTitle: title)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, layout.gutter)
                .padding(.vertical, Spacing.m)
            }
            .refreshable { await nuvio.syncNow() }
            .task(id: titles.map(\.id)) {
                let client = model.metadataSettings.client
                await client.prefetchCardArtwork(titles)
                guard !Task.isCancelled else { return }
                await CardArtWarmer.warm(rows: [titles], client: client, cardWidth: layout.cardWidth, scale: displayScale,
                                         memory: 24, lookedUp: true)
            }
        }
        .background(Palette.background)
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityIdentifier("nuvio-library")
    }

    private var header: some View {
        HStack {
            Text("Library")
                .navigatorFont(.largeTitle)
                .foregroundStyle(Palette.foreground)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            AccountPill()
        }
    }
}

struct NuvioEmpty: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: Spacing.m) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(Palette.mutedForeground)
            Text(title)
                .navigatorFont(.sectionTitle)
                .foregroundStyle(Palette.foreground)
            Text(message)
                .navigatorFont(.caption)
                .foregroundStyle(Palette.mutedForeground)
                .frame(maxWidth: 320)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 280)
    }
}
#endif
