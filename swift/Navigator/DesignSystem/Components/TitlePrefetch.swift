import NavigatorKit
import SwiftUI
import UIKit

/// Gets a title page ready while its card is on screen, so a tap opens it
/// whole: the logo, the backdrop and its blur, the details and, for a Search
/// title, whether the library has it.
///
/// For each title, once per metadata source and appearance:
/// - A catalog title (TMDB, Cinemeta): its details, unless already saved on
///   the device, and whether the signed-in library has it. A title the
///   library has opens straight as the library page (`libraryItem(for:)`).
/// - A library title: the page's first load (details, seasons, episodes)
///   through `TitleModel.warm`, kept in memory as the page's first frame.
///   This works for every metadata source, Jellyfin's included.
/// - The logo and backdrop the page will draw, decoded, with the backdrop's
///   blur planes made at the title page's size.
/// - In light mode, the plain logo (`PlainLogos`).
///
/// Lazy grids and rails make only the cards near the screen, so a card that
/// appears is about to be seen. Titles load `width` at a time, newest first,
/// so the cards in view win over cards scrolled past. A card that leaves the
/// screen before its turn is dropped, and so are the oldest requests past
/// `queueLimit`. Each title costs a few requests one time, which keeps TMDB
/// far under its limits (about 40 requests a second and 20 at once).
@MainActor
final class TitlePrefetch {
    static let shared = TitlePrefetch()

    struct Request {
        /// The provider title, for a catalog card.
        var catalog: CatalogTitle?
        /// The library item, when the card knows it.
        var item: MediaItem?
        /// What the card hands to the title page.
        var artwork: TitleArtwork?
        let metadata: MetadataClient
        let revision: Int
        let service: JellyfinService?
        let tmdbToken: String?
        let light: Bool
        let scale: CGFloat

        var key: String {
            let id = item.map { "item:\($0.id)" } ?? catalog.map { "\($0.kind.rawValue):\($0.id)" } ?? ""
            return "\(revision):\(light):\(service.map { "\(ObjectIdentifier($0).hashValue)" } ?? "-"):\(id)"
        }
    }

    static let width = 4
    static let queueLimit = 24

    /// True while Home is moving. Loading and decoding title pages waits, so
    /// the scroll has the processor to itself.
    var isScrolling = false {
        didSet { if oldValue, !isScrolling { pump() } }
    }

    private var queue: [Request] = []
    private var running = 0
    private var finished: Set<String> = []
    /// Library items found for catalog titles, per server.
    private var libraryItems: [String: MediaItem] = [:]
    /// The backdrop each warmed page draws, decoded only when its card is
    /// pressed (`pressBegan`).
    private var backdrops: [String: (url: URL, size: CGSize)] = [:]

    func request(_ request: Request) {
        guard request.item != nil || request.catalog?.id.hasPrefix("tt") == true,
              !finished.contains(request.key) else { return }
        queue.removeAll { $0.key == request.key }
        queue.append(request)
        if queue.count > Self.queueLimit { queue.removeFirst(queue.count - Self.queueLimit) }
        pump()
    }

    /// Drops a request that has not started.
    func cancel(_ request: Request) {
        queue.removeAll { $0.key == request.key }
    }

    /// A card was pressed: decode its page's backdrop and make the blur
    /// planes while the press and the zoom run.
    func pressBegan(_ request: Request) {
        guard let backdrop = backdrops[request.key] else { return }
        Task { await ProgressiveArtwork.prewarm(backdrop.url, quality: .full, size: backdrop.size) }
    }

    /// The library item found for a catalog title on this server, so its
    /// page opens as the library page instead of turning into it.
    func libraryItem(for title: CatalogTitle, service: JellyfinService?) -> MediaItem? {
        guard let service else { return nil }
        return libraryItems[Self.libraryKey(title, service: service)]
    }

    private static func libraryKey(_ title: CatalogTitle, service: JellyfinService) -> String {
        "\(ObjectIdentifier(service).hashValue):\(title.kind.rawValue):\(title.id)"
    }

    private func pump() {
        while !isScrolling, running < Self.width, !queue.isEmpty {
            let next = queue.removeFirst()
            guard finished.insert(next.key).inserted else { continue }
            running += 1
            Task {
                await run(next)
                running -= 1
                pump()
            }
        }
    }

    private func run(_ request: Request) async {
        // The plain logo needs only the IMDb ID, so it runs alongside.
        let knownTitle = request.catalog.flatMap { PlainLogoTitle(kind: $0.kind, imdbID: $0.id, tmdbID: $0.tmdbID) }
        let plain = Task { await Self.warmPlainLogo(knownTitle, request: request) }

        // A catalog title's provider details and its library item, at once.
        let catalog = request.catalog.flatMap { $0.id.hasPrefix("tt") ? $0 : nil }
        let provider = Task { () -> CatalogTitle? in
            guard let catalog else { return nil }
            if let saved = await request.metadata.cachedTitle(kind: catalog.kind, imdbID: catalog.id), saved.logo != nil {
                return saved
            }
            return try? await request.metadata.title(kind: catalog.kind, imdbID: catalog.id)
        }
        let found = Task { () -> MediaItem? in
            if let item = request.item { return item }
            guard let catalog, let service = request.service else { return nil }
            return await self.findLibraryItem(catalog, service: service)
        }

        // A title the library lacks opens as the catalog page: its art.
        let catalogArt = Task {
            guard let title = await provider.value, await found.value == nil else { return }
            await self.warmArt(artwork: request.artwork, details: TitleDetails(catalog: title, item: title.mediaSummary),
                               item: title.mediaSummary, request: request)
        }

        // A library title: its page's first load, then the art that page draws.
        if let item = await found.value, let service = request.service, item.kind == .movie || item.kind == .series {
            let model = TitleModel(summary: item)
            if !TitleModel.isSaved(id: item.id, revision: request.revision) {
                await model.warm(service: service, metadata: request.metadata)
            }
            let details = model.loadedDetails
            await warmArt(artwork: request.artwork, details: details, item: item, request: request)
            // A library title learns its IMDb ID from its details.
            if knownTitle == nil, let details {
                await Self.warmPlainLogo(PlainLogoTitle(kind: item.kind == .series ? .series : .movie,
                                                        imdbID: details.imdbID, tmdbID: details.tmdbID), request: request)
            }
        }
        await catalogArt.value
        await plain.value
    }

    private func findLibraryItem(_ catalog: CatalogTitle, service: JellyfinService) async -> MediaItem? {
        let key = Self.libraryKey(catalog, service: service)
        if let item = libraryItems[key] { return item }
        guard case let .available(id)? = try? await service.libraryAvailability(for: catalog),
              let item = try? await service.loadItem(id: id) else { return nil }
        if libraryItems.count > 200 { libraryItems.removeAll() }
        libraryItems[key] = item
        return item
    }

    /// Decodes the page's logo, and downloads its backdrop without decoding
    /// it: a screen of full-size backdrops would fill memory.
    private func warmArt(artwork: TitleArtwork?, details: TitleDetails?, item: MediaItem, request: Request) async {
        let size = ProgressiveArtwork.lastFullSize ?? Self.estimatedBackdropSize()
        let pixels = max(size.width, size.height * 16 / 9) * request.scale
        let backdrop = TitleScreen.backdropURL(artwork: artwork, details: details, item: item,
                                               service: request.service, pixels: pixels)
        let logo = TitleScreen.logoURL(artwork: artwork, details: details, item: item, service: request.service)
        if let backdrop {
            if backdrops.count > 200 { backdrops.removeAll() }
            backdrops[request.key] = (backdrop, size)
        }
        let logoTask = Task { if let logo { _ = await ImagePipeline.shared.wordmark(for: logo) } }
        if let backdrop { await ImagePipeline.shared.download(backdrop) }
        await logoTask.value
    }

    private static func warmPlainLogo(_ title: PlainLogoTitle?, request: Request) async {
        guard request.light, let title, let url = await PlainLogos.shared.url(for: title, token: request.tmdbToken) else { return }
        _ = await ImagePipeline.shared.wordmark(for: url)
    }

    /// The title page header size before any title page has been drawn.
    private static func estimatedBackdropSize() -> CGSize {
        let window = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.bounds.size }
            .first ?? CGSize(width: 402, height: 874)
        let roomy = window.width >= 700
        let height = TitleLayout.artworkHeight(width: window.width, height: window.height, roomy: roomy)
            + TitleLayout.artworkOverlap(roomy: roomy, height: window.height) - 4
        return CGSize(width: window.width, height: height)
    }
}

extension View {
    /// Gets a title page ready while this card is on screen. See
    /// `TitlePrefetch`. Pass the catalog title, the library item, or both.
    func prefetchesTitle(_ catalog: CatalogTitle?, item: MediaItem? = nil, artwork: TitleArtwork? = nil) -> some View {
        modifier(TitlePrefetchModifier(catalog: catalog, item: item, artwork: artwork))
    }
}

private struct TitlePrefetchModifier: ViewModifier {
    let catalog: CatalogTitle?
    let item: MediaItem?
    let artwork: TitleArtwork?

    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        content
            .onAppear { if let request { TitlePrefetch.shared.request(request) } }
            .onDisappear { if let request { TitlePrefetch.shared.cancel(request) } }
            .environment(\.cardPressBegan) { if let request { TitlePrefetch.shared.pressBegan(request) } }
    }

    private var request: TitlePrefetch.Request? {
        guard catalog != nil || item != nil else { return nil }
        let settings = app.metadataSettings
        return TitlePrefetch.Request(catalog: catalog, item: item, artwork: artwork,
                                     metadata: settings.client, revision: settings.titleRevision,
                                     service: app.nuvioMode ? nil : app.service, tmdbToken: settings.preferences.tmdbToken,
                                     light: colorScheme == .light, scale: displayScale)
    }
}
