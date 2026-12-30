import NavigatorKit
import SwiftUI

// MARK: Poster card

/// A 2:3 poster with its title and year (`mobile/components/media/media-card.tsx`).
/// Tapping opens the title page; on iOS it zooms out of the poster. Without
/// the zoom (Reduce Motion, tvOS) the card presses to 97%. tvOS lifts the
/// poster on focus and keeps the caption still below it.
///
/// A TMDB or Cinemeta title draws a textless TMDB poster with its logo
/// near the bottom over a soft blur, so every card reads the same way. The
/// first genre sits under the logo, as on Apple TV.
/// TMDB rows carry that poster. A Cinemeta title looks it up when a TMDB
/// token is set. With no textless poster, a textless backdrop cropped
/// around its subject (`PosterCrop`) stands in under the logo. Without
/// either, or for a Jellyfin library poster, the card shows the ordinary
/// poster.
struct MediaCard: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(HapticsService.self) private var haptics
    @Environment(\.displayScale) private var displayScale
    @Environment(\.zoomNamespace) private var zoomNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let item: MediaItem
    let width: CGFloat
    /// Adds "Movie" or "TV Series" after the year.
    var showType = false
    var titleLines = 1
    /// A Search or catalog title: opens its catalog route and shows its poster.
    var catalog: CatalogEntry?
    var onOpen: (() -> Void)?
    var catalogPoster: URL?
    var preferPressScale = false
    var zoomSource: String?
    /// The TMDB or Cinemeta title whose textless poster and logo the card
    /// draws. Nil for Jellyfin library artwork, which stays as the server
    /// draws it.
    var artworkTitle: CatalogTitle?
    /// Draws the card 16:9, as a title page's collection rail does (the web
    /// app's landscape card). With a textless backdrop and a logo it looks
    /// like a Continue Watching card: the logo centered on the backdrop.
    /// Without them, `landscapeBackdrop`, which carries the title's own
    /// lettering, stands in.
    var landscape = false
    var landscapeBackdrop: URL?

    /// A textless poster and logo found for a title that carries none.
    @State private var foundArtwork: CardArtwork?
    /// The lookup has answered or timed out. Until then a card that may
    /// get a textless poster shows its plain surface, never the ordinary
    /// poster first.
    @State private var lookupSettled = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 0) {
                    poster
                        .zoomSource(zoomID, cornerRadius: Radius.large)
                    #if !os(tvOS)
                    caption
                    #endif
                }
                .contentShape(Rectangle())
            }
            .cardButton(pressScale: preferPressScale || !MediaZoom.isEnabled(namespace: zoomNamespace, reduceMotion: reduceMotion))
            .accessibilityLabel(accessibilityText)
            .accessibilityHint("Open title details")
            .accessibilityIdentifier(catalog.map { "media-card-\($0.id)" } ?? "poster-\(item.id)")
            .prefetchesTitle(catalog?.title, item: catalog == nil ? item : nil,
                             artwork: catalog.map { .catalog($0.title) })
            #if os(iOS)
            // the same hold as every title card: go to the title, or play it.
            .titleCardMenu(TitleCardTarget(item: item, catalog: catalog, artworkTitle: artworkTitle), onOpen: onOpen, open: open) {
                VStack(alignment: .leading, spacing: 0) {
                    poster
                    caption
                }
            }
            #endif
            #if os(tvOS)
            caption
            #endif
        }
        .frame(width: width, alignment: .leading)
    }

    private var posterSize: CGSize { CGSize(width: width, height: (width * (landscape ? 9 / 16 : 1.5)).rounded()) }

    private var zoomID: String { zoomSource ?? "poster-\(catalog?.id ?? item.id)" }

    private var poster: some View {
        Group {
            if !landscape, let own = BunoServerCopy.shared.poster(item.id, service: model.service, pixels: width * displayScale) {
                // picked by hand on the server.
                ArtworkImage(sources: [own] + posterSources, identity: item.id)
            } else if landscape, let wide = landscapeComposed {
                // the poster card's treatment turned 16:9: the logo near the foot over the
                // lower blur and dark shade. a centered logo sat on the brightest part of a
                // sunlit backdrop and lost its contrast.
                ProgressiveArtwork(sources: ArtworkURL.candidates([wide.backdrop], usage: .episode, pixelWidth: width * displayScale),
                                   quality: .poster, identity: item.id, flatSize: posterSize)
                    .overlay(alignment: .bottom) {
                        TitleWordmark(
                            url: wide.logo,
                            title: item.name,
                            slot: CGSize(width: (width * 0.56).rounded(), height: (width * 0.15).rounded()),
                            alignment: .bottom,
                            fallbackRole: .resumeWordmarkFallback,
                            fallbackColor: .white
                        )
                        .padding(.bottom, (width * 0.05).rounded())
                    }
                    .environment(\.colorScheme, .dark)
            } else if landscape {
                ArtworkImage(sources: landscapeSources, identity: item.id)
            } else if artworkPending {
                // the plain surface while the final art is on the way.
                Palette.muted
            } else if let composed {
                ProgressiveArtwork(sources: [composed.poster], quality: .poster, identity: item.id, flatSize: posterSize)
                    .overlay(alignment: .bottom) {
                        VStack(spacing: (width * 0.055).rounded()) {
                            TitleWordmark(
                                url: composed.logo.map(ArtworkURL.cardLogo),
                                title: item.name,
                                slot: CGSize(width: (width * 0.8).rounded(), height: (width * 0.34).rounded()),
                                alignment: .bottom,
                                fallbackRole: .resumeWordmarkFallback,
                                fallbackColor: .white,
                                opticalSize: { [width] aspect, bounds in
                                    Wordmark.posterCardSize(cardWidth: Double(width), aspect: aspect, bounds: bounds)
                                }
                            )
                            if let genre {
                                // The card has a fixed size, so the label
                                // grows with Dynamic Type only so far.
                                Text(genre)
                                    .navigatorFont(.chip)
                                    .foregroundStyle(.white.opacity(0.8))
                                    .lineLimit(1)
                                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                            }
                        }
                        // no live shadow: the baked shade under the logo does its job, and a
                        // shadow per card is redrawn on every frame of a scroll.
                        .padding(.bottom, (width * (genre == nil ? 0.1 : 0.07)).rounded())
                    }
                    .environment(\.colorScheme, .dark)
                    .transition(.opacity)
            } else {
                ArtworkImage(sources: posterSources, identity: item.id)
            }
        }
        .frame(width: posterSize.width, height: posterSize.height)
        .clipShape(RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
        .overlay(alignment: .topLeading) {
            let labels = !BunoUIPrefs.posterBadges ? [] : BunoMoonbaseExtras.shared.badges[item.id]
                ?? artworkTitle.flatMap { BunoMoonbaseExtras.shared.badges[$0.id] }
                ?? []
            if let badge = labels.first, !landscape {
                Text(badge)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.68), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .task(id: artworkLookupID) { await findArtwork() }
    }

    /// The textless poster and logo, when the title has them or a lookup
    /// found them. With no textless poster, a textless backdrop cropped to
    /// 2:3 stands in, but only under a logo: a scene with the title in plain
    /// text reads worse than the studio poster.
    private var composed: (poster: URL, logo: URL?)? {
        guard !landscape, let title = artworkTitle else { return nil }
        return Self.composed(title: title, found: foundArtwork ?? cachedArtwork)
    }

    static func composed(title: CatalogTitle, found: CardArtwork?) -> (poster: URL, logo: URL?)? {
        if let poster = title.textlessPoster { return (poster, title.logo ?? found?.logo) }
        let logo = found?.logo ?? title.logo
        if let poster = found?.textlessPoster { return (poster, logo) }
        if let logo, let crop = (found?.textlessBackdrop ?? title.textlessBackdrop).flatMap(PosterCrop.url(backdrop:)) {
            return (crop, logo)
        }
        return nil
    }

    // read synchronously on every layout, so a card made again (rail
    // recycling, scrolling back) draws the composed poster on its first
    // frame instead of the plain one and then a dissolve.
    private var cachedArtwork: CardArtwork? {
        guard let title = artworkTitle, MetadataClient.needsCardArtwork(title) else { return nil }
        return model.metadataSettings.client.cachedCardArtwork(for: title)
    }

    /// True while a card that may get a textless poster waits for it.
    private var artworkPending: Bool {
        !landscape && composed == nil && !lookupSettled && needsArtworkLookup && model.metadataSettings.client.findsCardArtwork
    }

    /// A TMDB title carries its textless art. A Cinemeta title looks it up.
    private var needsArtworkLookup: Bool {
        artworkTitle.map(MetadataClient.needsCardArtwork) ?? false
    }

    private var artworkLookupID: String? {
        guard let title = artworkTitle, needsArtworkLookup else { return nil }
        let settings = model.metadataSettings
        return "\(title.kind.rawValue):\(title.id)-\(settings.titleRevision)-\(settings.tmdbRevision)"
    }

    private func findArtwork() async {
        guard let title = artworkTitle, needsArtworkLookup else { return }
        let client = model.metadataSettings.client
        guard client.findsCardArtwork else { foundArtwork = nil; lookupSettled = true; return }
        // Home and Search usually found it before the card drew.
        if let cached = client.cachedCardArtwork(for: title) {
            foundArtwork = cached
            lookupSettled = true
            return
        }
        // A slow lookup shows the ordinary poster rather than an empty card.
        let timeout = Task { @MainActor in
            try? await Task.sleep(for: Self.artworkWait)
            if !Task.isCancelled { lookupSettled = true }
        }
        defer { timeout.cancel() }
        let found = await client.sharedCardArtwork(for: title)
        // Show the textless poster or crop only once it can draw on the
        // first frame, with its blur planes and its logo measured, so
        // poster, logo and genre appear together.
        if let composed = Self.composed(title: title, found: found) {
            if ImagePipeline.shared.cached(composed.poster) == nil,
               await ImagePipeline.shared.load(composed.poster) == nil {
                lookupSettled = true
                return
            }
            await Self.prepare(composed, width: width)
        }
        guard !Task.isCancelled else { return }
        // A card that timed out already shows its ordinary poster, and never swaps it.
        guard !lookupSettled else { return }
        withAnimation(reduceMotion ? nil : Motion.reveal) {
            foundArtwork = found
            lookupSettled = true
        }
    }

    /// How long a card waits for its textless poster.
    private static let artworkWait: Duration = .seconds(6)

    /// The composed poster's blur planes and its logo with the ink
    /// measurement, as `CardArtWarmer` decodes them.
    private static func prepare(_ composed: (poster: URL, logo: URL?), width: CGFloat) async {
        let size = CGSize(width: width, height: (width * 1.5).rounded())
        async let planes: Void = ProgressiveArtwork.prewarm(composed.poster, quality: .poster, size: size)
        if let logo = composed.logo.map(ArtworkURL.cardLogo), ImagePipeline.shared.cachedWordmark(logo) == nil {
            _ = await ImagePipeline.shared.wordmark(for: logo)
        }
        await planes
    }

    /// The catalog poster at mobile's display size (Metahub medium on
    /// phones), then the original URL, then the server's own poster.
    private var posterSources: [URL] {
        ArtworkURL.candidates([catalogPoster ?? catalog?.title.poster], usage: .poster, pixelWidth: width * displayScale)
            + [model.artworkURL(item.poster, points: width, scale: displayScale)].compactMap { $0 }
    }

    /// A landscape card's textless backdrop and logo, when the title has both.
    private var landscapeComposed: (backdrop: URL, logo: URL)? {
        guard let title = catalog?.title, let backdrop = title.textlessBackdrop, let logo = title.logo else { return nil }
        return (backdrop, logo)
    }

    /// The landscape card's backdrop, then the catalog title's own
    /// backdrops and poster, at the episode card's 16:9 size.
    private var landscapeSources: [URL] {
        let title = catalog?.title
        return ArtworkURL.candidates([landscapeBackdrop, title?.textlessBackdrop, title?.backdrop, title?.poster],
                                     usage: .episode, pixelWidth: width * displayScale)
            + [model.artworkURL(item.backdrop, points: width, scale: displayScale)].compactMap { $0 }
    }

    private func open() {
        haptics.play(.selection)
        onOpen?()
        router.open(catalog.map(Route.catalogTitle) ?? .title(for: item), zoomSourceID: zoomID,
                    artwork: catalog.map { .catalog($0.title) })
    }

    private var subtitle: String {
        [item.year.map(String.init), showType ? (item.kind == .series ? "TV Series" : "Movie") : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private var accessibilityText: String {
        let details = [subtitle, composed == nil ? nil : genre].compactMap { $0 }.filter { !$0.isEmpty }
        return ([item.name] + details).joined(separator: ", ")
    }

    /// The first genre, drawn under the logo on a composed poster.
    private var genre: String? {
        artworkTitle?.genres?.first { !$0.isEmpty }
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            Text(item.name)
                .navigatorFont(.cardTitle)
                .foregroundStyle(Palette.foreground)
                .lineLimit(titleLines)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .navigatorFont(.cardSubtitle)
                    .foregroundStyle(Palette.mutedForeground)
                    .lineLimit(1)
            }
        }
        .padding(.top, Spacing.s)
        .frame(width: width, alignment: .leading)
        .accessibilityHidden(true)
    }
}

/// A loading stand-in the size of a `MediaCard`: the poster, a title bar
/// on the title's line and, with `subtitle`, a shorter bar on the year's
/// line, so real cards replace it without moving.
struct PosterCardSkeleton: View {
    let width: CGFloat
    var subtitle = true

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            RoundedRectangle(cornerRadius: Radius.large, style: .continuous)
                .fill(Palette.skeleton)
                .frame(width: width, height: width * 1.5)
                .padding(.bottom, Spacing.s - Spacing.xxs)
            bar(width: width * 0.8, height: 12, line: TypeRole.cardTitle.lineHeight ?? 20)
            if subtitle {
                bar(width: width * 0.45, height: 10, line: TypeRole.cardSubtitle.lineHeight ?? 16)
            }
        }
        .frame(width: width, alignment: .leading)
    }

    private func bar(width: CGFloat, height: CGFloat, line: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: height / 2)
            .fill(Palette.skeleton)
            .frame(width: width, height: height)
            .frame(height: line)
    }
}

/// Gets poster cards' art ready before they scroll into view: the cards
/// near the screen get their logo decoded and measured and their poster
/// decoded with its blur planes, so they draw whole on the first frame.
/// The rest are downloaded to the disk cache only, which keeps memory low
/// and still skips the network when they appear. A card with no composed
/// art shows its ordinary poster, which is warmed the same way; while a
/// lookup may still find composed art, that poster is only downloaded.
@MainActor
enum CardArtWarmer {
    /// Warms `rows` of titles. `memory` cards at the start of each row are
    /// decoded; every card is downloaded. `scale` is the display scale the
    /// cards draw at, and `lookedUp` says every lookup for these titles has
    /// finished, so a title with nothing cached found nothing.
    static func warm(rows: [[CatalogTitle]], client: MetadataClient, cardWidth: CGFloat, scale: CGFloat,
                     memory: Int = 10, lookedUp: Bool = false) async {
        var decoded: [(poster: URL, logo: URL?)] = []
        var ordinary: [URL] = []
        var downloaded: [URL] = []
        for row in rows {
            for (index, title) in row.enumerated() {
                let found = MetadataClient.needsCardArtwork(title) ? client.cachedCardArtwork(for: title) : nil
                guard let composed = MediaCard.composed(title: title, found: found) else {
                    guard let poster = ordinaryPoster(title, pixelWidth: cardWidth * scale) else { continue }
                    let shows = showsOrdinaryPoster(title, found: found, findsCardArtwork: client.findsCardArtwork,
                                                    lookedUp: lookedUp)
                    if shows && index < memory { ordinary.append(poster) } else { downloaded.append(poster) }
                    continue
                }
                let logo = composed.logo.map(ArtworkURL.cardLogo)
                if index < memory {
                    decoded.append((composed.poster, logo))
                } else {
                    // a cropped backdrop is made on device from its source.
                    downloaded.append(PosterCrop.source(of: composed.poster) ?? composed.poster)
                    if let logo { downloaded.append(logo) }
                }
            }
        }
        let size = CGSize(width: cardWidth, height: (cardWidth * 1.5).rounded())
        var jobs: [@Sendable @MainActor () async -> Void] = []
        for art in decoded {
            if let logo = art.logo, ImagePipeline.shared.cachedWordmark(logo) == nil {
                jobs.append { _ = await ImagePipeline.shared.wordmark(for: logo) }
            }
            if ImagePipeline.shared.cachedFlat(art.poster, size: size, style: "poster") == nil {
                jobs.append { await ProgressiveArtwork.prewarm(art.poster, quality: .poster, size: size) }
            }
        }
        // the ordinary poster draws with ArtworkImage, which reads the pipeline's memory cache.
        for url in ordinary where ImagePipeline.shared.cached(url) == nil {
            jobs.append { _ = await ImagePipeline.shared.image(for: url) }
        }
        var seen = Set<URL>()
        for url in downloaded where seen.insert(url).inserted && ImagePipeline.shared.cached(url) == nil {
            jobs.append { await ImagePipeline.shared.download(url) }
        }
        // six at a time keeps the visible cards' own loads ahead.
        await withTaskGroup(of: Void.self) { group in
            var queue = jobs.makeIterator()
            for _ in 0..<6 {
                guard let job = queue.next() else { break }
                group.addTask { await job() }
            }
            for await _ in group {
                guard !Task.isCancelled, let job = queue.next() else { continue }
                group.addTask { await job() }
            }
        }
    }

    /// The ordinary poster a card draws first: its catalog poster at the card's size.
    nonisolated static func ordinaryPoster(_ title: CatalogTitle, pixelWidth: Double) -> URL? {
        ArtworkURL.candidates([title.poster], usage: .poster, pixelWidth: pixelWidth).first
    }

    /// Whether a card with no composed art will show its ordinary poster,
    /// rather than wait for a lookup that may still find composed art.
    nonisolated static func showsOrdinaryPoster(_ title: CatalogTitle, found: CardArtwork?, findsCardArtwork: Bool,
                                                lookedUp: Bool) -> Bool {
        !findsCardArtwork || !MetadataClient.needsCardArtwork(title) || found != nil || lookedUp
    }
}

// MARK: Continue Watching card

/// A dark 16:9 resume card (`mobile/components/home/continue-watching.tsx`):
/// the backdrop with a lower blur, the title's logo centered (or its name
/// when there is none), and a row with the progress track, the episode code
/// and the time left. Tapping opens the saved title or episode. It presses to 98.5%.
struct ContinueCard: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(HapticsService.self) private var haptics
    @Environment(\.displayScale) private var displayScale

    let entry: ContinueWatchingEntry
    let width: CGFloat
    /// The feed hides the card at once, then asks the server.
    let remove: () -> Void
    @State private var detail: CatalogTitle?
    @State private var detailRevision: Int?

    private var item: MediaItem { entry.playableItem }
    private var catalog: CatalogTitle {
        // the memory copy draws on a recycled card's first frame, before its task runs.
        CatalogTitle.merge(entry.entry.title, detail ?? entry.entry.memoryDetail(metadata: model.metadataSettings.client))
            ?? entry.entry.title
    }

    var body: some View {
        Button(action: resume) {
            face
                .environment(\.colorScheme, .dark)
                .zoomSource(zoomID, cornerRadius: Radius.card)
        }
        .cardButton(pressScale: true, scale: Motion.episodePressScale)
        .accessibilityLabel(accessibilityText)
        .accessibilityIdentifier("continue-\(item.id)")
        .prefetchesTitle(entry.entry.title, artwork: pageArtwork)
        .contentShape(.contextMenuPreview, shape)
        .task(id: "\(entry.id)-\(model.metadataSettings.titleRevision)") {
            // Drop the old provider's copy before the new one loads.
            if detailRevision != model.metadataSettings.titleRevision {
                detail = nil
                detailRevision = model.metadataSettings.titleRevision
            }
            await entry.entry.loadHomeDetail(metadata: model.metadataSettings.client) { detail = $0 }
        }
        #if os(iOS)
        .contextMenu {
            menu
        } preview: {
            face
                .environment(\.colorScheme, .dark)
                .padding(14)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: Radius.plate))
        }
        #else
        .contextMenu { menu }
        #endif
    }

    /// Mobile's `resumeCardMenu`: Resume with the episode and time left, the
    /// title page, and Remove.
    @ViewBuilder private var menu: some View {
        // UIKit reads a second Text as the item's subtitle only when the
        // label is a plain list of views, not an optional branch inside it.
        Group {
            if let subtitle = entry.resumeMenuSubtitle {
                Button(action: resume) {
                    Text("Resume")
                    Text(subtitle)
                    Image(systemName: "play.fill")
                }
            } else {
                Button(action: resume) {
                    Label("Resume", systemImage: "play.fill")
                }
            }
        }
        .accessibilityIdentifier("continue-resume")

        // the menu names the series, so leave the title page on its default episode.
        Button(action: { open(selectEpisode: false) }) {
            Label(item.kind == .episode ? "Go to Series" : "Go to Movie", systemImage: "info.circle")
        }
        .accessibilityIdentifier("continue-view-details")

        Button(role: .destructive, action: remove) {
            DestructiveMenuLabel("Remove from Continue Watching", systemImage: "minus.circle")
        }
        .accessibilityIdentifier("continue-remove")
    }

    private var height: CGFloat { (width * 9 / 16).rounded() }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.card, style: .continuous) }
    private var title: String { catalog.name }
    private var zoomID: String { "continue-\(item.id)" }
    /// Mobile's `resumeArtwork`: a textless backdrop first, then the
    /// ordinary backdrop and poster, at the 16:9 card size.
    private var artwork: [URL] {
        let candidates = ArtworkURL.candidates([catalog.textlessBackdrop], usage: .episode)
            + ArtworkURL.candidates([detail?.backdrop, entry.entry.title.backdrop, detail?.poster, entry.entry.title.poster], usage: .episode)
        var seen = Set<URL>()
        return (candidates + [model.artworkURL(item.backdrop, points: width, scale: displayScale)].compactMap { $0 })
            .filter { seen.insert($0).inserted }
    }
    private var logo: URL? {
        catalog.logo ?? URL(string: "https://images.metahub.space/logo/medium/\(catalog.id)/img")
            ?? item.logo.flatMap { model.service?.imageURL($0, maxWidth: 960) }
    }

    private var face: some View {
        ProgressiveArtwork(sources: artwork, quality: .resume, identity: item.id, flatSize: CGSize(width: width, height: height))
            .frame(width: width, height: height)
            .overlay { wordmark }
            .overlay(alignment: .bottom) { status }
            .clipShape(shape)
            .overlay { shape.strokeBorder(Palette.Resume.outline, lineWidth: 1) }
    }

    private var wordmark: some View {
        TitleWordmark(
            url: logo,
            title: title,
            slot: CGSize(width: (width * 0.78).rounded(), height: (width * 0.2025).rounded()),
            alignment: .center,
            fallbackRole: .resumeWordmarkFallback,
            fallbackColor: .white
        )
        .padding(.horizontal, Spacing.l)
    }

    private var status: some View {
        HStack(spacing: Spacing.s) {
            HStack(spacing: 6) {
                LucideIcon(.play, size: 12, filled: true)
                if let progress = entry.progress {
                    ProgressCapsule(progress: progress, track: Palette.Resume.track, fill: Palette.Resume.fill)
                }
                if let code = entry.caption {
                    Text(code)
                }
            }
            Spacer(minLength: 0)
            if let remaining = entry.timeLeft {
                Text(remaining.label)
                    .monospacedDigit()
            }
        }
        .navigatorFont(.footnote)
        .foregroundStyle(Palette.Resume.text)
        .lineLimit(1)
        .padding(.horizontal, Spacing.m)
        .padding(.top, 6)
        .padding(.bottom, Spacing.m)
    }

    private var accessibilityText: String {
        var text = "\((entry.progress ?? 0) > 0 ? "Resume" : "Play") \(title)"
        if let code = entry.caption { text += ", \(code)" }
        if let remaining = entry.timeLeft { text += ", \(remaining.spoken)" }
        return text
    }

    private var pageArtwork: TitleArtwork {
        var artwork = TitleArtwork.catalog(catalog)
        artwork.logo = logo
        return artwork
    }

    private func open(selectEpisode: Bool) {
        haptics.play(.selection)
        // The card's logo is already decoded; the backdrop is the full-size
        // one the title page draws, not the card's 16:9 crop.
        router.open(.title(for: item, selectEpisode: selectEpisode), zoomSourceID: zoomID, artwork: pageArtwork)
    }

    private func resume() {
        haptics.play(.selection)
        // BunoFlix: Settings > Home can make Continue Watching open the title page instead.
        if UserDefaults.standard.string(forKey: "bunoflix.home.continueAction") == "details" {
            router.open(.title(for: item))
        } else {
            router.open(.player(item, artwork: model.nuvioMode ? pageArtwork : nil))
        }
    }
}
