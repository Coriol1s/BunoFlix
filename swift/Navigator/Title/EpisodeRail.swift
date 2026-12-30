import NavigatorKit
import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: Rail

// parity: title.episodes
/// The season menu and the selected season's episode cards
/// (`episode-rail.tsx`). The rail starts at the gutter and scrolls through
/// it to the window edge. It moves on its own only for the episode route
/// and Shuffle, never for an ordinary tap.
struct EpisodeRail: View {
    let model: TitleModel
    let metrics: LayoutMetrics
    let fallback: URL?
    let play: (SeriesEpisode) -> Void
    let selectSeason: (Int) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.displayScale) private var displayScale
    #if os(iOS)
    var access: CatalogAccess?
    /// Opens the stream page for one episode, from its context menu. A tap
    /// plays the default version, as Play does.
    var chooseVersion: ((SeriesEpisode) -> Void)?
    /// Nuvio mode: marks an episode watched or not.
    var watch: ((SeriesEpisode) -> Void)?
    /// BunoFlix: admin tools in each card's menu; nil hides them.
    var admin: ((SeriesEpisode) -> BunoEpisodeAdmin?)?
    /// Download controls for the season and its episodes; nil hides them.
    var downloadState: TitleDownloadState?
    /// A control at the trailing end of the season header, such as Seerr's
    /// "Request seasons". Nil leaves the header to the season menu.
    var seasonAction: AnyView?
    @Environment(DownloadManager.self) private var downloads
    @Environment(HapticsService.self) private var haptics
    @Environment(MetadataSettings.self) private var metadataSettings: MetadataSettings?
    #endif

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var scrolledID: String?

    var body: some View {
        let layout = EpisodeCardLayout(availableWidth: metrics.width, fontScale: TypeRole.body.fontScale(at: dynamicTypeSize))
        let episodes = model.seasonEpisodes
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.s) {
                SeasonMenu(seasons: model.seasons, selected: model.season, choose: selectSeason)
                Spacer(minLength: 0)
                #if os(iOS)
                if let seasonAction { seasonAction }
                #endif
            }
            .padding(.horizontal, metrics.gutter)
            if model.isLoadingEpisodes {
                ProgressView()
                    .tint(Palette.foreground)
                    // as tall as the cards and their 6 point bottom inset, so nothing moves when they arrive
                    .frame(maxWidth: .infinity, minHeight: layout.height + 6)
            } else if episodes.isEmpty {
                Text("Episode details are not available for this season.")
                    .navigatorFont(.caption)
                    .foregroundStyle(Palette.mutedForeground)
                    .padding(.horizontal, metrics.gutter)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: EpisodeCardLayout.gap) {
                        ForEach(episodes) { episode in
                            card(episode, layout: layout)
                                .id(episode.id)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.bottom, 6)
                }
                .contentMargins(.horizontal, metrics.gutter, for: .scrollContent)
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                .scrollTargetBehavior(.cardAligned)
                .scrollPosition(id: $scrolledID, anchor: .leading)
                .id(model.season)
                .onAppear { focus(episodes) }
                .onChange(of: model.railFocus) { focus(model.seasonEpisodes) }
                // the whole season's stills and glass, before the cards scroll in.
                .task(id: WarmKey(stills: stills(episodes, layout: layout), focus: model.railFocus, layout: layout)) {
                    await warm(episodes, layout: layout)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("episode-carousel")
    }

    private var seasonName: String {
        model.seasons.first { $0.number == model.season }?.name ?? "Season \(model.season)"
    }

    private func card(_ episode: SeriesEpisode, layout: EpisodeCardLayout) -> EpisodeCard {
        var card = EpisodeCard(
            episode: episode,
            catalog: model.catalogEpisode(episode),
            layout: layout,
            fallback: fallback,
            play: { play(episode) }
        )
        #if os(iOS)
        // catalog episodes may offer sign-in or a retry while the library match is unavailable.
        switch access {
        case .checking?, .missing?: card.primaryEnabled = false
        case .unknown?: card.primary = ("Try again", "arrow.clockwise")
        case .signedOut?, .nuvio?: break
        case nil: card.primaryEnabled = episode.isPlayable
        }
        card.admin = admin?(episode)
        if let chooseVersion, episode.isPlayable || access == .nuvio { card.chooseVersion = { chooseVersion(episode) } }
        if access == .nuvio { card.chooseLabel = "Choose a source" }
        if let watch { card.watch = (episode.userData.isPlayed, { watch(episode) }) }
        if let downloadState, episode.isPlayable {
            let phase = downloadState.phase(for: episode.item.id, account: app.downloadAccount, downloads: downloads)
            card.downloadPhase = phase
            // as on the downloads page: a small ring starts the facts line,
            // and the transfer takes the date's place until the file is saved
            if phase != .none {
                card.factsRing = phase
                if phase != .ready {
                    let record = downloads.record(forItem: episode.item.id, account: app.downloadAccount)
                    card.factsOverride = DownloadEpisodeFacts.facts(record, phase: phase)
                    card.factsAlternatives = DownloadEpisodeFacts.shorter(record)
                }
            }
            card.download = { [app, downloads, haptics, metadataSettings] in
                guard let service = app.service else { return }
                downloadState.download(episode.item, zoomSource: StreamZoom.episode(episode.coordinates), service: service,
                                       metadata: metadataSettings?.client, downloads: downloads, haptics: haptics)
            }
            // The whole season is offered on every card while another
            // episode of it is missing from the device.
            let account = app.downloadAccount
            let missing = model.seasonEpisodes.filter {
                $0.isPlayable && downloadState.phase(for: $0.item.id, account: account, downloads: downloads) == .none
            }
            if missing.contains(where: { $0.id != episode.id }) {
                // The episodes sheet reviews the season and matches the
                // chosen release across it.
                let season = model.season
                card.downloadSeason = ("Download \(seasonName)", { downloadState.batch = .season(season) })
            }
        }
        #endif
        return card
    }

    private struct WarmKey: Equatable {
        let stills: [URL?]
        let focus: EpisodeCoordinates?
        let layout: EpisodeCardLayout
    }

    /// Each card's first still, as `EpisodeCard.stillSources` picks it.
    private func stills(_ episodes: [SeriesEpisode], layout: EpisodeCardLayout) -> [URL?] {
        episodes.map { episode in
            EpisodeCard.stillSources(episode: episode, catalog: model.catalogEpisode(episode), fallback: fallback,
                                     layout: layout, app: app, scale: displayScale).first
        }
    }

    private func warm(_ episodes: [SeriesEpisode], layout: EpisodeCardLayout) async {
        let focus = model.railFocus.flatMap { target in episodes.firstIndex { $0.coordinates == target } } ?? 0
        await EpisodeGlassWarmer.warm(stills(episodes, layout: layout), focus: focus,
                                      size: CGSize(width: layout.width, height: layout.height), imageHeight: layout.imageHeight,
                                      contentStart: layout.artworkHeight / layout.height, scale: displayScale)
    }

    private func focus(_ episodes: [SeriesEpisode]) {
        guard let target = model.railFocus,
              let episode = episodes.first(where: { $0.coordinates == target }) else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { scrolledID = episode.id }
    }
}

// MARK: Season menu

/// The season label and its system menu. The menu attaches below the label
/// and grows from it, like the Apple TV app (`NavigatorSeasonMenu.swift` in
/// the mobile app). One season shows a plain label.
struct SeasonMenu: View {
    let seasons: [SeriesSeason]
    let selected: Int
    let choose: (Int) -> Void

    @Environment(HapticsService.self) private var haptics
    @Environment(\.colorScheme) private var colorScheme

    private var name: String {
        seasons.first { $0.number == selected }?.name ?? "Season \(selected)"
    }

    var body: some View {
        label
            .frame(minHeight: ControlMetrics.minHeight)
            .overlay {
                if seasons.count > 1 {
                    menu
                        .accessibilityIdentifier("season-picker")
                }
            }
    }

    private var label: some View {
        HStack(spacing: Spacing.xs) {
            Text(name)
                .navigatorFont(.railTitle)
                .foregroundStyle(Palette.foreground)
                .lineLimit(1)
            if seasons.count > 1 {
                LucideIcon(.chevronsUpDown, size: 20, strokeWidth: 2.25)
                    .foregroundStyle(Palette.mutedForeground)
            }
        }
        .accessibilityHidden(seasons.count > 1)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("season-heading")
    }

    @ViewBuilder
    private var menu: some View {
        #if os(iOS)
        SeasonMenuButton(
            values: seasons.map(\.number),
            labels: seasons.map(\.name),
            selected: selected,
            accessibilityLabel: "Choose season, \(name)",
            style: colorScheme == .dark ? .dark : .light,
            select: { select($0) }
        )
        #else
        Menu {
            Picker("Season", selection: Binding(get: { selected }, set: { select($0) })) {
                ForEach(seasons) { Text($0.name).tag($0.number) }
            }
        } label: {
            Color.clear.contentShape(Rectangle())
        }
        .accessibilityLabel("Choose season, \(name)")
        .accessibilityIdentifier("season-picker")
        #endif
    }

    private func select(_ value: Int) {
        guard seasons.contains(where: { $0.number == value }) else { return }
        haptics.play(.selection)
        if value != selected { choose(value) }
    }
}

#if os(iOS)
/// A transparent UIKit button over the season label that owns the touch,
/// the accessibility element and the menu. SwiftUI's `Menu` has no
/// placement, so on iOS 26 it grows out of the label and covers it.
private struct SeasonMenuButton: UIViewRepresentable {
    let values: [Int]
    let labels: [String]
    let selected: Int
    let accessibilityLabel: String
    let style: UIUserInterfaceStyle
    let select: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> AnchoredMenuButton {
        let button = AnchoredMenuButton(type: .custom)
        button.showsMenuAsPrimaryAction = true
        button.preferredMenuElementOrder = .fixed
        button.isAccessibilityElement = true
        button.accessibilityTraits = .button
        button.accessibilityIdentifier = "season-picker"
        return button
    }

    func updateUIView(_ button: AnchoredMenuButton, context: Context) {
        context.coordinator.select = select
        button.accessibilityLabel = accessibilityLabel
        button.overrideUserInterfaceStyle = style
        // Rebuild only on a real change: replacing the menu of an open
        // presentation restarts its content.
        let state = Coordinator.MenuState(values: values, labels: labels, selected: selected)
        guard state != context.coordinator.applied else { return }
        context.coordinator.applied = state
        let coordinator = context.coordinator
        let actions = zip(values, labels).map { value, label in
            UIAction(title: label, identifier: UIAction.Identifier("season-option-\(value)"), state: value == selected ? .on : .off) { _ in
                coordinator.select?(value)
            }
        }
        button.menu = UIMenu(options: .singleSelection, children: actions)
    }

    @MainActor
    final class Coordinator {
        struct MenuState: Equatable {
            let values: [Int]
            let labels: [String]
            let selected: Int
        }

        var applied: MenuState?
        var select: ((Int) -> Void)?
    }
}

/// A button whose menu attaches to, and grows from, its bottom center. A
/// 1-point anchor under the label is the morph source, so the label stays
/// visible instead of turning into the menu platter.
final class AnchoredMenuButton: UIButton {
    private let anchor = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))

    override init(frame: CGRect) {
        super.init(frame: frame)
        anchor.isUserInteractionEnabled = false
        anchor.backgroundColor = .clear
        addSubview(anchor)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        anchor.center = CGPoint(x: bounds.midX, y: bounds.maxY - 0.5)
    }

    override func menuAttachmentPoint(for configuration: UIContextMenuConfiguration) -> CGPoint {
        CGPoint(x: bounds.midX, y: bounds.maxY)
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        anchorPreview()
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        anchorPreview()
    }

    private func anchorPreview() -> UITargetedPreview? {
        guard window != nil else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(rect: anchor.bounds)
        return UITargetedPreview(view: anchor, parameters: parameters)
    }
}
#endif

// MARK: Episode card

/// A dark episode card (`episode-card.tsx`): the still at the top, frosted
/// glass under it, then "EPISODE n", the title, three lines of synopsis
/// and the facts. A long press offers Play in the native context menu.
struct EpisodeCard: View {
    let episode: SeriesEpisode
    let catalog: CatalogEpisode?
    let layout: EpisodeCardLayout
    let fallback: URL?
    let play: () -> Void
    /// What a tap does, for VoiceOver.
    var hint = "Find streams for this episode"
    /// Facts in place of the time left, rating and date, such as a
    /// download's size.
    var factsOverride: [EpisodeFact]?
    /// Shorter forms of `factsOverride`, tried in order when it does not
    /// fit on one line.
    var factsAlternatives: [[EpisodeFact]] = []
    #if os(iOS)
    /// "Choose a version" in the context menu; nil hides it.
    var chooseVersion: (() -> Void)?
    var chooseLabel = "Choose a version"
    /// Marks the episode watched or not, from the context menu.
    var watch: (isWatched: Bool, action: () -> Void)?
    var admin: BunoEpisodeAdmin?
    /// Where the episode's download stands, for the context menu and
    /// VoiceOver. The ring itself is `factsRing`.
    var downloadPhase: DownloadPhase?
    /// Offered in the context menu while the episode is not saved.
    var download: (() -> Void)?
    /// Downloads the rest of the season, from the context menu.
    var downloadSeason: (title: String, action: () -> Void)?
    /// The context menu's first item, when a tap does something other than
    /// play, as on a download that is still on its way.
    var primary: (title: String, systemImage: String)?
    var primaryEnabled = true
    /// Removes the saved file, from the context menu.
    var remove: (title: String, systemImage: String, action: () -> Void)?
    /// A small download ring at the start of the facts line.
    var factsRing: DownloadPhase?
    #endif

    @Environment(AppModel.self) private var model
    @Environment(HapticsService.self) private var haptics
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var material: EpisodeGlassMaterial?

    private var size: CGSize { CGSize(width: layout.width, height: layout.height) }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.card, style: .continuous) }

    private var stillSources: [URL] {
        Self.stillSources(episode: episode, catalog: catalog, fallback: fallback, layout: layout, app: model, scale: displayScale)
    }

    /// The stills a card tries in order: the server's image, then the
    /// catalog's, then the show's. `EpisodeGlassWarmer` warms the first.
    static func stillSources(episode: SeriesEpisode, catalog: CatalogEpisode?, fallback: URL?, layout: EpisodeCardLayout,
                             app: AppModel, scale: CGFloat) -> [URL] {
        let primary = episode.image.flatMap { app.artworkURL($0, points: layout.width, scale: scale) }
        var sources: [URL] = []
        for url in [primary, catalog?.thumbnail, fallback].compactMap({ $0 }) where !sources.contains(url) {
            sources.append(url)
        }
        return sources
    }

    var body: some View {
        Button {
            haptics.play(.selection)
            play()
        } label: {
            face
        }
        .cardButton(scale: Motion.episodePressScale)
        .zoomSource(StreamZoom.episode(episode.coordinates), cornerRadius: Radius.card)
        #if os(iOS)
        .contextMenu {
            Button(primary?.title ?? "Play", systemImage: primary?.systemImage ?? "play.fill", action: play)
                .disabled(!primaryEnabled)
            if let chooseVersion {
                // the same words as the chevron beside the title's Play button
                Button(chooseLabel, systemImage: "list.bullet", action: chooseVersion)
            }
            if let watch {
                Button(watch.isWatched ? "Mark as unwatched" : "Mark as watched",
                       systemImage: watch.isWatched ? "eye.slash" : "checkmark", action: watch.action)
            }
            if let download, downloadPhase == DownloadPhase.none {
                Button("Download episode", systemImage: "arrow.down.circle", action: download)
            }
            if let downloadSeason {
                // the same icon as the season entry in the title's Download menu
                Button(downloadSeason.title, systemImage: "rectangle.stack", action: downloadSeason.action)
            }
            if let remove {
                Button(role: .destructive, action: remove.action) {
                    DestructiveMenuLabel(remove.title, systemImage: remove.systemImage)
                }
            }
            if let admin {
                Section("Admin") {
                    if let edit = admin.edit { Button("Edit metadata", systemImage: "square.and.pencil", action: edit) }
                    if let artwork = admin.artwork { Button("Change still", systemImage: "photo", action: artwork) }
                    if let delete = admin.delete {
                        Button(role: .destructive, action: delete) {
                            DestructiveMenuLabel("Delete from server", systemImage: "trash")
                        }
                    }
                }
            }
        }
        #endif
        .accessibilityLabel(accessibilityText)
        .accessibilityHint(hint)
        .accessibilityIdentifier("episode-card-\(episode.coordinates.season)-\(episode.coordinates.episode)")
        .task(id: stillSources) { await loadMaterial() }
    }

    private var face: some View {
        ZStack(alignment: .top) {
            background
            copy
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1) }
        .contentShape(shape)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var background: some View {
        let imageEnd = EpisodeGlass.imageEnd(imageHeight: layout.imageHeight, cardHeight: layout.height)
        Color(hex: 0x171717)
        if let material {
            Image(uiImage: material.image)
                .resizable()
                .frame(width: size.width, height: size.height)
                .transition(.opacity)
            LinearGradient(
                stops: EpisodeGlass.veilStops(imageEnd: imageEnd).map {
                    .init(color: Color(.sRGB, red: material.veil.red / 255, green: material.veil.green / 255, blue: material.veil.blue / 255,
                                       opacity: $0.alpha * material.veil.alpha), location: $0.location)
                },
                startPoint: .top,
                endPoint: .bottom
            )
        } else if !stillSources.isEmpty {
            ArtworkImage(sources: stillSources, placeholder: Color(hex: 0x171717), identity: episode.id, symbol: false)
                .frame(width: size.width, height: layout.imageHeight)
                .frame(maxHeight: .infinity, alignment: .top)
            // Feathers the still into the card while the glass renders.
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .clear, location: imageEnd * 0.60),
                .init(color: Color(hex: 0x171717, opacity: 0.35), location: imageEnd * 0.80),
                .init(color: Color(hex: 0x171717, opacity: 0.82), location: imageEnd * 0.93),
                .init(color: Color(hex: 0x171717), location: imageEnd),
                .init(color: Color(hex: 0x171717), location: 1),
            ], startPoint: .top, endPoint: .bottom)
        } else {
            LucideIcon(.film, size: 28)
                .foregroundStyle(Color(hex: 0xA3A3A3))
                .frame(width: size.width, height: layout.artworkHeight)
        }
    }

    private var copy: some View {
        // Spacing 0: a stack puts its spacing on both sides of a spacer, which
        // pushed the facts 6 points into the bottom padding. The spacer's
        // minimum is the 6-point gap mobile keeps above the facts.
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                // The veil carries contrast. A light lift on the eyebrow and
                // title (web's 0 1px 2px at 26%) keeps the copy crisp.
                Group {
                    Text("EPISODE \(episode.coordinates.episode)")
                        .navigatorFont(.episodeEyebrow)
                        .foregroundStyle(Color(hex: 0xE5E5E5))
                        .lineLimit(1)
                    Text(title)
                        .navigatorFont(.episodeTitle)
                        .foregroundStyle(.white)
                        .lineLimit(layout.titleLines)
                }
                .shadow(color: .black.opacity(0.26), radius: 1, y: 1)
                if let overview {
                    Text(overview)
                        .navigatorFont(.episodeSynopsis)
                        .foregroundStyle(Color(hex: 0xDEDEDE))
                        .lineLimit(3)
                }
            }
            // The copy keeps all its lines; the space above the facts gives way.
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            factsLine
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, Spacing.m)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .frame(width: size.width, height: layout.copyHeight, alignment: .topLeading)
        .padding(.top, layout.artworkHeight)
    }

    private var factsLine: EpisodeFactsLine {
        var line = EpisodeFactsLine(facts: facts, progress: episode.timeLeft == nil ? nil : episode.userData.progress)
        line.alternatives = factsAlternatives
        #if os(iOS)
        // While the file downloads, its ring takes the watch bar's place,
        // so the line never shows two kinds of progress. Once saved, the
        // check stays beside the bar and the time left.
        if let factsRing {
            line.ring = factsRing
            if factsRing != .ready { line.progress = nil }
        }
        #endif
        return line
    }

    private var title: String { episode.item.name.isEmpty ? (catalog?.name ?? "Episode \(episode.coordinates.episode)") : episode.item.name }

    private var overview: String? {
        let text = episode.item.overview?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (text?.isEmpty == false ? text : nil) ?? catalog?.overview
    }

    var facts: [EpisodeFact] { factsOverride ?? EpisodeFact.facts(episode: episode, catalog: catalog) }

    private var accessibilityText: String {
        var download: String?
        #if os(iOS)
        if let downloadPhase, downloadPhase != .none { download = downloadPhase.spokenValue }
        #endif
        return ([TitleFormat.episodeCode(season: episode.coordinates.season, episode: episode.coordinates.episode), title]
            + [download].compactMap { $0 } + facts.map(\.spoken) + [overview].compactMap { $0 }).joined(separator: ", ")
    }

    private func loadMaterial() async {
        guard !stillSources.isEmpty else { return }
        let contentStart = layout.artworkHeight / layout.height
        for stillURL in stillSources {
            if let cached = EpisodeGlassCache.shared.cached(stillURL, size: size, imageHeight: layout.imageHeight) {
                material = cached
                return
            }
            if let rendered = await EpisodeGlassCache.shared.material(stillURL, size: size, imageHeight: layout.imageHeight,
                                                                      contentStart: contentStart, scale: displayScale) {
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : Motion.revealGentle) { material = rendered }
                return
            }
            guard !Task.isCancelled else { return }
        }
    }
}

/// One fact on an episode card or the stream page.
struct EpisodeFact: Hashable {
    enum Mark: Hashable { case imdb, star }
    let text: String
    var mark: Mark?
    let spoken: String

    /// Time left (with progress) or the runtime, the rating and the date.
    static func facts(episode: SeriesEpisode, catalog: CatalogEpisode?) -> [EpisodeFact] {
        var facts: [EpisodeFact] = []
        if let left = episode.timeLeft {
            facts.append(EpisodeFact(text: left.label, spoken: left.spoken))
        } else if let runtime = TitleFormat.runtime(catalog?.runtimeLabel) {
            facts.append(EpisodeFact(text: runtime.text, spoken: runtime.spoken))
        }
        if !BunoUIPrefs.episodeRatings {
            // BunoFlix: episode ratings hidden in Settings.
        } else if let imdb = TitleFormat.rating(catalog?.imdbRating) {
            facts.append(EpisodeFact(text: imdb, mark: .imdb, spoken: "IMDb \(imdb) out of 10"))
        } else if let rating = TitleFormat.rating(catalog?.rating) {
            facts.append(EpisodeFact(text: rating, mark: .star, spoken: "\(catalog?.ratingSource?.rawValue ?? "Episode") rating \(rating) out of 10"))
        }
        if let date = TitleFormat.day(catalog?.releaseDate) ?? episode.releaseDate {
            let text = TitleFormat.releaseDate(date)
            facts.append(EpisodeFact(text: text, spoken: text))
        }
        return facts
    }
}

/// Episode facts in one line, as mobile's `MetadataLine` at 13 points:
/// medium text and bold middle dots in one 18-point line box, the IMDb
/// wordmark in IMDb yellow or a star before a rating, and a progress track
/// before the time left.
struct EpisodeFactsLine: View {
    let facts: [EpisodeFact]
    var progress: Double?
    var color = Color(hex: 0xDEDEDE)
    var separatorColor = Color(hex: 0xC7C7C7)
    var imdbColor = Color(hex: 0xF5C518)
    /// Shorter sets of facts, tried in order when `facts` does not fit.
    var alternatives: [[EpisodeFact]] = []
    #if os(iOS)
    /// A download ring before the facts, such as a transfer's size.
    var ring: DownloadPhase?
    #endif

    private static let text = TypeRole.facts
    private static let separator = TypeRole(face: .bold, size: 14, lineHeight: 18, textStyle: .footnote)

    var body: some View {
        if alternatives.isEmpty {
            row(facts)
        } else {
            ViewThatFits(in: .horizontal) {
                row(facts)
                ForEach(Array(alternatives.enumerated()), id: \.offset) { _, facts in
                    row(facts)
                }
            }
        }
    }

    private func row(_ facts: [EpisodeFact]) -> some View {
        HStack(spacing: 0) {
            #if os(iOS)
            if let ring {
                // Sized to the digits of the 13-point text, with a line
                // about as heavy as its strokes, in the progress bar's
                // colors.
                DownloadRing(phase: ring, diameter: 12, tint: color, track: Color.white.opacity(0.25), stroke: 1.5)
                    .padding(.trailing, 6)
            }
            #endif
            if let progress {
                ProgressCapsule(progress: progress, track: Color.white.opacity(0.25), fill: color)
                    .padding(.trailing, ProgressCapsule.gap)
            }
            ForEach(Array(facts.enumerated()), id: \.element) { index, fact in
                if index > 0 {
                    Text("\u{2004}·\u{2004}")
                        .navigatorFont(Self.separator)
                        .foregroundStyle(separatorColor)
                }
                switch fact.mark {
                case .imdb:
                    IMDbWordmark().fill(imdbColor).frame(width: 13 * 0.82 * 2.47, height: 13 * 0.82).padding(.trailing, Spacing.xs)
                case .star:
                    LucideIcon(.star, size: 12, filled: true).padding(.trailing, Spacing.xs)
                case nil:
                    EmptyView()
                }
                Text(fact.text)
                    .monospacedDigit()
                    .navigatorFont(Self.text)
            }
        }
        .foregroundStyle(color)
        .lineLimit(1)
        .accessibilityHidden(true)
    }
}
