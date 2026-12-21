#if os(iOS)
import NavigatorKit
import SwiftUI

// parity: downloads.offline-title
/// A downloaded movie or show, laid out like its title page: the backdrop,
/// logo, type and genres, the fact chips, Play, the synopsis and credits,
/// then the season menu over one rail. The rail holds only the saved
/// episodes. The art and episodes come from the files on the device; the
/// facts load as on the title page and come from its saved copy offline.
struct DownloadedTitleScreen: View {
    let titleID: String

    @Environment(AppModel.self) private var app
    @Environment(DownloadManager.self) private var downloads
    @Environment(PlaybackController.self) private var playback
    @Environment(HapticsService.self) private var haptics
    @Environment(MetadataSettings.self) private var metadataSettings: MetadataSettings?
    @Environment(\.dismiss) private var dismiss
    // a regular width ipad shows the floating tab bar, whose row back joins, as on title pages.
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var header = TitleHeaderState()
    @State private var scrollEdgeShown = false
    @State private var logoAnalysis: WordmarkAnalysis?
    /// Provider logo confirmed loadable, so offline sessions fall back cleanly
    /// to the saved local logo sidecar instead of showing text.
    @State private var resolvedProviderLogo: URL?
    @State private var loadingProviderLogo = false
    @State private var downloadState = TitleDownloadState()
    @State private var removal: DownloadTitle?
    @State private var episodeRemoval: DownloadRecord?
    @State private var resuming: Set<UUID> = []
    @State private var errorMessage: String?
    /// The title as it last had files, drawn while the page closes.
    @State private var lastTitle: DownloadTitle?
    /// The title page's details: ratings, seasons, synopsis and credits.
    @State private var model: TitleModel?
    /// The season the menu shows; nil follows Play's episode.
    @State private var chosenSeason: Int?

    var body: some View {
        let live = DownloadTitle.title(id: titleID, in: downloads.records(for: app.downloadAccount))
        // once the last file goes, keep drawing it while the page pops; it went blank mid-swipe
        let title = live ?? lastTitle
        Group {
            if let title {
                page(title)
            } else {
                Palette.background.ignoresSafeArea()
            }
        }
        .background(Palette.background)
        .toolbar(.hidden, for: .navigationBar)
        .background { InteractivePopGesture(isEnabled: true) }
        // Every file is gone, from here or from the shelf.
        .onChange(of: live == nil) { _, gone in
            if gone { dismiss() }
        }
        .onChange(of: live?.records.map(\.id) ?? [], initial: true) {
            if let live { lastTitle = live }
        }
        // the same load as the title page, which first draws its saved copy
        .task(id: "\(titleID)-\(metadataSettings?.titleRevision ?? 0)") {
            guard let title else { return }
            let model = model ?? TitleModel(summary: Self.summary(title))
            self.model = model
            guard let service = app.service else { return }
            await model.load(service: service, metadata: metadataSettings?.client ?? MetadataClient())
        }
        .task(id: providerMetadata?.logo) {
            guard let remote = providerMetadata?.logo else {
                resolvedProviderLogo = nil
                loadingProviderLogo = false
                return
            }
            if ImagePipeline.shared.cached(remote) != nil {
                resolvedProviderLogo = remote
                loadingProviderLogo = false
                return
            }
            loadingProviderLogo = true
            defer { loadingProviderLogo = false }
            if await ImagePipeline.shared.image(for: remote) != nil, !Task.isCancelled {
                resolvedProviderLogo = remote
            }
        }
        .task(id: title.flatMap(logoURL)) {
            guard let logo = title.flatMap(logoURL) else {
                logoAnalysis = nil
                return
            }
            logoAnalysis = ImagePipeline.shared.cachedWordmark(logo)
            if logoAnalysis == nil { logoAnalysis = await ImagePipeline.shared.wordmark(for: logo) }
        }
        .alert("Downloads", isPresented: Binding(
            get: { errorMessage != nil || downloadState.errorMessage != nil },
            set: { if !$0 { errorMessage = nil; downloadState.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? downloadState.errorMessage ?? "")
        }
        .accessibilityIdentifier("downloaded-title-\(titleID)")
    }

    // MARK: Page

    private var providerMetadata: CatalogTitle? {
        guard metadataSettings?.preferences.usesLibraryMetadata != true else { return nil }
        return model?.details?.metadata
    }

    private func displayName(_ title: DownloadTitle) -> String {
        if let name = providerMetadata?.name.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return title.name
    }

    private func logoURL(_ title: DownloadTitle) -> URL? {
        if let remote = providerMetadata?.logo,
           resolvedProviderLogo == remote || ImagePipeline.shared.cached(remote) != nil {
            return remote
        }
        return title.artwork(.logo, in: downloads)
    }

    private func plainLogoTitle(_ title: DownloadTitle) -> PlainLogoTitle? {
        guard let provider = providerMetadata else { return nil }
        return PlainLogoTitle(kind: title.isSeries ? .series : .movie,
                              imdbID: model?.details?.imdbID ?? provider.id,
                              tmdbID: provider.tmdbID ?? model?.details?.tmdbID)
    }

    private func backdropSources(_ title: DownloadTitle) -> [URL] {
        var sources: [URL] = []
        if let provider = providerMetadata {
            sources.append(contentsOf: ArtworkURL.hero(provider))
        }
        let local = [
            title.artwork(.backdrop, in: downloads),
            title.artwork(.still, in: downloads),
            title.artwork(.poster, in: downloads),
        ].compactMap { $0 }
        for url in local where !sources.contains(url) {
            sources.append(url)
        }
        return sources
    }

    private func page(_ title: DownloadTitle) -> some View {
        GeometryReader { proxy in
            let metrics = LayoutMetrics(container: proxy)
            let page = TitlePageGeometry(metrics: metrics, topInset: proxy.safeAreaInsets.top,
                                         windowTopInset: TitleScreen.windowTopInset,
                                         tabBarOnTop: sizeClass == .regular, logo: logoAnalysis)
            let name = displayName(title)
            let logo = logoURL(title)
            let plain = plainLogoTitle(title)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    hero(title, name: name, logo: logo, plainTitle: plain, page: page)
                    details(title, page: page)
                        .padding(.bottom, Spacing.xxl)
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
            .headerScrollEdge(height: page.toolbar.height, shown: scrollEdgeShown) {
                TitleToolbar(header: header, page: page, title: name, logoURL: logo,
                             plainTitle: plain, waitsForPlainTitle: false, back: { dismiss() })
            }
            .ignoresSafeArea(edges: .top)
        }
    }

    private func hero(_ title: DownloadTitle, name: String, logo: URL?, plainTitle: PlainLogoTitle?,
                      page: TitlePageGeometry) -> some View {
        return TitleIdentity(header: header, url: logo, title: name, plainTitle: plainTitle,
                             waitsForPlainTitle: false,
                             waitsForLogo: logo == nil && loadingProviderLogo,
                             page: page)
            .padding(.top, page.topInset + 48)
            .padding(.bottom, page.identityGap)
            .frame(maxWidth: .infinity, minHeight: page.artworkHeight, alignment: .bottom)
            .background(alignment: .top) {
                TitleBackdrop(header: header, sources: backdropSources(title), identity: title.id,
                              height: page.artworkHeight + page.overlap - 4)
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

    private func details(_ title: DownloadTitle, page: TitlePageGeometry) -> some View {
        let metrics = page.metrics
        let roomy = page.roomy
        return VStack(alignment: .leading, spacing: roomy ? 32 : 20) {
            summary(title, page: page)
                .frame(maxWidth: TitleLayout.contentMaxWidth(roomy: roomy).map { CGFloat($0) }, alignment: roomy ? .leading : .center)
                .frame(maxWidth: .infinity, alignment: roomy ? .leading : .center)
                .padding(.horizontal, metrics.gutter)
            if title.isSeries {
                episodes(title, metrics: metrics)
            }
            // facts about what you saved, as on the title page; More like
            // this is left out because it leads away from the downloads
            if let cast = model?.details?.cast, !cast.isEmpty {
                CastRail(people: cast, metrics: metrics)
            }
            if title.isSeries, let networks = model?.details?.networks, !networks.isEmpty {
                NetworkCredits(networks: networks, metrics: metrics)
            }
        }
    }

    /// The title page's top half: identity line, fact chips, Play, the
    /// synopsis and the credits.
    private func summary(_ title: DownloadTitle, page: TitlePageGeometry) -> some View {
        let roomy = page.roomy
        let facts = model.map { TitleFacts.Content(model: $0) } ?? TitleFacts.Content()
        return VStack(alignment: roomy ? .leading : .center, spacing: 20) {
            // the title page's spacing: the line reads with the logo, the
            // chips a step under it
            VStack(alignment: roomy ? .leading : .center, spacing: Spacing.l) {
                MetadataLine(parts: identityLine(title), role: roomy ? .metadataWide : .metadata,
                             alignment: roomy ? .leading : .center)
                    .padding(.top, page.metrics.heroIdentityGap - page.identityGap)
                if facts != TitleFacts.Content() {
                    TitleFacts(content: facts, centered: !roomy)
                }
            }
            .frame(maxWidth: .infinity, alignment: roomy ? .leading : .center)
            // The title page's action row: Play, then one round button.
            // A movie still on its way has no Play yet, so its Download
            // pill shows the transfer instead.
            Group {
                if let next = title.next {
                    HStack(spacing: Spacing.s) {
                        OfflinePlayButton(record: next, showsEpisode: title.isSeries) { play(next) }
                            .frame(width: roomy ? nil : Self.playWidth(title, bodyWidth: page.bodyWidth))
                        manageButton(title)
                    }
                } else if !title.isSeries {
                    TitleDownloadButton(item: title.lead.item, state: downloadState)
                }
            }
            .frame(maxWidth: TitleLayout.actionsMaxWidth(roomy: roomy).map { CGFloat($0) })
            if let overview = overview(title) {
                Synopsis(text: overview)
            }
            credits(width: page.bodyWidth)
        }
    }

    /// The show's own summary, as the title page builds it: a show's
    /// episodes carry the show's genres but not its other facts.
    private static func summary(_ title: DownloadTitle) -> MediaItem {
        guard title.isSeries else { return title.lead.item }
        return MediaItem(id: title.id, kind: .series, name: title.name, genres: title.lead.item.genres)
    }

    /// "TV show · Comedy · Drama", as on the title page and the Home hero.
    private func identityLine(_ title: DownloadTitle) -> [String] {
        var item = model?.item ?? Self.summary(title)
        if let genres = model?.details?.genres, !genres.isEmpty { item.genres = genres }
        return HeroPresentation.metadata(for: item, rating: false)
    }

    /// "3 episodes · 5.74 GB" or "21 GB".
    private static func saved(_ records: [DownloadRecord], episodes: Bool) -> String {
        let bytes = records.reduce(Int64(0)) { $0 + max(0, $1.receivedBytes) }
        return ((episodes ? [DownloadDisplay.episodes(records.count)] : []) + [DownloadDisplay.bytes(bytes)])
            .joined(separator: " · ")
    }

    private func overview(_ title: DownloadTitle) -> String? {
        let text = model?.details?.overview ?? (title.isSeries ? nil : title.lead.item.overview)
        return text?.isEmpty == false ? text : nil
    }

    @ViewBuilder
    private func credits(width: CGFloat) -> some View {
        let crew = model?.details?.crew ?? []
        let creators = TitleScreen.names(crew, credit: "Creator")
        let directors = TitleScreen.names(crew, credit: "Director")
        let writers = TitleScreen.names(crew, credit: "Writer")
        if !creators.isEmpty || !directors.isEmpty || !writers.isEmpty {
            // as on the title page: the credits read with the synopsis
            TitleCredits(creators: creators, directors: directors, writers: writers, width: width)
                .padding(.top, -Spacing.s)
        }
    }

    /// Play is as wide as on the title page, where it shares the row with
    /// Shuffle, Watched and Like for a show, or Watched and Like for a
    /// movie. The offline row is then centered under the logo.
    private static func playWidth(_ title: DownloadTitle, bodyWidth: CGFloat) -> CGFloat {
        let buttons: CGFloat = title.isSeries ? 3 : 2
        return max(ControlMetrics.minHeight * 3, bodyWidth - buttons * (ControlMetrics.minHeight + Spacing.s))
    }

    // MARK: Episodes

    /// The title page's season menu over one rail of cards. The menu
    /// lists only seasons with saved episodes, and the rail only those
    /// episodes, so episodes 1, 3 and 5 show as those three cards.
    private func episodes(_ title: DownloadTitle, metrics: LayoutMetrics) -> some View {
        let layout = EpisodeCardLayout(availableWidth: metrics.width, fontScale: TypeRole.body.fontScale(at: dynamicTypeSize))
        let bySeason = Dictionary(grouping: title.records) { $0.item.seasonNumber ?? 0 }
        let numbers = bySeason.keys.sorted()
        let fallback = title.next?.item.seasonNumber ?? numbers.first ?? 0
        let season = chosenSeason.flatMap { numbers.contains($0) ? $0 : nil } ?? fallback
        let seasons = numbers.map { number in
            // the show's own season names when the details have them
            model?.seasons.first { $0.number == number }
                ?? SeriesSeason(id: "\(title.id)-\(number)", number: number, name: nil, episodeCount: nil)
        }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.s) {
                SeasonMenu(seasons: seasons, selected: season) { chosenSeason = $0 }
                Spacer(minLength: Spacing.m)
                // what this season holds on the device, beside the episodes
                // it counts; the title page has no place for it up top
                Text(Self.saved(bySeason[season] ?? [], episodes: true))
                    .navigatorFont(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(Palette.mutedForeground)
                    .lineLimit(1)
            }
            .padding(.horizontal, metrics.gutter)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: EpisodeCardLayout.gap) {
                    ForEach(bySeason[season] ?? []) { record in
                        if let card = card(record, title: title, layout: layout) {
                            card
                                // on the card, so the dialog grows out of the episode you held,
                                // not from wherever the finger last touched
                                .confirmationDialog(record.state == .ready ? "Remove download?" : "Cancel download?",
                                                    isPresented: Binding(
                                                        get: { episodeRemoval?.id == record.id },
                                                        set: { if !$0 { episodeRemoval = nil } }
                                                    ), titleVisibility: .visible) {
                                    Button(record.state == .ready ? "Remove download" : "Cancel download", role: .destructive) {
                                        episodeRemoval = nil
                                        DownloadMotion.remove([record.id], from: downloads, reduceMotion: reduceMotion, haptics: haptics)
                                    }
                                    Button(record.state == .ready ? "Keep download" : "Keep downloading", role: .cancel) {}
                                } message: {
                                    Text(record.state == .ready
                                         ? "Delete \(record.item.name) from this device? You can download it again later."
                                         : "Stop downloading \(record.item.name) and delete the partial file?")
                                }
                                .transition(DownloadMotion.exit(reduceMotion: reduceMotion))
                        }
                    }
                }
                .scrollTargetLayout()
                .padding(.bottom, 6)
            }
            .contentMargins(.horizontal, metrics.gutter, for: .scrollContent)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .scrollTargetBehavior(.cardAligned)
            // a new season starts at its first card
            .id(season)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("episode-carousel")
    }

    /// The title's download ring beside Play. It shows the combined
    /// progress, or a check once every file is saved, and opens a menu to
    /// remove the files.
    private func manageButton(_ title: DownloadTitle) -> some View {
        Menu {
            // the whole title's files, where you remove them
            Section(Self.saved(title.records, episodes: title.isSeries)) {
                Button(role: .destructive) {
                    removal = title
                } label: {
                    DestructiveMenuLabel(DownloadRemoval.action(title),
                                         systemImage: DownloadRemoval.symbol(cancels: DownloadRemoval.cancels(title)))
                }
            }
        } label: {
            DownloadRing(phase: title.phase, diameter: ControlMetrics.iconSize + 2)
        }
        .menuStyle(.button)
        .glassIconButton()
        // the confirmation comes out of the button that asked for it
        .confirmationDialog(DownloadRemoval.title(title), isPresented: Binding(
            get: { removal != nil },
            set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { title in
            Button(DownloadRemoval.action(title), role: .destructive) {
                removal = nil
                DownloadMotion.remove(title.records.map(\.id), from: downloads, reduceMotion: reduceMotion, haptics: haptics)
            }
            Button(DownloadRemoval.keep(title), role: .cancel) {}
        } message: { title in
            Text(DownloadRemoval.message(title))
        }
        .accessibilityLabel("Manage download")
        .accessibilityValue(title.phase.spokenValue)
        .accessibilityIdentifier("downloaded-title-manage")
    }

    /// A ready episode plays when you tap it. One on its way shows its
    /// ring in the corner, and a tap pauses, resumes or retries it.
    private func card(_ record: DownloadRecord, title: DownloadTitle, layout: EpisodeCardLayout) -> EpisodeCard? {
        guard let episode = SeriesEpisode(download: record) else { return nil }
        let isReady = record.state == .ready
        let action = DownloadRingAction(record, canResume: downloads.canResume(record.id))
        var card = EpisodeCard(
            episode: episode,
            catalog: model?.catalogEpisode(episode),
            layout: layout,
            fallback: downloads.artworkURL(for: record.id, kind: .still) ?? title.artwork(.backdrop, in: downloads),
            play: { perform(action, on: record) },
            hint: isReady ? "Plays the downloaded file" : action.title(for: record),
            factsOverride: DownloadEpisodeFacts.facts(record, phase: resuming.contains(record.id) ? .preparing : DownloadPhase(record)),
            factsAlternatives: DownloadEpisodeFacts.shorter(record)
        )
        card.factsRing = isReady ? nil : (resuming.contains(record.id) ? .preparing : DownloadPhase(record))
        card.primary = isReady ? nil : (action.title(for: record), Self.symbol(action, record: record))
        card.remove = (isReady ? "Remove download" : "Cancel download", DownloadRemoval.symbol(cancels: !isReady),
                       { episodeRemoval = record })
        return card
    }

    private static func symbol(_ action: DownloadRingAction, record: DownloadRecord) -> String {
        switch action {
        case .play: "play.fill"
        case .pause: "pause.fill"
        case .resume: record.state == .failed ? "arrow.clockwise" : "arrow.down.circle"
        }
    }

    // MARK: Actions

    private func perform(_ action: DownloadRingAction, on record: DownloadRecord) {
        switch action {
        case .play: play(record)
        case .pause:
            haptics.play(.selection)
            downloads.pause(record.id)
        case .resume: resume(record)
        }
    }

    private func play(_ record: DownloadRecord) {
        if let message = DownloadPlayback.unavailableMessage(record, downloads: downloads) {
            errorMessage = message
            return
        }
        haptics.play(.impact)
        playback.playDownload(record)
    }

    private func resume(_ record: DownloadRecord) {
        guard resuming.insert(record.id).inserted else { return }
        haptics.play(.selection)
        Task {
            defer { resuming.remove(record.id) }
            do {
                try await downloads.resume(record, service: app.service)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: Play

/// The title page's Play button for a file on the device: Play, or Resume
/// with the bar and time left. A show names the episode.
private struct OfflinePlayButton: View {
    let record: DownloadRecord
    let showsEpisode: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.usesLiquidGlass) private var usesLiquidGlass

    private var progress: (fraction: Double, left: TimeLeftLabel)? {
        guard !record.isPlayed, record.positionSeconds > 0,
              let duration = record.durationSeconds, duration > 0 else { return nil }
        return (min(1, record.positionSeconds / duration), TimeLeftLabel(seconds: duration - record.positionSeconds))
    }

    var body: some View {
        let progress = progress
        let verb = progress == nil ? "Play" : "Resume"
        // "S01E04", as on the title page's Play and the web's play button
        let detail = showsEpisode
            ? record.item.seasonNumber.flatMap { season in
                record.item.episodeNumber.map { TitleFormat.episodeCode(season: season, episode: $0) } }
            : nil
        styled(Button(action: action) {
            PlayActionLabel(verb: verb, detail: detail, progress: progress.map { ($0.fraction, $0.left.label) })
                .frame(maxWidth: .infinity)
        })
        .accessibilityLabel(([detail.map { "\(verb) \($0)" } ?? verb] + [progress?.left.spoken].compactMap { $0 })
            .joined(separator: ", "))
        .accessibilityHint("Plays the downloaded file")
        .accessibilityIdentifier("downloaded-title-play")
    }

    @ViewBuilder
    private func styled(_ button: some View) -> some View {
        if #available(iOS 26, *), usesLiquidGlass {
            let colors = Palette.Action.colors(for: colorScheme)
            button
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .navigatorFont(.action)
                .lineLimit(1)
                .foregroundStyle(colors.label)
                .tint(colors.fill)
                .environment(\.pillLabel, colors.label)
                .environment(\.pillDetail, colors.detail)
                .environment(\.colorScheme, colors.glassScheme)
        } else {
            button.pillButton(.action)
        }
    }
}
#endif
