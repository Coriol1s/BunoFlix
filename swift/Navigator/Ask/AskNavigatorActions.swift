#if os(iOS)
import NavigatorKit
import SwiftUI

// parity: ask.actions
/// What the screen under Ask Navigator shows. "Play this" and "who is in
/// it?" mean this title.
struct AskContext: Equatable {
    /// The provider's title, for facts.
    var title: CatalogTitle?
    /// The library item, for playback. Nil when the title is not in the
    /// library or nobody is signed in.
    var libraryItem: MediaItem?

    static let none = AskContext()

    var name: String? { title?.name ?? libraryItem?.name }

    /// "Severance (2022 show)", for the model's instructions.
    var label: String? {
        if let title { return AskTitleFacts.choiceLabel(title) }
        guard let item = libraryItem else { return nil }
        let kind = item.kind == .movie ? "movie" : "show"
        return item.year.map { "\(item.name) (\($0) \(kind))" } ?? "\(item.name) (\(kind))"
    }
}

/// Where a finished request takes the person. The overlay closes first, then
/// the app goes there: the player is a full-screen cover on the root view,
/// and it cannot open while the overlay is still on screen.
enum AskDestination: Equatable {
    case route(Route, artwork: TitleArtwork?)
    /// `moments` holds every moment found, the first included; the player offers them in turn.
    case playAt(MediaItem, seconds: Double, moments: [BunoSceneMoment], artwork: PlayerArtwork?)
}

/// Which part of a title to play. All nil plays a movie, or continues a
/// show where the person is.
struct AskPlayRequest {
    var season: Int?
    var episode: Int?
    var episodeTitle: String?
}

/// The app side of each tool. Tools run off the main actor and call in here
/// for search, playback and navigation. Every reply is short plain text for
/// the model.
@MainActor
final class AskNavigatorActions: AskToolActions {
    private let app: AppModel
    private let settings: AppSettings
    let context: AskContext
    /// Shows a status line, such as "Finding “Dune”", while a tool works.
    var onActivity: (String?) -> Void = { _ in }
    /// Shows a title as soon as a tool picks it, so its card lands while
    /// the model is still working, before the reply text below it.
    var onPicked: (CatalogEntry) -> Void = { _ in }
    /// Closes the overlay and goes to the destination.
    var onDestination: (AskDestination) -> Void = { _ in }
    /// Titles the tools picked during one reply. The reply shows them as
    /// result rows, as the web shows its search results.
    private(set) var picked: [CatalogEntry] = []

    init(app: AppModel, settings: AppSettings, context: AskContext) {
        self.app = app
        self.settings = settings
        self.context = context
    }

    private var metadata: MetadataClient { app.metadataSettings.client }

    func takePicked() -> [CatalogEntry] {
        defer { picked = [] }
        return picked
    }

    // MARK: Tools

    func play(title: String?, year: Int?, season: Int?, episode: Int?, episodeTitle: String?) async -> String {
        guard app.service != nil else { return "notSignedIn: Playback needs a Jellyfin server. Say they can sign in from Settings." }
        let intent = AskPlayRequest(season: season, episode: episode, episodeTitle: episodeTitle)
        guard let title = title?.trimmed, !isOnScreen(title, year: year) else {
            if let item = context.libraryItem { return await play(item: item, catalog: context.title, intent: intent) }
            if let name = context.name { return "notInLibrary: \(name) is not in the library, so it cannot play." }
            return AskToolReply.noTitle
        }
        switch await find(title, year: year, preferLibrary: true) {
        case let .found(entry):
            return await play(entry, intent: intent)
        case .missing:
            return AskToolReply.notFound(title)
        case .failed:
            return AskToolReply.searchFailed
        }
    }

    func open(title: String?, year: Int?) async -> String {
        guard let title = title?.trimmed, !isOnScreen(title, year: year) else {
            return context.name.map { "alreadyOpen: \($0) is already on screen." } ?? "noTitle: Ask which title to open."
        }
        switch await find(title, year: year, preferLibrary: false) {
        case let .found(entry):
            open(entry)
            return AskToolReply.opened(entry.title.name)
        case .missing:
            return AskToolReply.notFound(title)
        case .failed:
            return AskToolReply.searchFailed
        }
    }

    func facts(title: String?, year: Int?, season: Int?, episode: Int?, episodeTitle: String?) async -> String {
        let shown: CatalogTitle
        var entry: CatalogEntry?
        if let title = title?.trimmed, !isOnScreen(title, year: year) {
            switch await find(title, year: year, preferLibrary: false) {
            case let .found(found): (shown, entry) = (found.title, found)
            case .missing: return AskToolReply.notFound(title)
            case .failed: return AskToolReply.searchFailed
            }
        } else {
            guard let title = context.title else { return AskToolReply.noTitle }
            shown = title
        }
        let name = episodeTitle?.trimmed
        guard shown.kind != .movie, season != nil || episode != nil || name != nil else {
            onActivity("Reading about \(shown.name)")
            return AskTitleFacts.sheet(await details(shown))
        }
        onActivity("Reading about \(shown.name)")
        // the library first: its names match the files Play starts
        let library = await libraryEpisodes(of: entry, onScreen: entry == nil)
        if let found = AskEpisodeMatcher.pick(in: library, season: season, episode: episode, name: name,
                                              title: { $0.item.name }, at: { $0.coordinates }, last: { $0.lastEpisodeNumber }) {
            return AskTitleFacts.episodeSheet(show: shown.name, episode: found)
        }
        // then the provider's list, for shows outside the library
        let full = await details(shown)
        guard let found = AskEpisodeMatcher.pick(in: full.episodes ?? [], season: season, episode: episode, name: name,
                                                 title: { $0.name }, at: { $0.coordinates }, last: { $0.coordinates.episode }) else {
            return AskToolReply.episodeNotFound(full.name, season: season, episode: episode, name: name)
        }
        return AskTitleFacts.episodeSheet(show: full, episode: found)
    }

    func setAppearance(_ mode: String) -> String {
        guard let appearance = AppearancePreference(rawValue: mode) else { return "unknownMode" }
        settings.appearance = appearance
        return "changed: The app now uses the \(appearance.title.lowercased()) appearance."
    }

    /// The message being answered, as typed: the scene search reads it too,
    /// since the assistant can shorten the scene when it calls the tool.
    var personWords = ""

    func playScene(title: String?, year: Int?, scene: String) async -> String {
        guard let service = app.service, let jf = app.buno else {
            return "notSignedIn: Playback needs a Jellyfin server."
        }
        let targetItem: MediaItem
        let catalog: CatalogTitle?
        if let title = title?.trimmed, !isOnScreen(title, year: year) {
            switch await find(title, year: year, preferLibrary: true) {
            case let .found(entry):
                guard let id = await libraryItemID(for: entry) else { return AskToolReply.notInLibrary(entry.title.name) }
                let stub = MediaItem(id: id, kind: entry.title.kind == .movie ? .movie : .series, name: entry.title.name,
                                     overview: entry.title.overview, year: entry.title.year)
                targetItem = (try? await service.playTarget(for: stub)) ?? stub
                catalog = entry.title
            case .missing:
                return AskToolReply.notFound(title)
            case .failed:
                return AskToolReply.searchFailed
            }
        } else {
            guard let item = context.libraryItem else {
                return context.name.map { "notInLibrary: \($0) is not in your library." } ?? AskToolReply.noTitle
            }
            targetItem = (try? await service.playTarget(for: item)) ?? item
            catalog = context.title
        }

        onActivity("Finding that scene…")
        guard let match = await BunoSceneFinder.findScene(
            item: targetItem,
            catalog: catalog,
            scene: scene,
            words: personWords,
            jellyfin: jf,
            onStatus: { [weak self] msg in self?.onActivity(msg) }
        ), let first = match.moments.first else {
            return "sceneNotFound: Could not find that scene in \(targetItem.name). Suggest quoting a line from it."
        }

        let logoURL = await logo(for: catalog)
        let artwork = catalog.map { PlayerArtwork(backdrop: ArtworkURL.hero($0).first, logo: logoURL) }
        onDestination(.playAt(targetItem, seconds: first.seconds, moments: match.moments, artwork: artwork))
        let mins = Int(first.seconds) / 60
        let secs = Int(first.seconds) % 60
        let note = (match.sure ? "" : " This is a best guess.") + (match.note.map { " (\($0))" } ?? "")
        return "playing: Playing \(targetItem.name) from \(mins):\(String(format: "%02d", secs))\(note)."
    }

    func playNextEpisode(show: String?) async -> String {
        guard let service = app.service else {
            return "notSignedIn: Playback needs a Jellyfin server."
        }
        let targetShow: MediaItem
        let catalog: CatalogTitle?
        if let show = show?.trimmed, !isOnScreen(show, year: nil) {
            switch await find(show, year: nil, preferLibrary: true) {
            case let .found(entry):
                guard let id = await libraryItemID(for: entry) else { return AskToolReply.notInLibrary(entry.title.name) }
                targetShow = MediaItem(id: id, kind: .series, name: entry.title.name, overview: entry.title.overview, year: entry.title.year)
                catalog = entry.title
            case .missing:
                return AskToolReply.notFound(show)
            case .failed:
                return AskToolReply.searchFailed
            }
        } else {
            guard let item = context.libraryItem else { return AskToolReply.noTitle }
            targetShow = item
            catalog = context.title
        }
        do {
            let target = try await service.playTarget(for: targetShow)
            let logoURL = await logo(for: catalog)
            let artwork = catalog.map { PlayerArtwork(backdrop: ArtworkURL.hero($0).first, logo: logoURL) }
            onDestination(.route(.player(target, artwork: artwork), artwork: nil))
            if let s = target.seasonNumber, let e = target.episodeNumber {
                return AskToolReply.playing("\(targetShow.name) S\(s) E\(e)")
            }
            return AskToolReply.playing(target.name)
        } catch {
            return "playFailed: Could not start the next episode of \(targetShow.name)."
        }
    }

    func requestTitle(title: String, year: Int?, kind: String?) async -> String {
        let cfg = BunoConfig.shared
        let key = cfg.seerrApiKey.bunoTrim
        let directBase: String? = key.isEmpty ? nil : await BunoNetwork.firstReachable(cfg.seerrCandidates, path: "/api/v1/status")
        let canProxy = BunoMoonbase.shared.installed && BunoMoonbase.shared.jellyseerrEnabled
        guard directBase != nil || canProxy else {
            return "notConfigured: Add your Seerr address and API key in Settings › BunoFlix (or enable Seerr in Moonbase) to request titles."
        }
        onActivity("Requesting “\(title)”…")
        let mediaKind: CatalogKind? = {
            switch kind?.lowercased() {
            case "movie": return .movie
            case "tv", "show", "series": return .series
            default: return nil
            }
        }()
        guard case let .found(entry) = await find(title, year: year, preferLibrary: false) else {
            return AskToolReply.notFound(title)
        }
        var tmdb = entry.title.tmdbID
        if tmdb == nil, let full = try? await metadata.title(kind: entry.title.kind, imdbID: entry.title.id) {
            tmdb = full.tmdbID
        }
        guard let tmdb else { return "notFound: Could not find a TMDB ID for \(entry.title.name)." }
        let mediaType = (mediaKind ?? entry.title.kind) == .movie ? "movie" : "tv"
        if let base = directBase {
            guard let url = BunoHTTP.url(base, "/api/v1/request") else { return "failed: Bad Seerr URL." }
            var body: JSONObject = ["mediaType": mediaType, "mediaId": tmdb]
            if mediaType == "tv" { body["seasons"] = "all" }
            let headers = ["X-Api-Key": key, "Accept": "application/json"]
            if let uid = Int(cfg.seerrUserId.bunoTrim) { body["userId"] = uid }
            guard let res = await BunoHTTP.send(BunoHTTP.request(url, method: "POST", headers: headers, json: body)) else {
                return "failed: Could not reach Seerr."
            }
            if (200..<300).contains(res.status) {
                return "requested: Requested \(entry.title.name) on Seerr."
            }
            if res.status == 409 {
                return "alreadyRequested: \(entry.title.name) is already requested or available."
            }
            return "failed: Seerr returned status \(res.status)."
        } else {
            let result = await BunoMoonbaseExtras.shared.proxySeerrRequest(mediaType: mediaType, tmdbID: tmdb)
            if result.ok { return "requested: Requested \(entry.title.name) via Moonbase Seerr proxy." }
            if result.status == 409 { return "alreadyRequested: \(entry.title.name) is already requested or available." }
            return "failed: Moonbase Seerr proxy returned status \(result.status)."
        }
    }

    func recommend(topic: String?) async -> String {
        let sections = app.homeStore.content?.sections ?? []
        let allEntries = sections.flatMap(\.items)
        guard !allEntries.isEmpty else {
            return "empty: No Home recommendations are loaded yet."
        }
        let needle = (topic?.bunoTrim ?? "").lowercased()
        let matches: [CatalogEntry]
        if needle.isEmpty {
            matches = Array(sections.filter { $0.id.hasPrefix("buno:") }.flatMap(\.items).prefix(5))
        } else {
            let filtered = allEntries.filter { entry in
                let hay = ([entry.title.name, entry.title.overview ?? ""] + (entry.title.genres ?? [])).joined(separator: " ").lowercased()
                return hay.contains(needle)
            }
            matches = Array((filtered.isEmpty ? sections.filter { $0.id.hasPrefix("buno:") }.flatMap(\.items) : filtered).prefix(5))
        }
        let final = matches.isEmpty ? Array(allEntries.prefix(5)) : matches
        for e in final { pick(e) }
        let names = final.map(\.title.name).joined(separator: ", ")
        return "recommended: \(names)."
    }

    // MARK: Search

    /// True when the model named the title on screen instead of leaving
    /// the title empty for "it". It often copies the name from the
    /// instructions, and a search could then pick another title of that name.
    private func isOnScreen(_ raw: String, year: Int?) -> Bool {
        guard let name = context.name else { return false }
        let query = AskTitleQuery.parse(raw, year: year)
        let shownYear = context.title?.year ?? context.libraryItem?.year
        if let year = query.year, let shownYear, abs(year - shownYear) > 1 { return false }
        return AskTitleMatcher.normalized(query.name) == AskTitleMatcher.normalized(name)
    }

    private enum Lookup {
        case found(CatalogEntry)
        case missing
        case failed
    }

    private func find(_ raw: String, year: Int?, preferLibrary: Bool) async -> Lookup {
        let query = AskTitleQuery.parse(raw, year: year)
        onActivity("Finding “\(query.name)”")
        do {
            let results = try await metadata.searchTitles(query: query.name, library: app.service)
            var tied = AskTitleMatcher.contenders(query, in: results.all, preferLibrary: preferLibrary)
            if tied.count > 1 {
                // search lists movies before shows and has no ratings; the
                // ratings pick "severance" the show over a 2006 film
                tied = await rated(Array(tied.prefix(4)))
            }
            guard let entry = AskTitleMatcher.match(query, in: tied, preferLibrary: preferLibrary) else { return .missing }
            pick(entry)
            return .found(entry)
        } catch {
            return .failed
        }
    }

    /// Shows the entry as a result card, once per reply.
    private func pick(_ entry: CatalogEntry) {
        guard !picked.contains(where: { $0.id == entry.id }) else { return }
        picked.append(entry)
        onPicked(entry)
    }

    /// The entries with their full titles, loaded in parallel, in order.
    private func rated(_ entries: [CatalogEntry]) async -> [CatalogEntry] {
        await withTaskGroup(of: (Int, CatalogTitle).self) { group in
            for (index, entry) in entries.enumerated() {
                group.addTask { [metadata] in
                    let full = try? await metadata.title(kind: entry.title.kind, imdbID: entry.title.id)
                    return (index, CatalogTitle.merge(entry.title, full) ?? entry.title)
                }
            }
            var rated = entries
            for await (index, title) in group { rated[index].title = title }
            return rated
        }
    }

    /// The provider's full title, with credits and runtime. Search results
    /// carry only a summary.
    private func details(_ title: CatalogTitle) async -> CatalogTitle {
        let full = try? await metadata.title(kind: title.kind, imdbID: title.id)
        return CatalogTitle.merge(title, full) ?? title
    }

    // MARK: Destinations

    func open(_ entry: CatalogEntry) {
        // the catalog page swaps itself for the library page when the
        // server has the title, as a Search result does
        onDestination(.route(.catalogTitle(entry), artwork: .catalog(entry.title)))
    }

    private func play(_ entry: CatalogEntry, intent: AskPlayRequest) async -> String {
        guard let itemID = await libraryItemID(for: entry) else {
            return AskToolReply.notInLibrary(entry.title.name)
        }
        let item = MediaItem(id: itemID, kind: entry.title.kind == .movie ? .movie : .series, name: entry.title.name,
                             overview: entry.title.overview, year: entry.title.year)
        return await play(item: item, catalog: entry.title, intent: intent)
    }

    private func play(item: MediaItem, catalog: CatalogTitle?, intent: AskPlayRequest) async -> String {
        guard let service = app.service else { return "notSignedIn" }
        let (season, episode, episodeTitle) = (intent.season, intent.episode, intent.episodeTitle)
        onActivity("Starting \(item.name)")
        // search results carry no logo, so the loading screen showed the
        // name in plain text. look it up as home cards do, while the server
        // resolves what to play.
        async let logo = logo(for: catalog)
        do {
            let target: MediaItem
            var label = item.name
            if item.kind == .series, season != nil || episode != nil || episodeTitle?.trimmed != nil {
                // a show is a series id; the player needs the episode's own id
                let series = seriesID(of: item)
                let episodes = try await service.loadEpisodes(seriesID: series).filter(\.isPlayable)
                let found = AskEpisodeMatcher.pick(in: episodes, season: season, episode: episode, name: episodeTitle,
                                                   title: { $0.item.name }, at: { $0.coordinates }, last: { $0.lastEpisodeNumber })
                guard let found else {
                    return AskToolReply.episodeNotFound(item.name, season: season, episode: episode, name: episodeTitle?.trimmed)
                }
                target = found.item
                label = "\(item.name) S\(found.coordinates.season) E\(found.coordinates.episode) “\(found.item.name)”"
            } else {
                // a show without an episode continues where the person is
                target = try await service.playTarget(for: item)
                if item.kind == .series, let s = target.seasonNumber, let e = target.episodeNumber { label = "\(item.name) S\(s) E\(e)" }
            }
            let logoURL = await logo
            let artwork = catalog.map { PlayerArtwork(backdrop: ArtworkURL.hero($0).first, logo: logoURL) }
            onDestination(.route(.player(target, artwork: artwork), artwork: nil))
            return AskToolReply.playing(label)
        } catch {
            return "playFailed: \(item.name) could not start. \(error.localizedDescription)"
        }
    }

    /// The title's logo, or the one a card lookup finds (shared with the
    /// cards, so a result card that already found it costs nothing).
    private func logo(for title: CatalogTitle?) async -> URL? {
        guard let title else { return nil }
        if let logo = title.logo { return logo }
        guard MetadataClient.needsCardArtwork(title) else { return nil }
        if let cached = metadata.cachedCardArtwork(for: title) { return cached.logo }
        return await metadata.sharedCardArtwork(for: title)?.logo
    }

    /// The library copy of a search result. The cached library index can
    /// miss a title the server has (some servers list only part of their
    /// library there), so a miss asks the server by IMDb id, as the title
    /// page does before it shows Play.
    private func libraryItemID(for entry: CatalogEntry) async -> String? {
        if let id = entry.libraryItemID { return id }
        guard let service = app.service,
              case let .available(id) = try? await service.libraryAvailability(for: entry.title) else { return nil }
        return id
    }

    /// The show's episodes on the server, when it is in the library.
    private func libraryEpisodes(of entry: CatalogEntry?, onScreen: Bool) async -> [SeriesEpisode] {
        guard let service = app.service else { return [] }
        let series: String
        if let entry {
            guard let id = await libraryItemID(for: entry) else { return [] }
            series = id
        } else if onScreen, let item = context.libraryItem {
            series = seriesID(of: item)
        } else {
            return []
        }
        return (try? await service.loadEpisodes(seriesID: series)) ?? []
    }

    private func seriesID(of item: MediaItem) -> String {
        item.kind == .episode ? item.seriesID ?? item.id : item.id
    }
}

extension String {
    /// The text without surrounding spaces, or nil when nothing is left.
    fileprivate var trimmed: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
#endif
