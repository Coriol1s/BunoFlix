import NavigatorKit
import SwiftUI

// parity: platform.tab-shell
/// The shell: Home, Library and Downloads on iOS, with Search in its own
/// circle at the end of the bar (Home, Search and Settings on Apple TV),
/// each with its own navigation stack. Settings and
/// Ask Navigator open from the account pill on iOS, so the tab bar holds
/// only places.
///
/// Why the system `TabView` and not a custom floating bar: the mobile app
/// draws its own floating pill only on Android, because the Material bottom
/// navigation view cannot float. On iOS it uses native tabs (`NativeTabs`),
/// which on iOS 26 is the floating Liquid Glass tab bar. SwiftUI's `TabView`
/// is that same bar: it floats and adopts Liquid Glass on iOS 26 with no
/// code, keeps the solid bar on iOS 18, becomes the top tab bar on iPad and
/// the focus-driven top bar on Apple TV, and brings keyboard, VoiceOver and
/// scroll-edge behavior for free. `.tabBarOnly` keeps iPad from turning it
/// into a sidebar, as `sidebarAdaptable={false}` does on mobile.
struct MainTabView: View {
    @Environment(AppRouter.self) private var router
    #if os(iOS)
    @Environment(HapticsService.self) private var haptics
    @Environment(AppSettings.self) private var settings
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var askContexts = AskContextTracker()
    @AppStorage(BunoUIPrefs.Key.downloadsTab) private var showDownloadsTab = true
    @AppStorage(BunoUIPrefs.Key.sportsTab) private var showSportsTab = true
    @State private var arrQueue = BunoArrQueue.shared
    @State private var askShown = false
    /// The title Ask Navigator opened over, held while it is open.
    @State private var askContext = AskContext.none
    #endif

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.tab) {
            Tab(value: AppTab.home) {
                TabStack(tab: .home) { HomeView() }
            } label: {
                TabLabel(tab: .home, selected: router.tab == .home)
            }
            .accessibilityIdentifier(AppTab.home.accessibilityIdentifier)

            #if os(iOS)
            Tab(value: AppTab.library) {
                TabStack(tab: .library) { LibraryScreen() }
            } label: {
                TabLabel(tab: .library, selected: router.tab == .library)
            }
            .accessibilityIdentifier(AppTab.library.accessibilityIdentifier)

            Tab(value: AppTab.requests) {
                TabStack(tab: .requests) { RequestsScreen() }
            } label: {
                TabLabel(tab: .requests, selected: router.tab == .requests)
            }
            .badge(arrQueue.activeCount)
            .accessibilityIdentifier(AppTab.requests.accessibilityIdentifier)

            if showSportsTab {
            Tab(value: AppTab.sports) {
                TabStack(tab: .sports) { SportsScreen() }
            } label: {
                TabLabel(tab: .sports, selected: router.tab == .sports)
            }
            .accessibilityIdentifier(AppTab.sports.accessibilityIdentifier)
            }

            if showDownloadsTab {
            Tab(value: AppTab.downloads) {
                TabStack(tab: .downloads) { DownloadsScreen() }
            } label: {
                TabLabel(tab: .downloads, selected: router.tab == .downloads)
            }
            // no badge: a transfer in progress is not critical news, and the
            // red oval was the loudest thing in the bar. the downloads page
            // and the title's ring already show progress.
            .accessibilityIdentifier(AppTab.downloads.accessibilityIdentifier)
            }
            #endif

            // the search role on ios: ios 26 gives search its own circle at the
            // trailing end of the bar, apart from the places, as apple's apps do.
            // apple tv keeps a plain tab, so its top bar does not change.
            Tab(value: AppTab.search, role: AppTab.searchRole(wide: isWide)) {
                TabStack(tab: .search) { SearchView() }
            } label: {
                TabLabel(tab: .search, selected: router.tab == .search)
            }
            .accessibilityIdentifier(AppTab.search.accessibilityIdentifier)

            #if os(tvOS)
            // apple tv has no account button, so settings keeps its tab there.
            Tab(value: AppTab.settings) {
                TabStack(tab: .settings) { SettingsView() }
            } label: {
                TabLabel(tab: .settings, selected: router.tab == .settings)
            }
            .accessibilityIdentifier(AppTab.settings.accessibilityIdentifier)
            #endif
        }
        .tabViewStyle(.tabBarOnly)
        .tint(Palette.primary)
        #if os(iOS)
        .background { DownloadFinishHaptic() }
        .onChange(of: showDownloadsTab) { _, shown in
            if !shown, router.tab == .downloads { router.tab = .home }
        }
        .onChange(of: showSportsTab) { _, shown in
            if !shown, router.tab == .sports { router.tab = .home }
        }
        .environment(askContexts)
        // ask is an action, not a place, so it lives in the account pill
        // and on title pages instead of the tab bar.
        .environment(\.openAskNavigator, askAction)
        .askNavigatorCover(isPresented: $askShown, context: askContext)
        #endif
        #if DEBUG
        .openingLaunchTitle(with: router)
        #endif
    }
}

extension AppTab {
    /// The role that sets Search apart at the end of the bar. iOS 26 does it
    /// for the search role; iOS 27 keeps a search tab in line with the others
    /// and sets apart the prominent role instead, so that role is used there.
    /// On iPad the search role already puts Search at the trailing end of
    /// the top bar, and the prominent role would keep it in the tab group.
    static func searchRole(wide: Bool) -> TabRole? {
        #if os(iOS)
        #if compiler(>=6.4)
        if #available(iOS 27, *), !wide { return .prominent }
        #endif
        return .search
        #else
        nil
        #endif
    }
}

extension MainTabView {
    private var isWide: Bool {
        #if os(iOS)
        sizeClass == .regular
        #else
        true
        #endif
    }

    #if os(iOS)
    /// Nil hides Ask's buttons: off in Settings, or the device cannot run it.
    private var askAction: (@MainActor () -> Void)? {
        guard settings.askNavigatorEnabled, AskAvailability.current != .unsupported else { return nil }
        return { openAsk() }
    }

    /// Opens Ask Navigator over the current tab, about the title on screen.
    private func openAsk() {
        haptics.play(.summon)
        askContext = askContexts.current
        // the overlay fades itself in instead of the system slide
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { askShown = true }
    }
    #endif
}

/// The tab's symbol and title. The symbol variant is set explicitly, because
/// the system would otherwise fill every tab icon.
struct TabLabel: View {
    let tab: AppTab
    let selected: Bool

    var body: some View {
        Label(tab.title, systemImage: tab.systemImage(selected: selected))
            .environment(\.symbolVariants, .none)
    }
}

/// One tab's navigation stack. It owns the tab's zoom namespace and maps
/// every pushed `RoutePush` to its screen.
struct TabStack<Root: View>: View {
    @Environment(AppRouter.self) private var router
    @Namespace private var zoom

    let tab: AppTab
    @ViewBuilder let root: Root

    var body: some View {
        NavigationStack(path: router.path(for: tab)) {
            root
                .navigationBackground()
                .navigationDestination(for: RoutePush.self) { push in
                    RouteDestination(push: push)
                }
        }
        .environment(\.zoomNamespace, zoom)
    }
}
