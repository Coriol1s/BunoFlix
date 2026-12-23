import NavigatorKit
import SwiftUI

/// The top-level tabs. On iOS: Home, Library, Downloads and Search, with
/// Settings behind the account button. Apple TV has no account button, so
/// Settings stays a tab there, and the library and downloads are iOS only.
enum AppTab: String, Hashable, CaseIterable {
    case home
    #if os(iOS)
    case library
    case requests
    case sports
    case downloads
    #endif
    case search
    #if os(tvOS)
    case settings
    #endif

    var title: String {
        switch self {
        case .home: "Home"
        #if os(iOS)
        case .library: "Library"
        case .requests: "Requests"
        case .sports: "Sports"
        case .downloads: "Downloads"
        #endif
        case .search: "Search"
        #if os(tvOS)
        case .settings: "Settings"
        #endif
        }
    }

    /// The SF Symbol for each state. The tab bar is the one place besides
    /// native menus that uses SF Symbols, as mobile's native tabs do. Every
    /// tab fills when selected; magnifyingglass has no fill.
    func systemImage(selected: Bool) -> String {
        switch self {
        case .home: selected ? "house.fill" : "house"
        #if os(iOS)
        // one rule for every tab, so the selected state reads the same on each.
        case .library: selected ? "rectangle.stack.fill" : "rectangle.stack"
        case .requests: selected ? "plus.circle.fill" : "plus.circle"
        case .sports: selected ? "trophy.fill" : "trophy"
        case .downloads: selected ? "arrow.down.circle.fill" : "arrow.down.circle"
        #endif
        case .search: "magnifyingglass"
        #if os(tvOS)
        case .settings: "gearshape"
        #endif
        }
    }

    /// Stable accessibility IDs, such as `tab-downloads`.
    var accessibilityIdentifier: String { "tab-\(rawValue)" }
}

/// One pushed route plus the card it zooms out of, if any, and the artwork
/// the tapped hero or card already shows.
struct RoutePush: Hashable {
    let route: Route
    var zoomSourceID: String?
    var artwork: TitleArtwork?
}

/// The backdrop and logo a hero or card already shows for a title. The
/// title page draws them from its first frame, from the image cache, and
/// keeps them. It does not wait for its details, fetch the art again, or
/// swap to another source's art once the details arrive.
typealias TitleArtwork = PlayerArtwork

extension PlayerArtwork {
    /// A catalog title's art as the Home hero draws it: the first hero
    /// candidate already in the image cache (the one on screen), else the
    /// first candidate, and the title's logo.
    @MainActor
    static func catalog(_ title: CatalogTitle) -> TitleArtwork {
        let sources = ArtworkURL.hero(title)
        return TitleArtwork(backdrop: sources.first { ImagePipeline.shared.cached($0) != nil } ?? sources.first,
                            logo: title.logo, imdbID: title.id, tmdbID: title.tmdbID)
    }
}

/// Owns navigation: the selected tab, one path per tab, and full-screen
/// playback. Screens never build `NavigationLink`s to concrete views; they
/// ask the router to open a `Route`:
///
///     @Environment(AppRouter.self) private var router
///     router.open(.title(for: item), zoomSourceID: zoomID, artwork: artwork)
///
/// `.player` routes present the full-screen player instead of pushing.
@MainActor
@Observable
final class AppRouter {
    var tab: AppTab = .home
    private var paths: [AppTab: NavigationPath] = [:]
    @ObservationIgnored let playback: PlaybackController

    init(playback: PlaybackController) {
        self.playback = playback
    }

    /// Pushes `route` on the selected tab, or presents the player.
    /// `artwork` hands a title page the art its hero or card already shows.
    func open(_ route: Route, zoomSourceID: String? = nil, artwork: TitleArtwork? = nil) {
        if case let .player(item, mediaSourceID, artwork) = route {
            playback.play(item, mediaSourceID: mediaSourceID, artwork: artwork)
            return
        }
        paths[tab, default: NavigationPath()].append(RoutePush(route: route, zoomSourceID: zoomSourceID, artwork: artwork))
    }

    /// Pops the tab back to its root screen.
    func popToRoot(_ tab: AppTab? = nil) {
        paths[tab ?? self.tab] = NavigationPath()
    }

    /// Clears every stack, for sign out.
    func reset() {
        paths = [:]
        tab = .home
    }

    func path(for tab: AppTab) -> Binding<NavigationPath> {
        Binding(
            get: { self.paths[tab] ?? NavigationPath() },
            set: { self.paths[tab] = $0 }
        )
    }
}

/// Owns the full-screen player so any screen can start playback. The
/// router's `.player` route calls `play(_:mediaSourceID:)`.
@MainActor
@Observable
final class PlaybackController {
    var request: PlaybackRequest?

    /// Plays an item. `mediaSourceID` picks one of its versions from
    /// `JellyfinService.mediaVersions(for:)`; nil plays the server's default.
    /// The player fades in over the app, as on mobile, instead of sliding up.
    func play(_ item: MediaItem, mediaSourceID: String? = nil, artwork: PlayerArtwork? = nil, startSeconds: Double? = nil,
              sceneMatches: [BunoSceneMoment] = []) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            request = PlaybackRequest(item: item, mediaSourceID: mediaSourceID, artwork: artwork, startSeconds: startSeconds,
                                      sceneMatches: sceneMatches)
        }
    }

    /// Plays a live channel.
    func playLive(_ match: LiveMatch, artwork: URL?) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { request = PlaybackRequest(live: match, artwork: artwork) }
    }

    #if os(iOS)
    /// Open a verified local download without resolving an online stream.
    func playDownload(_ record: DownloadRecord) {
        let downloads = DownloadManager.shared
        guard downloads.localURL(for: record.id) != nil else { return }
        // The saved backdrop and logo, as the title page shows them.
        let backdrop = downloads.artworkURL(for: record.id, kind: .backdrop)
            ?? downloads.artworkURL(for: record.id, kind: .still)
            ?? downloads.artworkURL(for: record.id)
        let logo = downloads.artworkURL(for: record.id, kind: .logo)
        let artwork = backdrop.map { PlayerArtwork(backdrop: $0, logo: logo) }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            request = PlaybackRequest(item: record.item, mediaSourceID: record.mediaSourceID,
                                      artwork: artwork, downloadID: record.id)
        }
    }
    #endif
}

// MARK: Zoom transitions

extension EnvironmentValues {
    /// The namespace card zoom transitions use. Each tab's stack sets its own.
    @Entry var zoomNamespace: Namespace.ID?
}

extension View {
    /// Marks the view a pushed title page zooms out of (iOS 18 and later).
    /// The zoom clips to `cornerRadius` so it matches the card. A no-op on
    /// tvOS, without a namespace, or with no ID.
    ///
    /// The clip also applies at rest. A pill or round button passes half its
    /// height with the `.circular` style, which draws an exact capsule; a
    /// continuous corner that large cannot fit and draws pointed ends.
    ///
    /// A Liquid Glass button passes `clipsContent: false`. Its glass grows
    /// past its bounds when pressed, and the clip would hold the capsule at
    /// its resting size while only the label scaled. The zoom then starts
    /// from a clear shape behind the button, with the same frame and corners.
    func zoomSource(
        _ id: String?,
        cornerRadius: CGFloat = Radius.large,
        style: RoundedCornerStyle = .continuous,
        clipsContent: Bool = true
    ) -> some View {
        modifier(ZoomSourceModifier(id: id, cornerRadius: cornerRadius, style: style, clipsContent: clipsContent))
    }

    /// The destination side of the zoom. `RouteDestination` applies it.
    func zoomDestination(_ id: String?) -> some View {
        modifier(ZoomDestinationModifier(id: id))
    }
}

/// True where cards zoom into title pages: iOS, inside a tab stack, without
/// Reduce Motion. Cards drop their own press scale while the zoom owns the
/// tap, as on mobile.
struct MediaZoom {
    static func isEnabled(namespace: Namespace.ID?, reduceMotion: Bool) -> Bool {
        #if os(iOS)
        namespace != nil && !reduceMotion
        #else
        false
        #endif
    }
}

private struct ZoomSourceModifier: ViewModifier {
    @Environment(\.zoomNamespace) private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let id: String?
    let cornerRadius: CGFloat
    let style: RoundedCornerStyle
    let clipsContent: Bool

    func body(content: Content) -> some View {
        #if os(iOS)
        if let id, let namespace, MediaZoom.isEnabled(namespace: namespace, reduceMotion: reduceMotion) {
            if clipsContent {
                content.matchedTransitionSource(id: id, in: namespace) { source in
                    source.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: style))
                }
            } else {
                content.background {
                    Color.clear.matchedTransitionSource(id: id, in: namespace) { source in
                        source.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: style))
                    }
                }
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private struct ZoomDestinationModifier: ViewModifier {
    @Environment(\.zoomNamespace) private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let id: String?

    func body(content: Content) -> some View {
        #if os(iOS)
        if let id, let namespace, MediaZoom.isEnabled(namespace: namespace, reduceMotion: reduceMotion) {
            content.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

// MARK: Destinations

extension View {
    /// Paints the navigation container with the page background, so the
    /// system background never shows around a screen or during a zoom.
    /// tvOS has no navigation container background; it uses a plain one.
    @ViewBuilder
    func navigationBackground() -> some View {
        #if os(iOS)
        containerBackground(Palette.background, for: .navigation)
        #else
        background(Palette.background)
        #endif
    }
}

/// The screen for a pushed route. The tab bar stays visible, as in Photos and
/// the TV app. `.toolbar(.hidden, for: .tabBar)` does not follow the back
/// swipe: the bar disappears for the whole swipe and snaps back only when the
/// pop ends.
struct RouteDestination: View {
    let push: RoutePush

    var body: some View {
        content
            // Our background, not the system one, shows wherever the screen
            // does not draw, including during and after a zoom.
            .navigationBackground()
            .zoomDestination(push.zoomSourceID)
    }

    @ViewBuilder
    private var content: some View {
        switch push.route {
        case let .movie(item), let .series(item):
            TitleScreen(item: item, artwork: push.artwork)
        case let .episode(series, season, episode):
            // The show's page with that season shown and the episode set for Play.
            TitleScreen(item: series, episode: EpisodeCoordinates(season: season, episode: episode), artwork: push.artwork)
        case let .catalogTitle(entry):
            // A Search title from the public catalog, which need not be in
            // the library or have a signed-in server behind it.
            CatalogTitleView(entry: entry, artwork: push.artwork ?? .catalog(entry.title))
        case .licenses:
            LicensesView()
        case let .license(id):
            LicenseView(id: id)
        case let .metadataCredential(id):
            MetadataCredentialView(id: id)
        case .authorizeDevice:
            AuthorizeDeviceView()
        case .settings:
            SettingsView()
        case let .downloadedTitle(id):
            #if os(iOS)
            DownloadedTitleScreen(titleID: id)
            #else
            EmptyView()
            #endif
        case let .collection(id, name):
            #if os(iOS)
            CollectionScreen(id: id, name: name)
            #else
            EmptyView()
            #endif
        case let .liveGroup(id, name):
            #if os(iOS)
            LiveGroupScreen(id: id, name: name)
            #else
            EmptyView()
            #endif
        case .player:
            // The router presents the player full screen; it is never pushed.
            EmptyView()
        }
    }
}

extension PlaybackRequest {
    init(live match: LiveMatch, artwork: URL?) {
        self.init(item: MediaItem(id: match.channelID, kind: .movie, name: match.title), mediaSourceID: nil,
                  artwork: artwork.map { PlayerArtwork(backdrop: $0, logo: nil) }, live: match)
    }
}
