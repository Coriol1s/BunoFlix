#if os(iOS)
import NavigatorKit
import SwiftUI

// MARK: Title

/// One movie or show on the Downloads shelf, with every file saved for it:
/// the versions of a movie, or the episodes of a show in season and
/// episode order.
struct DownloadTitle: Identifiable {
    /// The movie's item ID or the show's series ID. The offline title page
    /// finds the title again by it.
    let id: String
    let isSeries: Bool
    let records: [DownloadRecord]

    /// The record whose item names the title and carries its genres.
    var lead: DownloadRecord { records[0] }

    var name: String {
        isSeries ? lead.item.seriesName ?? lead.item.name : lead.item.name
    }

    /// The first genre any file saved. A show's episodes carry the show's.
    var genre: String? {
        records.lazy.compactMap { $0.item.genres.first { !$0.isEmpty } }.first
    }

    var year: Int? { isSeries ? nil : lead.item.year }

    var receivedBytes: Int64 {
        records.reduce(Int64(0)) { total, record in
            let (sum, overflow) = total.addingReportingOverflow(max(0, record.receivedBytes))
            return overflow ? Int64.max : sum
        }
    }

    var ready: [DownloadRecord] { records.filter { $0.state == .ready } }
    var pending: [DownloadRecord] { records.filter { $0.state != .ready } }

    /// The newest file, so a title you just downloaded moves to the front.
    var added: Date { records.map(\.createdAt).max() ?? .distantPast }

    /// One phase for the whole title. Transfers show their combined
    /// progress by bytes. Otherwise a paused or failed file shows, and the
    /// title is ready only when every file is.
    var phase: DownloadPhase {
        let pending = pending
        guard !pending.isEmpty else { return .ready }
        let active = pending.filter { $0.state == .transferring || $0.state == .queued || $0.state == .waiting }
        if !active.isEmpty {
            if active.allSatisfy({ $0.state != .transferring }) {
                return active.contains { $0.state == .waiting } ? .waiting : .queued
            }
            let expected = pending.compactMap(\.expectedBytes).reduce(0, +)
            guard expected > 0 else { return .transferring(nil) }
            let received = pending.reduce(Int64(0)) { $0 + min($1.receivedBytes, $1.expectedBytes ?? $1.receivedBytes) }
            return .transferring(min(1, Double(received) / Double(expected)))
        }
        if pending.contains(where: { $0.state == .failed }) { return .failed }
        return .paused(DownloadDisplay.fraction(pending[0]))
    }

    /// What Play starts: the movie, or the first ready episode you have not
    /// finished, else the first ready episode.
    var next: DownloadRecord? {
        let ready = ready
        if isSeries {
            return ready.first { !$0.isPlayed } ?? ready.first
        }
        return ready.min { $0.positionSeconds > $1.positionSeconds }
    }

    /// The provider title the first file saved, for Home's card art.
    var artworkTitle: CatalogTitle? {
        records.lazy.compactMap(\.artworkTitle).first
    }

    /// The first saved artwork of `kind` among the title's files.
    @MainActor
    func artwork(_ kind: DownloadArtwork, in downloads: DownloadManager) -> URL? {
        records.lazy.compactMap { downloads.artworkURL(for: $0.id, kind: kind) }.first
    }

    // MARK: Grouping

    /// Shelf order: the most recently added title first.
    static func titles(_ records: [DownloadRecord]) -> [DownloadTitle] {
        Dictionary(grouping: records, by: key)
            .map { make(id: $0.key, records: $0.value) }
            .sorted { $0.added > $1.added }
    }

    static func title(id: String, in records: [DownloadRecord]) -> DownloadTitle? {
        let matching = records.filter { key($0) == id }
        return matching.isEmpty ? nil : make(id: id, records: matching)
    }

    private static func key(_ record: DownloadRecord) -> String {
        record.item.kind == .episode
            ? record.item.seriesID ?? record.item.seriesName ?? record.item.id
            : record.item.id
    }

    private static func make(id: String, records: [DownloadRecord]) -> DownloadTitle {
        let isSeries = records.contains { $0.item.kind == .episode }
        let sorted = records.sorted {
            if isSeries {
                return ($0.item.seasonNumber ?? 0, $0.item.episodeNumber ?? 0, $0.createdAt)
                    < ($1.item.seasonNumber ?? 0, $1.item.episodeNumber ?? 0, $1.createdAt)
            }
            return $0.createdAt < $1.createdAt
        }
        return DownloadTitle(id: id, isSeries: isSeries, records: sorted)
    }
}

// MARK: Card

/// A downloaded title as a Home poster card: the textless poster or a
/// backdrop cropped to 2:3 under the progressive blur, the logo and the
/// first genre. While files download, a small ring and the percent take the
/// genre's place. Online, the art comes from the metadata provider exactly
/// as on Home's `MediaCard`; offline, the saved files stand in. Without
/// either, the plain poster shows with the same status at its foot.
struct DownloadShelfCard: View {
    let title: DownloadTitle
    let width: CGFloat
    let open: () -> Void
    let play: (DownloadRecord) -> Void
    let pause: () -> Void
    let resume: () -> Void
    /// Deletes the title's files, after the card's own confirmation.
    let remove: () -> Void

    @Environment(DownloadManager.self) private var downloads
    @Environment(\.zoomNamespace) private var zoomNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(MetadataSettings.self) private var metadataSettings: MetadataSettings?

    /// Keeps "Downloaded" on the card for a moment after the last file
    /// finishes, before the genre returns.
    @State private var holdsRing = false
    @State private var confirmsRemoval = false
    /// Card art the provider lookup found, as `MediaCard` keeps it.
    @State private var foundArtwork: CardArtwork?
    /// The art on screen. It changes only once the next art has loaded, so
    /// the card never blanks or shows a half-built poster.
    @State private var shownArt: PosterArt?

    private var phase: DownloadPhase { title.phase }
    private var showsStatus: Bool { phase != .ready || holdsRing }
    var zoomID: String { "download-\(title.id)" }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                poster
                    .zoomSource(zoomID, cornerRadius: Radius.large)
                caption
            }
            .contentShape(Rectangle())
        }
        .cardButton(pressScale: !MediaZoom.isEnabled(namespace: zoomNamespace, reduceMotion: reduceMotion))
        .frame(width: width, alignment: .leading)
        .accessibilityLabel(spokenLabel)
        .accessibilityHint(title.isSeries ? "Shows the downloaded episodes" : "Shows the download")
        .accessibilityIdentifier("download-title-\(title.id)")
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
        .contextMenu { menu }
        // the dialog lives on the card, so on iOS 26 it grows out of the poster you held.
        // on the page it pointed at whatever sat in the middle of the shelf
        .confirmationDialog(DownloadRemoval.title(title), isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button(DownloadRemoval.action(title), role: .destructive, action: remove)
            Button(DownloadRemoval.keep(title), role: .cancel) {}
        } message: {
            Text(DownloadRemoval.message(title))
        }
        .onChange(of: phase.isActive) { wasActive, isActive in
            guard wasActive, !isActive, phase == .ready else { return }
            holdsRing = true
            Task {
                try? await Task.sleep(for: .seconds(2))
                holdsRing = false
            }
        }
    }

    // MARK: Poster

    /// What the poster draws: art under the logo, or the plain poster.
    struct PosterArt: Hashable {
        var sources: [URL]
        var logo: URL?
        var composed: Bool
    }

    private var poster: some View {
        let art = displayedArt
        return ZStack {
            // an empty card until the first art has loaded, so it fades in
            // once instead of showing one poster and then another.
            Palette.muted
            Group {
                if let art, art.composed {
                    ProgressiveArtwork(sources: art.sources, quality: .poster, identity: title.id)
                        .overlay(alignment: .bottom) { band(logo: art.logo) }
                        .environment(\.colorScheme, .dark)
                } else if let art {
                    ArtworkImage(sources: art.sources, identity: title.id)
                        .overlay(alignment: .bottom) { plainBand }
                }
            }
            // a new art crossfades over the old one, as home's cards do.
            .id(art)
            .transition(.opacity)
        }
        .frame(width: width, height: (width * 1.5).rounded())
        .clipShape(RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
        .task(id: artworkLookupID) { await findArtwork() }
        .task(id: artCandidates) { await settle(artCandidates) }
    }

    /// The provider title, unless the library's own metadata is chosen.
    private var catalogTitle: CatalogTitle? {
        guard metadataSettings?.preferences.usesLibraryMetadata != true else { return nil }
        return title.artworkTitle
    }

    private var cachedArtwork: CardArtwork? {
        guard let catalogTitle, MetadataClient.needsCardArtwork(catalogTitle) else { return nil }
        return metadataSettings?.client.cachedCardArtwork(for: catalogTitle)
    }

    /// The art in order of preference: the provider's composed poster, the
    /// saved backdrop under the saved logo, then the plain poster. A crop
    /// needs a logo, as on Home: a scene with the title as text reads worse
    /// than the studio poster.
    private var artCandidates: [PosterArt] {
        var candidates: [PosterArt] = []
        if let catalogTitle, let composed = MediaCard.composed(title: catalogTitle, found: foundArtwork ?? cachedArtwork) {
            candidates.append(PosterArt(sources: [composed.poster], logo: composed.logo.map(ArtworkURL.cardLogo), composed: true))
        }
        if let logo = title.artwork(.logo, in: downloads),
           let crop = title.artwork(.backdrop, in: downloads).flatMap(PosterCrop.url(backdrop:)) {
            candidates.append(PosterArt(sources: [crop], logo: logo, composed: true))
        }
        let provider = catalogTitle?.poster.map {
            ArtworkURL.candidates([$0], usage: .poster, pixelWidth: width * displayScale)
        } ?? []
        let saved = [title.artwork(.poster, in: downloads), title.artwork(.still, in: downloads)].compactMap { $0 }
        candidates.append(PosterArt(sources: provider + saved, logo: nil, composed: false))
        return candidates
    }

    /// The art on screen: what settled, else composed art already in
    /// memory, so a card made again draws its poster on the first frame.
    /// Nil until then.
    private var displayedArt: PosterArt? {
        if let shownArt { return shownArt }
        return artCandidates.first { art in
            art.composed && art.sources.first.map { ImagePipeline.shared.cached($0) != nil } == true
        }
    }

    /// Shows the best art that loads. The poster and the logo load before
    /// the swap, so both draw on the swap's first frame and fade in together.
    private func settle(_ candidates: [PosterArt]) async {
        for art in candidates {
            if art == displayedArt { break }
            if art.composed {
                guard let poster = art.sources.first else { continue }
                if ImagePipeline.shared.cached(poster) == nil, await ImagePipeline.shared.load(poster) == nil { continue }
                if let logo = art.logo, ImagePipeline.shared.cached(logo) == nil { _ = await ImagePipeline.shared.load(logo) }
            } else if let poster = art.sources.first, ImagePipeline.shared.cached(poster) == nil {
                // the plain poster is the last resort: it shows even when this
                // load fails, and the image view tries its other sources.
                _ = await ImagePipeline.shared.load(poster)
            }
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? Motion.easeOut(0.2) : Motion.reveal) { shownArt = art }
            return
        }
        guard !Task.isCancelled else { return }
        // pin what is on screen, so later cache changes never swap it unanimated.
        if shownArt == nil, let displayedArt { shownArt = displayedArt }
    }

    private var artworkLookupID: String? {
        guard let catalogTitle, MetadataClient.needsCardArtwork(catalogTitle), let metadataSettings else { return nil }
        return "\(catalogTitle.kind.rawValue):\(catalogTitle.id)-\(metadataSettings.titleRevision)-\(metadataSettings.tmdbRevision)"
    }

    /// A Cinemeta title looks up its textless poster and logo, sharing
    /// Home's cache, so the card matches the title's card on Home.
    private func findArtwork() async {
        guard let catalogTitle, MetadataClient.needsCardArtwork(catalogTitle),
              let client = metadataSettings?.client, client.findsCardArtwork else { return }
        if let cached = client.cachedCardArtwork(for: catalogTitle) {
            foundArtwork = cached
            return
        }
        let found = await client.sharedCardArtwork(for: catalogTitle)
        guard !Task.isCancelled else { return }
        foundArtwork = found
    }

    /// The logo with the genre, or the download status, under it.
    private func band(logo: URL?) -> some View {
        VStack(spacing: (width * 0.055).rounded()) {
            TitleWordmark(
                url: logo,
                title: title.name,
                slot: CGSize(width: (width * 0.8).rounded(), height: (width * 0.34).rounded()),
                alignment: .bottom,
                fallbackRole: .resumeWordmarkFallback,
                fallbackColor: .white,
                opticalSize: { [width] aspect, bounds in
                    Wordmark.posterCardSize(cardWidth: Double(width), aspect: aspect, bounds: bounds)
                }
            )
            label(bandLabel)
        }
        .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
        .padding(.bottom, (width * 0.07).rounded())
    }

    /// The download status at the foot of a saved poster, where the
    /// composed poster puts it. The poster already shows its own title and
    /// genre, so only the status shows, on a scrim that keeps it readable.
    private var plainBand: some View {
        // status always sits at the bottom of a poster, never in a corner
        label(showsStatus ? bandLabel : nil)
            .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
            .padding(.bottom, (width * 0.07).rounded())
            .frame(maxWidth: .infinity)
            .background(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                    .frame(height: (width * 0.4).rounded())
                    .opacity(showsStatus ? 1 : 0)
                    .animation(Motion.easeOut(0.2), value: showsStatus)
            }
            .environment(\.colorScheme, .dark)
    }

    /// Each label replaces the one before it whole: the old one fades out,
    /// then the new one fades in. Letters never morph between labels of
    /// different widths, and two centered labels never show over each other.
    private func label(_ shown: BandLabel?) -> some View {
        ZStack {
            Group {
                switch shown {
                case .progress: status
                case .finished: finished
                case .genre(let genre): Text(genre)
                case nil: EmptyView()
                }
            }
            .id(shown)
            .transition(labelSwap)
        }
        .animation(reduceMotion ? Motion.easeOut(0.2) : Self.labelSpring, value: shown)
        .navigatorFont(.chip)
        .foregroundStyle(.white.opacity(0.8))
        .lineLimit(1)
        // The card has a fixed size, so the label grows only so far.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private enum BandLabel: Hashable {
        case progress, finished, genre(String)
    }

    private var bandLabel: BandLabel? {
        if phase != .ready { return .progress }
        if holdsRing { return .finished }
        return title.genre.map(BandLabel.genre)
    }

    /// A soft spring with a little overshoot, so a new label lands and
    /// settles instead of blinking in.
    private static let labelSpring = Animation.spring(duration: 0.55, bounce: 0.3)

    /// The new label rises from just below, sharpens and grows into place
    /// on the spring. The old one lifts, blurs and shrinks away quickly, so
    /// the two only meet while both are soft. Reduce Motion keeps a fade.
    private var labelSwap: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .modifier(active: LabelSwap(offset: 6, scale: 0.8, blur: 5),
                                 identity: LabelSwap()),
            removal: .modifier(active: LabelSwap(offset: -6, scale: 0.9, blur: 5),
                               identity: LabelSwap())
                .animation(.easeIn(duration: 0.18))
        )
    }

    /// The checked ring and "Downloaded" arrive as one label.
    private var finished: some View {
        HStack(spacing: 5) {
            DownloadRing(phase: .ready, diameter: 11, tint: .white.opacity(0.8), track: .white.opacity(0.25), stroke: 1.4)
            Text("Downloaded")
        }
    }

    private var status: some View {
        // The episode card's facts-line rule, scaled to the 12-point
        // label: a ring a little taller than the digits, a line about as
        // heavy as the text's strokes, in the text's own color.
        HStack(spacing: 5) {
            DownloadRing(phase: phase, diameter: 11, tint: .white.opacity(0.8), track: .white.opacity(0.25), stroke: 1.4)
            Text(statusText)
                .monospacedDigit()
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : Motion.easeOut(0.2), value: phase.percent)
        }
    }

    private var statusText: String {
        switch phase {
        case let .transferring(fraction?) where fraction > 0: "\(phase.percent ?? 0)%"
        case .transferring, .preparing: "Downloading"
        // The ring's stop square already names the state, and the card's
        // spoken label still says it.
        case .paused: phase.percent.map { "\($0)%" } ?? "Paused"
        case .failed: "Failed"
        case .queued: "Queued"
        case .waiting: "Waiting"
        case .ready, .none: "Downloaded"
        }
    }

    // MARK: Caption

    private var caption: some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            Text(title.name)
                .navigatorFont(.cardTitle)
                .foregroundStyle(Palette.foreground)
                .lineLimit(1)
            subtitle
                .navigatorFont(.cardSubtitle)
                .monospacedDigit()
                .foregroundStyle(Palette.mutedForeground)
                .lineLimit(1)
        }
        .padding(.top, Spacing.s)
        .frame(width: width, alignment: .leading)
        .accessibilityHidden(true)
    }

    /// The year, as on Home's cards, or how many episodes are saved. File
    /// sizes live on the title's page and in Settings.
    private var subtitle: Text {
        if title.isSeries { return Text(DownloadDisplay.episodes(title.records.count)) }
        return Text(title.year.map(String.init) ?? "")
    }

    private var spokenLabel: String {
        var parts = [title.name]
        if let genre = title.genre { parts.append(genre) }
        if title.isSeries {
            parts.append(DownloadDisplay.episodes(title.records.count))
        } else if let year = title.year {
            parts.append(String(year))
        }
        if phase != .ready { parts.append(phase.spokenValue) }
        return parts.joined(separator: ", ")
    }

    // MARK: Menu

    @ViewBuilder private var menu: some View {
        if let next = title.next {
            Button(next.positionSeconds > 0 && !next.isPlayed ? "Resume" : "Play", systemImage: "play.fill") {
                play(next)
            }
        }
        // a transfer can be paused or picked up again from here, as on the title page
        switch transferAction {
        case .pause?:
            Button(title.pending.count == 1 ? "Pause download" : "Pause downloads", systemImage: "pause.fill", action: pause)
        case .resume?:
            Button(title.pending.contains { $0.state == .failed } ? "Retry download" : "Resume download",
                   systemImage: title.pending.contains { $0.state == .failed } ? "arrow.clockwise" : "arrow.down.circle",
                   action: resume)
        default:
            EmptyView()
        }
        Button(title.isSeries ? "Show episodes" : "Show download", systemImage: "info.circle", action: open)
        // "remove" for a file still on its way read as if it were saved; it cancels it
        Button(role: .destructive) {
            confirmsRemoval = true
        } label: {
            DestructiveMenuLabel(DownloadRemoval.action(title),
                                 systemImage: DownloadRemoval.symbol(cancels: DownloadRemoval.cancels(title)))
        }
    }

    /// Pause while any file is moving, else resume or retry a stopped one.
    private var transferAction: DownloadRingAction? {
        let actions = title.pending.map { DownloadRingAction($0, canResume: downloads.canResume($0.id)) }
        if actions.contains(.pause) { return .pause }
        return actions.contains(.resume) ? .resume : nil
    }
}

/// One side of the band's label swap.
private struct LabelSwap: ViewModifier {
    var offset: CGFloat = 0
    var scale: CGFloat = 1
    var blur: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .blur(radius: blur)
            .scaleEffect(scale)
            .offset(y: offset)
            .opacity(blur > 0 ? 0 : 1)
    }
}
#endif
