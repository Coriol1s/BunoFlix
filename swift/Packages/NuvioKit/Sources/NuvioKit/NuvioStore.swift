import Foundation
import Observation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A title or episode as addons, plugins and the Nuvio account name it.
public struct NuvioTitle: Hashable, Codable, Sendable {
    /// `tt0111161`, or an addon's own ID such as `kitsu:1`.
    public var contentID: String
    public var isMovie: Bool
    public var name: String
    /// The movie's ID, or `tt0111161:1:2` for an episode.
    public var videoID: String
    public var season: Int?
    public var episode: Int?
    public var tmdbID: Int?

    public init(contentID: String, isMovie: Bool, name: String, videoID: String? = nil, season: Int? = nil, episode: Int? = nil, tmdbID: Int? = nil) {
        self.contentID = contentID
        self.isMovie = isMovie
        self.name = name
        self.videoID = videoID ?? contentID
        self.season = season
        self.episode = episode
        self.tmdbID = tmdbID
    }

    public var type: String { isMovie ? "movie" : "series" }
    public var key: String { NuvioProgress.key(contentID, season, episode) }
}

public struct InstalledAddon: Identifiable, Hashable, Codable, Sendable {
    public var id: String { address.manifest }
    public var address: AddonAddress
    public var name: String?
    public var enabled = true
    public var manifest: AddonManifest?
    public var problem: String?

    public var title: String { name ?? manifest?.name ?? address.base.replacingOccurrences(of: "https://", with: "") }
}

public struct InstalledPlugin: Identifiable, Hashable, Codable, Sendable {
    public struct Scraper: Identifiable, Hashable, Codable, Sendable {
        public var id: String
        public var name: String
        public var types: [String]
        public var enabled: Bool
        /// The repository switched it off, or it doesn't run on iOS.
        public var available: Bool
    }

    public var id: String { address.manifest }
    public var address: AddonAddress
    public var name: String
    public var version = ""
    public var scrapers: [Scraper] = []
    public var refreshed: Date?
    public var problem: String?
}

public enum SourceUpdate: Sendable {
    /// The addons and plugins being asked.
    case started([String])
    case finished(String, [AddonStream], problem: String?)
}

/// Nuvio mode's own data: addons, plugins, what was watched and saved, and
/// the Nuvio account that keeps them in step. It works without an account;
/// changes made offline wait here until the account answers.
@MainActor
@Observable
public final class NuvioStore {
    /// Saves outside the app's sign-ins and preferences.
    public struct Vault: Sendable {
        public var read: @Sendable (String) -> String
        public var write: @Sendable (String, String) -> Void

        public init(read: @escaping @Sendable (String) -> String, write: @escaping @Sendable (String, String) -> Void) {
            self.read = read
            self.write = write
        }
    }

    enum AddonEdit: Hashable, Codable, Sendable {
        case add(NuvioLink)
        case remove(String)
        case enable(String, Bool)
        /// The whole order, by address.
        case order([String])
    }

    /// One profile's data and the changes the account hasn't seen.
    struct State: Codable, Sendable, Equatable {
        var addons: [InstalledAddon] = []
        var plugins: [InstalledPlugin] = []
        var progress: [String: NuvioProgress] = [:]
        var watched: [String: NuvioWatched] = [:]
        var saved: [String: NuvioSaved] = [:]
        /// The stream release last played for a title, to stay with it.
        var releases: [String: String] = [:]

        var addonEdits: [AddonEdit] = []
        var pluginEdits: [AddonEdit] = []
        var newProgress: Set<String> = []
        var goneProgress: Set<String> = []
        var newWatched: Set<String> = []
        var goneWatched: [String: NuvioWatched] = [:]
        var newSaved: Set<String> = []
        var goneSaved: [String: NuvioSaved] = [:]
    }

    struct Account: Codable, Sendable, Equatable {
        var server: NuvioServer
        var profile: Int
        var profiles: [NuvioProfile]
    }

    struct Settings: Codable, Sendable, Equatable {
        var pluginsEnabled = false
        var playsBest = true
        var ranksCatalogs = true
        var picker = StreamPicker(language: "hi")
        var disabledScrapers: Set<String> = []
        var enabledScrapers: Set<String> = []
    }

    public enum SyncState: Equatable, Sendable {
        case idle, syncing
        case done(Date)
        case failed(String)
    }

    private(set) var state = State()
    private(set) var account: Account?
    var settings = Settings()
    public private(set) var sync = SyncState.idle
    /// Goes up when rows made from this store should be made again.
    public private(set) var homeRevision = 0
    /// Goes up when progress or watched marks change.
    public private(set) var watchRevision = 0
    public private(set) var isSignedIn = false

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let vault: Vault
    @ObservationIgnored let client: AddonClient
    @ObservationIgnored private let net: PluginNet
    @ObservationIgnored private let web: URLSession
    @ObservationIgnored private var cloud: NuvioCloud?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    /// Something changed while a sync ran.
    @ObservationIgnored private var syncAgain = false
    @ObservationIgnored private var lastSync = Date.distantPast
    @ObservationIgnored private var code: [String: String] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    public init(folder: URL, vault: Vault, client: AddonClient = AddonClient(), net: PluginNet = .shared, web: URLSession = .shared) {
        self.folder = folder
        self.vault = vault
        self.client = client
        self.net = net
        self.web = web
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent("plugins"), withIntermediateDirectories: true)
        settings = load("settings.json") ?? Settings()
        account = load("account.json")
        if let account {
            let session = JSONDecoder.nuvio(NuvioSession.self, from: Data(vault.read(Self.sessionKey).utf8))
            cloud = makeCloud(account.server, session)
            isSignedIn = session != nil
        }
        state = load(stateFile) ?? State()
    }

    // MARK: Files

    private nonisolated static let sessionKey = "nuvioSession"

    private var stateFile: String {
        guard let account else { return "state-local.json" }
        let host = URL(string: account.server.url)?.host ?? "nuvio"
        return "state-\(host)-\(account.profile).json"
    }

    private func load<T: Decodable>(_ name: String) -> T? {
        (try? Data(contentsOf: folder.appendingPathComponent(name))).flatMap { JSONDecoder.nuvio(T.self, from: $0) }
    }

    private func write(_ value: some Encodable & Sendable, _ name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: folder.appendingPathComponent(name), options: .atomic)
    }

    /// Saves now. Progress ticks use `saveSoon`.
    public func save() {
        saveTask?.cancel()
        saveTask = nil
        write(state, stateFile)
    }

    private func saveSoon() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    private func saveSettings() { write(settings, "settings.json") }

    // MARK: Settings

    public var pluginsEnabled: Bool {
        get { settings.pluginsEnabled }
        set { settings.pluginsEnabled = newValue; saveSettings() }
    }
    /// Play starts the best source at once instead of showing the list.
    public var playsBest: Bool {
        get { settings.playsBest }
        set { settings.playsBest = newValue; saveSettings() }
    }
    public var ranksCatalogs: Bool {
        get { settings.ranksCatalogs }
        set { settings.ranksCatalogs = newValue; saveSettings(); homeRevision += 1 }
    }
    /// ISO 639-1, or empty for no preference.
    public var language: String {
        get { settings.picker.language ?? "" }
        set { settings.picker.language = newValue.isEmpty ? nil : newValue; saveSettings() }
    }
    public var maxResolution: Int {
        get { settings.picker.maxResolution }
        set { settings.picker.maxResolution = newValue; saveSettings() }
    }

    /// How the list of sources is sorted, the first counting most.
    public var sourceSorts: [StreamPicker.Sort] {
        get { settings.picker.sorts }
        set { settings.picker.sorts = newValue; saveSettings() }
    }

    // MARK: Addons

    public var addons: [InstalledAddon] { state.addons }
    public var activeAddons: [InstalledAddon] { state.addons.filter { $0.enabled && $0.manifest != nil } }
    /// Something here could find a stream.
    public var canFindSources: Bool {
        activeAddons.contains { $0.manifest?.offersStreams == true } || (pluginsEnabled && !activeScrapers.isEmpty)
    }

    /// Reads the addon at `link` and adds it. Nothing is added when it fails.
    public func addAddon(_ link: String) async throws {
        guard let address = AddonAddress(link) else { throw AddonError.badAddress }
        let manifest = try await client.manifest(address)
        if manifest.configurationRequired { throw AddonError.needsSetup }
        guard !state.addons.contains(where: { $0.id == address.manifest }) else { return }
        state.addons.append(InstalledAddon(address: address, manifest: manifest))
        edit(addon: .add(NuvioLink(url: address.manifest, name: manifest.name, enabled: true)))
    }

    public func removeAddon(_ id: String) {
        state.addons.removeAll { $0.id == id }
        edit(addon: .remove(id))
    }

    public func setAddon(_ id: String, enabled: Bool) {
        guard let i = state.addons.firstIndex(where: { $0.id == id }) else { return }
        state.addons[i].enabled = enabled
        edit(addon: .enable(id, enabled))
    }

    public func moveAddons(from source: IndexSet, to target: Int) {
        var list = state.addons
        let moving = source.map { list[$0] }
        for i in source.sorted(by: >) { list.remove(at: i) }
        list.insert(contentsOf: moving, at: min(list.count, max(0, target - source.filter { $0 < target }.count)))
        state.addons = list
        edit(addon: .order(list.map(\.id)))
    }

    private func edit(addon change: AddonEdit) {
        if account != nil { state.addonEdits.append(change) }
        homeRevision += 1
        save()
        syncSoon()
    }

    /// Reads every manifest again. An addon that doesn't answer keeps its last one.
    public func refreshAddons() async {
        let client = client
        let found = await withTaskGroup(of: (String, Result<AddonManifest, any Error>).self) { group in
            for addon in state.addons {
                group.addTask {
                    do { return (addon.id, .success(try await client.manifest(addon.address))) } catch { return (addon.id, .failure(error)) }
                }
            }
            var out: [String: Result<AddonManifest, any Error>] = [:]
            for await (id, result) in group { out[id] = result }
            return out
        }
        var changed = false
        for i in state.addons.indices {
            switch found[state.addons[i].id] {
            case let .success(manifest)?:
                changed = changed || state.addons[i].manifest?.catalogs != manifest.catalogs
                state.addons[i].manifest = manifest
                state.addons[i].problem = nil
            case let .failure(error)?: state.addons[i].problem = error.localizedDescription
            case nil: break
            }
        }
        if changed { homeRevision += 1 }
        save()
    }

    /// The addons' rows for Home, in their order. Slow ones are left out
    /// after `seconds`, and nothing waits for them.
    public func catalogRows(limit: Int = 30, seconds: Double = 12) async -> [(id: String, name: String, metas: JSONValue)] {
        var jobs: [(id: String, name: String, address: AddonAddress, catalog: AddonManifest.Catalog)] = []
        let several = activeAddons.filter { $0.manifest?.homeCatalogs.isEmpty == false }.count > 1
        for addon in activeAddons {
            for catalog in addon.manifest?.homeCatalogs ?? [] {
                let kind = switch catalog.type { case "movie": "Movies"; case "series": "Series"; default: catalog.type.capitalized }
                let name = catalog.name.localizedCaseInsensitiveContains(kind) ? catalog.name : "\(catalog.name) \(kind)"
                jobs.append(("addon:\(addon.id)|\(catalog.type)|\(catalog.id)", several ? "\(name) · \(addon.title)" : name, addon.address, catalog))
            }
        }
        jobs = Array(jobs.prefix(limit))
        let client = client
        let found = await Self.gather(jobs.enumerated().map { index, job in
            { @Sendable in (try? await client.catalog(job.address, job.catalog)).map { (index, $0) } }
        }, seconds: seconds)
        let byIndex = Dictionary(found.map { ($0.0, $0.1) }) { a, _ in a }
        return jobs.enumerated().compactMap { index, job in byIndex[index].map { (job.id, job.name, $0) } }
    }

    /// What the addons find for a search, one list per catalog.
    public func search(_ term: String, seconds: Double = 12) async -> [(id: String, name: String, metas: JSONValue)] {
        var jobs: [(id: String, name: String, address: AddonAddress, catalog: AddonManifest.Catalog)] = []
        for addon in activeAddons {
            for catalog in addon.manifest?.searchCatalogs ?? [] {
                jobs.append(("search:\(addon.id)|\(catalog.type)|\(catalog.id)", "\(catalog.name) · \(addon.title)", addon.address, catalog))
            }
        }
        jobs = Array(jobs.prefix(16))
        let client = client
        let found = await Self.gather(jobs.enumerated().map { index, job in
            { @Sendable in (try? await client.catalog(job.address, job.catalog, search: term)).map { (index, $0) } }
        }, seconds: seconds)
        let byIndex = Dictionary(found.map { ($0.0, $0.1) }) { a, _ in a }
        return jobs.enumerated().compactMap { index, job in byIndex[index].map { (job.id, job.name, $0) } }
    }

    /// The first addon's details for a title, for IDs TMDB doesn't know.
    public func meta(contentID: String, isMovie: Bool) async -> JSONValue? {
        let type = isMovie ? "movie" : "series"
        for addon in activeAddons where addon.manifest?.supports("meta", type: type, id: contentID) == true {
            if let meta = try? await client.meta(addon.address, type: type, id: contentID)["meta"] { return meta }
            if Task.isCancelled { return nil }
        }
        return nil
    }

    /// Runs jobs together and returns what finished within `seconds`.
    private static func gather<T: Sendable>(_ jobs: [@Sendable () async -> T?], seconds: Double) async -> [T] {
        guard !jobs.isEmpty else { return [] }
        return await withTaskGroup(of: (Bool, T?).self) { group in
            for job in jobs { group.addTask { (false, await job()) } }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return (true, nil)
            }
            var out: [T] = [], left = jobs.count
            for await (timedOut, value) in group {
                if timedOut { break }
                if let value { out.append(value) }
                left -= 1
                if left == 0 { break }
            }
            group.cancelAll()
            return out
        }
    }

    // MARK: Plugins

    public var plugins: [InstalledPlugin] { state.plugins }

    private func isOn(_ scraper: InstalledPlugin.Scraper) -> Bool {
        scraper.available && (scraper.enabled ? !settings.disabledScrapers.contains(scraper.id) : settings.enabledScrapers.contains(scraper.id))
    }
    public func isScraperOn(_ scraper: InstalledPlugin.Scraper) -> Bool { isOn(scraper) }
    var activeScrapers: [InstalledPlugin.Scraper] { state.plugins.flatMap(\.scrapers).filter(isOn) }

    public func setScraper(_ scraper: InstalledPlugin.Scraper, enabled: Bool) {
        settings.disabledScrapers.remove(scraper.id)
        settings.enabledScrapers.remove(scraper.id)
        if enabled != scraper.enabled {
            if enabled { settings.enabledScrapers.insert(scraper.id) } else { settings.disabledScrapers.insert(scraper.id) }
        }
        saveSettings()
    }

    public func addPlugin(_ link: String) async throws {
        guard let address = AddonAddress(link) else { throw AddonError.badAddress }
        guard !state.plugins.contains(where: { $0.id == address.manifest }) else { return }
        let plugin = try await fetch(InstalledPlugin(address: address, name: ""))
        guard !state.plugins.contains(where: { $0.id == address.manifest }) else { return }
        state.plugins.append(plugin)
        edit(plugin: .add(NuvioLink(url: address.manifest, name: plugin.name, enabled: true)))
    }

    public func removePlugin(_ id: String) {
        for scraper in state.plugins.first(where: { $0.id == id })?.scrapers ?? [] { drop(code: scraper.id) }
        state.plugins.removeAll { $0.id == id }
        edit(plugin: .remove(id))
    }

    private func edit(plugin change: AddonEdit) {
        if account != nil { state.pluginEdits.append(change) }
        save()
        syncSoon()
    }

    /// Updates plugin code older than `hours`.
    public func refreshPlugins(olderThan hours: Double = 6) async {
        for plugin in state.plugins where -(plugin.refreshed?.timeIntervalSinceNow ?? -.infinity) > hours * 3600 {
            let result: InstalledPlugin
            do { result = try await fetch(plugin) } catch {
                if let i = state.plugins.firstIndex(where: { $0.id == plugin.id }) { state.plugins[i].problem = error.localizedDescription }
                continue
            }
            if let i = state.plugins.firstIndex(where: { $0.id == plugin.id }) { state.plugins[i] = result }
        }
        save()
    }

    /// Downloads a repository's manifest and each scraper's code.
    private func fetch(_ plugin: InstalledPlugin) async throws -> InstalledPlugin {
        guard let url = URL(string: plugin.address.manifest) else { throw AddonError.badAddress }
        guard let manifest = PluginManifest(try await client.json(url, timeout: 20)) else { throw AddonError.notAnAddon }
        var plugin = plugin
        plugin.name = manifest.name
        plugin.version = manifest.version
        plugin.problem = nil
        plugin.refreshed = Date()
        let old = Set(plugin.scrapers.map(\.id))
        let web = web
        var scrapers: [InstalledPlugin.Scraper] = []
        for row in manifest.scrapers {
            let id = "\(plugin.id.lowercased()):\(row.id)"
            if let codeURL = manifest.codeURL(for: row, repository: plugin.address),
               let (data, response) = try? await web.data(for: URLRequest(url: codeURL, timeoutInterval: 20)),
               (response as? HTTPURLResponse)?.statusCode == 200, data.count < 8 << 20 {
                let text = String(decoding: data, as: UTF8.self)
                code[id] = text
                try? Data(text.utf8).write(to: codeFile(id), options: .atomic)
            } else if !old.contains(id) {
                continue
            }
            scrapers.append(.init(id: id, name: row.name, types: row.types, enabled: row.enabled, available: row.enabled && row.runsHere))
        }
        guard !scrapers.isEmpty else { throw AddonError.unreachable }
        plugin.scrapers = scrapers
        return plugin
    }

    private func codeFile(_ id: String) -> URL {
        let name = PluginCrypto.hex((try? PluginCrypto.digest("SHA256", Array(id.utf8))) ?? [])
        return folder.appendingPathComponent("plugins/\(name).js")
    }

    private func drop(code id: String) {
        code[id] = nil
        try? FileManager.default.removeItem(at: codeFile(id))
    }

    private func script(_ id: String) -> String? {
        if let text = code[id] { return text }
        let text = try? String(contentsOf: codeFile(id), encoding: .utf8)
        code[id] = text
        return text
    }

    // MARK: Sources

    /// Asks every addon and plugin that covers the title, and hands back
    /// each answer as it arrives. Ending the loop stops the rest.
    public func sources(for title: NuvioTitle) -> AsyncStream<SourceUpdate> {
        let client = client, net = net
        let asked = activeAddons.filter { $0.manifest?.supports("stream", type: title.type, id: title.videoID) == true }
        var scripts: [(InstalledPlugin.Scraper, String)] = []
        if pluginsEnabled, title.tmdbID != nil {
            for scraper in activeScrapers where scraper.types.contains(where: { title.isMovie ? $0 == "movie" : ["tv", "series", "show"].contains($0) }) {
                if let text = script(scraper.id) { scripts.append((scraper, text)) }
            }
        }
        let jobs = scripts
        return AsyncStream { out in
            let task = Task {
                out.yield(.started(asked.map(\.title) + jobs.map(\.0.name)))
                await withTaskGroup(of: Void.self) { group in
                    for addon in asked {
                        group.addTask {
                            do {
                                let found = try await client.streams(addon.address, addon: addon.title, type: title.type, videoID: title.videoID)
                                out.yield(.finished(addon.title, found, problem: nil))
                            } catch { out.yield(.finished(addon.title, [], problem: error.localizedDescription)) }
                        }
                    }
                    // plugins run a few at a time: each holds its own engine.
                    group.addTask {
                        await withTaskGroup(of: Void.self) { plugins in
                            for (index, (scraper, text)) in jobs.enumerated() {
                                if index >= 4 { await plugins.next() }
                                guard !Task.isCancelled else { break }
                                plugins.addTask {
                                    do {
                                        let request = PluginRequest(tmdbID: title.tmdbID.map(String.init) ?? "", isMovie: title.isMovie,
                                                                    season: title.season, episode: title.episode)
                                        let found = try await PluginRunner.streams(code: text, scraperID: scraper.id, name: scraper.name,
                                                                                  request: request, net: net)
                                        out.yield(.finished(scraper.name, found, problem: nil))
                                    } catch { out.yield(.finished(scraper.name, [], problem: error.localizedDescription)) }
                                }
                            }
                        }
                    }
                }
                out.finish()
            }
            out.onTermination = { _ in task.cancel() }
        }
    }

    public func ranked(_ streams: [AddonStream], for title: NuvioTitle) -> [AddonStream] {
        settings.picker.ranked(streams, bingeGroup: state.releases[title.contentID])
    }

    /// The order the list of sources shows them in.
    public func listed(_ streams: [AddonStream], for title: NuvioTitle) -> [AddonStream] {
        settings.picker.listed(streams, bingeGroup: state.releases[title.contentID])
    }

    /// The best sources, found quickly: once one can play, slower addons get
    /// a moment to better it, and then the choice is made.
    public func bestSources(for title: NuvioTitle, grace: Double = 2.5) async -> [AddonStream] {
        var found: [AddonStream] = []
        let updates = sources(for: title)
        await withTaskGroup(of: SourceUpdate?.self) { group in
            // one reader, handing over each answer, against a clock that
            // starts with the first playable source.
            let box = UpdateBox(updates)
            group.addTask { await box.next() }
            var ticking = false
            while let result = await group.next() {
                guard let update = result else { break }
                if case let .finished(_, streams, _) = update {
                    found += streams
                    // the release played before is the answer; no need to wait.
                    if let release = state.releases[title.contentID], streams.contains(where: { $0.kind == .direct && $0.bingeGroup == release }) { break }
                    if !ticking, found.contains(where: { $0.kind == .direct }) {
                        ticking = true
                        group.addTask {
                            try? await Task.sleep(for: .seconds(grace))
                            return nil
                        }
                    }
                }
                group.addTask { await box.next() }
            }
            group.cancelAll()
        }
        return ranked(found, for: title)
    }

    private actor UpdateBox {
        private var iterator: AsyncStream<SourceUpdate>.Iterator
        init(_ stream: AsyncStream<SourceUpdate>) { iterator = stream.makeAsyncIterator() }
        func next() async -> SourceUpdate? {
            var copy = iterator
            let value = await copy.next(isolation: self)
            iterator = copy
            return value
        }
    }

    public func subtitles(for title: NuvioTitle) async -> [AddonSubtitle] {
        let client = client
        let asked = activeAddons.filter { $0.manifest?.supports("subtitles", type: title.type, id: title.videoID) == true }
        let found = await Self.gather(asked.enumerated().map { index, addon in
            { @Sendable in (try? await client.subtitles(addon.address, type: title.type, videoID: title.videoID)).map { (index, $0) } }
        }, seconds: 6)
        var seen = Set<URL>()
        return found.sorted { $0.0 < $1.0 }.flatMap(\.1).filter { seen.insert($0.url).inserted }
    }

    public func played(_ stream: AddonStream, for title: NuvioTitle) {
        settings.picker.played(stream)
        saveSettings()
        if let release = stream.bingeGroup { state.releases[title.contentID] = release }
        saveSoon()
    }

    public func failed(_ stream: AddonStream) {
        settings.picker.failed(stream)
        saveSettings()
    }

    // MARK: Watching

    private static var now: Int { Int(Date().timeIntervalSince1970 * 1000) }

    public func progress(for title: NuvioTitle) -> NuvioProgress? { state.progress[title.key] }
    public func progress(contentID: String, season: Int?, episode: Int?) -> NuvioProgress? {
        state.progress[NuvioProgress.key(contentID, season, episode)]
    }
    public func isWatched(contentID: String, season: Int?, episode: Int?) -> Bool {
        let key = NuvioProgress.key(contentID, season, episode)
        return state.watched[key] != nil || state.progress[key]?.isFinished == true
    }

    /// The latest thing watched of each title, newest first.
    public var recent: [NuvioProgress] {
        Dictionary(grouping: state.progress.values, by: \.contentID).values
            .compactMap { $0.max { $0.lastWatched < $1.lastWatched } }
            .sorted { $0.lastWatched > $1.lastWatched }
    }
    /// Started and not finished, newest first.
    public var continuing: [NuvioProgress] {
        recent.filter { !$0.isFinished && $0.position > 30_000 && $0.duration > 0 && !isWatchedSince($0) }
    }
    private func isWatchedSince(_ entry: NuvioProgress) -> Bool { (state.watched[entry.key]?.watchedAt ?? 0) >= entry.lastWatched }
    public var watchedItems: [NuvioWatched] { state.watched.values.sorted { $0.watchedAt > $1.watchedAt } }

    /// Notes where playback is, in seconds. `final` also sends it to the account.
    public func record(_ title: NuvioTitle, position: Double, duration: Double, ended: Bool = false, final: Bool = false) {
        guard duration > 0, position.isFinite, duration.isFinite, position >= 0 else { return }
        let entry = NuvioProgress(contentID: title.contentID, type: title.type, videoID: title.videoID, season: title.season, episode: title.episode,
                                  position: Int((ended ? duration : min(position, duration)) * 1000), duration: Int(duration * 1000), lastWatched: Self.now)
        state.progress[entry.key] = entry
        state.newProgress.insert(entry.key)
        state.goneProgress.remove(entry.key)
        if entry.isFinished, state.watched[entry.key] == nil { mark(title, at: entry.lastWatched) }
        if final {
            watchRevision += 1
            save()
            syncSoon(after: 0.2)
        } else {
            saveSoon()
        }
    }

    private func mark(_ title: NuvioTitle, at time: Int) {
        let key = title.key
        state.watched[key] = NuvioWatched(contentID: title.contentID, type: title.type, title: title.name, season: title.season, episode: title.episode, watchedAt: time)
        state.newWatched.insert(key)
        state.goneWatched[key] = nil
    }

    /// Marks titles or episodes watched or not, and forgets their positions.
    public func setWatched(_ watched: Bool, _ titles: [NuvioTitle]) {
        for title in titles {
            let key = title.key
            if watched { mark(title, at: Self.now) } else if let old = state.watched.removeValue(forKey: key) {
                state.newWatched.remove(key)
                state.goneWatched[key] = old
            }
            forget(key)
        }
        watchRevision += 1
        save()
        syncSoon()
    }

    private func forget(_ key: String) {
        guard state.progress.removeValue(forKey: key) != nil else { return }
        state.newProgress.remove(key)
        state.goneProgress.insert(key)
    }

    /// Takes a title out of Continue Watching.
    public func removeFromContinue(contentID: String) {
        for entry in state.progress.values where entry.contentID == contentID && !entry.isFinished { forget(entry.key) }
        watchRevision += 1
        save()
        syncSoon()
    }

    // MARK: Library

    public var saved: [NuvioSaved] { state.saved.values.sorted { $0.addedAt == $1.addedAt ? $0.id < $1.id : $0.addedAt > $1.addedAt } }
    public func isSaved(contentID: String, isMovie: Bool) -> Bool { state.saved["\(isMovie ? "movie" : "series"):\(contentID)"] != nil }

    public func setSaved(_ saved: Bool, _ item: NuvioSaved) {
        if saved {
            var item = item
            if item.addedAt == 0 { item.addedAt = Self.now }
            state.saved[item.id] = item
            state.newSaved.insert(item.id)
            state.goneSaved[item.id] = nil
        } else if let old = state.saved.removeValue(forKey: item.id) {
            state.newSaved.remove(item.id)
            state.goneSaved[item.id] = old
        }
        save()
        syncSoon()
    }

    // MARK: Account

    public var server: NuvioServer { account?.server ?? .official }
    public var profiles: [NuvioProfile] { account?.profiles ?? [] }
    public var profile: NuvioProfile? { account.flatMap { a in a.profiles.first { $0.index == a.profile } } }

    private func makeCloud(_ server: NuvioServer, _ session: NuvioSession?) -> NuvioCloud {
        var client = vault.read("nuvioClient")
        if client.isEmpty {
            client = "bunoflix-" + UUID().uuidString.lowercased()
            vault.write("nuvioClient", client)
        }
        let vault = vault
        return NuvioCloud(server: server, session: session, clientID: client, web: web) { [weak self] session in
            // written before anything else can use it: a refresh token works once.
            vault.write(Self.sessionKey, session.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? "")
            Task { @MainActor in self?.isSignedIn = session != nil && self?.account != nil }
        }
    }

    /// Starts a sign-in. Show the code, then call `finishSignIn`.
    public func startSignIn(server: NuvioServer, device: String) async throws -> (NuvioCloud, NuvioCloud.DeviceCode) {
        let cloud = makeCloud(server, nil)
        return (cloud, try await cloud.startSignIn(device: device))
    }

    /// Waits for approval and returns the account's profiles to choose from.
    public func finishSignIn(_ cloud: NuvioCloud, _ code: NuvioCloud.DeviceCode) async throws -> [NuvioProfile] {
        try await cloud.finishSignIn(code)
        return try await cloud.profiles()
    }

    /// Opens a profile. What was done here without an account joins it.
    public func open(_ profile: NuvioProfile, of profiles: [NuvioProfile], on cloud: NuvioCloud? = nil) async {
        syncTask?.cancel()
        save()
        guard let cloud = cloud ?? self.cloud else { return }
        let local = account == nil ? state : nil
        self.cloud = cloud
        account = Account(server: cloud.server, profile: profile.index, profiles: profiles)
        write(account, "account.json")
        isSignedIn = true
        state = load(stateFile) ?? State()
        if let local { adopt(local) }
        homeRevision += 1
        watchRevision += 1
        save()
        await syncNow()
    }

    /// Adds what was made signed out to this profile, as changes to send.
    private func adopt(_ local: State) {
        for addon in local.addons where !state.addons.contains(where: { $0.id == addon.id }) {
            state.addons.append(addon)
            state.addonEdits.append(.add(NuvioLink(url: addon.id, name: addon.manifest?.name, enabled: addon.enabled)))
        }
        for plugin in local.plugins where !state.plugins.contains(where: { $0.id == plugin.id }) {
            state.plugins.append(plugin)
            state.pluginEdits.append(.add(NuvioLink(url: plugin.id, name: plugin.name, enabled: true)))
        }
        for (key, entry) in local.progress where entry.lastWatched > state.progress[key]?.lastWatched ?? 0 {
            state.progress[key] = entry
            state.newProgress.insert(key)
        }
        for (key, item) in local.watched where state.watched[key] == nil {
            state.watched[key] = item
            state.newWatched.insert(key)
        }
        for (key, item) in local.saved where state.saved[key] == nil {
            state.saved[key] = item
            state.newSaved.insert(key)
        }
        state.releases.merge(local.releases) { mine, _ in mine }
        write(State(), "state-local.json")
    }

    public func verifyPIN(_ pin: String, for profile: NuvioProfile, on cloud: NuvioCloud? = nil) async throws -> Bool {
        guard let cloud = cloud ?? self.cloud else { throw NuvioError.signedOut }
        return try await cloud.verifyPIN(pin, profile: profile.index)
    }

    /// Ends the sign-in here. Addons and history stay on this device.
    public func signOut() async {
        syncTask?.cancel()
        save()
        var kept = state
        kept.addonEdits = []; kept.pluginEdits = []
        kept.newProgress = []; kept.goneProgress = []; kept.newWatched = []; kept.goneWatched = [:]; kept.newSaved = []; kept.goneSaved = [:]
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(stateFile))
        let old = cloud
        cloud = nil
        account = nil
        isSignedIn = false
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("account.json"))
        state = kept
        sync = .idle
        save()
        homeRevision += 1
        await old?.signOut()
    }

    // MARK: Sync

    /// Syncs when the last time was over `minutes` ago.
    public func syncIfNeeded(minutes: Double = 5) async {
        guard isSignedIn, -lastSync.timeIntervalSinceNow > minutes * 60 else { return }
        await syncNow()
    }

    private func syncSoon(after seconds: Double = 2) {
        guard isSignedIn else { return }
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    /// Reads the account, lays this device's unsent changes over it, and
    /// sends those. A failed read changes and sends nothing.
    public func syncNow() async {
        guard isSignedIn, let cloud, let account else { return }
        guard sync != .syncing else {
            syncAgain = true
            return
        }
        sync = .syncing
        defer {
            if syncAgain {
                syncAgain = false
                syncSoon()
            }
        }
        let index = account.profile
        do {
            let profiles = try await cloud.profiles()
            guard self.account?.profile == index, self.cloud === cloud else { sync = .idle; return }
            self.account?.profiles = profiles
            write(self.account, "account.json")
            let current = profiles.first { $0.index == index }
            try await syncLinks(cloud, profile: index, addonProfile: current?.usesPrimaryAddons == true ? 1 : index,
                                pluginProfile: current?.usesPrimaryPlugins == true ? 1 : index)
            try await syncWatching(cloud, index)
            try await syncLibrary(cloud, index)
            guard self.account?.profile == index else { sync = .idle; return }
            lastSync = Date()
            sync = .done(lastSync)
        } catch NuvioError.signedOut {
            isSignedIn = false
            sync = .failed(NuvioError.signedOut.localizedDescription)
        } catch is CancellationError {
            sync = .idle
        } catch {
            sync = .failed(error.localizedDescription)
        }
        save()
    }

    private func stillOpen(_ index: Int) throws {
        guard account?.profile == index else { throw CancellationError() }
    }

    static func apply(_ edits: [AddonEdit], to links: [NuvioLink]) -> [NuvioLink] {
        // compare addresses as this app writes them, whatever form was stored.
        func id(_ link: NuvioLink) -> String { AddonAddress(link.url)?.manifest ?? link.url }
        var links = links
        for edit in edits {
            switch edit {
            case let .add(link): if !links.contains(where: { id($0) == id(link) }) { links.append(link) }
            case let .remove(url): links.removeAll { id($0) == url }
            case let .enable(url, on): for i in links.indices where id(links[i]) == url { links[i].enabled = on }
            case let .order(order):
                let rank = Dictionary(order.enumerated().map { ($1, $0) }) { a, _ in a }
                links = links.enumerated().sorted { a, b in
                    let x = rank[id(a.element)] ?? order.count + a.offset, y = rank[id(b.element)] ?? order.count + b.offset
                    return x < y
                }.map(\.element)
            }
        }
        return links
    }

    private func syncLinks(_ cloud: NuvioCloud, profile: Int, addonProfile: Int, pluginProfile: Int) async throws {
        let addonEdits = state.addonEdits
        var links = try await cloud.addons(profile: addonProfile)
        try stillOpen(profile)
        if !addonEdits.isEmpty {
            links = Self.apply(addonEdits, to: links)
            try await cloud.save(addons: links, profile: addonProfile)
            try stillOpen(profile)
            state.addonEdits.removeFirst(min(addonEdits.count, state.addonEdits.count))
        }
        let newer = Self.apply(state.addonEdits, to: links)
        let known = Dictionary(state.addons.map { ($0.id, $0) }) { a, _ in a }
        let addons = newer.compactMap { link -> InstalledAddon? in
            guard let address = AddonAddress(link.url) else { return nil }
            var addon = known[address.manifest] ?? InstalledAddon(address: address)
            addon.enabled = link.enabled
            addon.name = link.name == addon.manifest?.name ? nil : link.name
            return addon
        }
        if addons != state.addons {
            state.addons = addons
            homeRevision += 1
            if addons.contains(where: { $0.manifest == nil }) { Task { await refreshAddons() } }
        }

        let pluginEdits = state.pluginEdits
        var repositories = try await cloud.plugins(profile: pluginProfile)
        try stillOpen(profile)
        if !pluginEdits.isEmpty {
            repositories = Self.apply(pluginEdits, to: repositories)
            try await cloud.save(plugins: repositories, profile: pluginProfile)
            try stillOpen(profile)
            state.pluginEdits.removeFirst(min(pluginEdits.count, state.pluginEdits.count))
        }
        let have = Dictionary(state.plugins.map { ($0.id, $0) }) { a, _ in a }
        let plugins = Self.apply(state.pluginEdits, to: repositories).compactMap { link -> InstalledPlugin? in
            guard let address = AddonAddress(link.url) else { return nil }
            return have[address.manifest] ?? InstalledPlugin(address: address, name: link.name ?? address.base)
        }
        if plugins != state.plugins { state.plugins = plugins }
        // code is only downloaded once plugins are switched on.
        if pluginsEnabled, plugins.contains(where: { $0.refreshed == nil }) { Task { await refreshPlugins() } }
    }

    private func syncWatching(_ cloud: NuvioCloud, _ index: Int) async throws {
        let sentKeys = state.newProgress, goneKeys = state.goneProgress
        let sent = sentKeys.compactMap { state.progress[$0] }
        try await cloud.push(progress: sent, profile: index)
        try await cloud.delete(progress: Array(goneKeys), profile: index)
        try stillOpen(index)
        for entry in sent where state.progress[entry.key] == entry { state.newProgress.remove(entry.key) }
        state.goneProgress.subtract(goneKeys)

        let newWatched = state.newWatched.compactMap { state.watched[$0] }, goneWatched = state.goneWatched
        try await cloud.push(watched: newWatched, profile: index)
        try await cloud.delete(watched: Array(goneWatched.values), profile: index)
        try stillOpen(index)
        for item in newWatched where state.watched[item.key] == item { state.newWatched.remove(item.key) }
        for key in goneWatched.keys { state.goneWatched[key] = nil }

        let remote = try await cloud.progress(profile: index)
        let watched = try await cloud.watched(profile: index)
        try stillOpen(index)
        var merged = Dictionary(remote.map { ($0.key, $0) }) { $0.lastWatched >= $1.lastWatched ? $0 : $1 }
        for key in state.goneProgress { merged[key] = nil }
        for key in state.newProgress { if let mine = state.progress[key], mine.lastWatched >= merged[key]?.lastWatched ?? 0 { merged[key] = mine } }
        var seen = Dictionary(watched.map { ($0.key, $0) }) { a, _ in a }
        for key in state.goneWatched.keys { seen[key] = nil }
        for key in state.newWatched { if let mine = state.watched[key] { seen[key] = mine } }
        if merged != state.progress || seen != state.watched {
            state.progress = merged
            state.watched = seen
            watchRevision += 1
        }
    }

    private func syncLibrary(_ cloud: NuvioCloud, _ index: Int) async throws {
        let added = state.newSaved.compactMap { state.saved[$0] }, gone = state.goneSaved
        try await cloud.push(library: added, profile: index)
        try await cloud.delete(library: Array(gone.values), profile: index)
        try stillOpen(index)
        for item in added where state.saved[item.id] == item { state.newSaved.remove(item.id) }
        for key in gone.keys { state.goneSaved[key] = nil }
        let remote = try await cloud.library(profile: index)
        try stillOpen(index)
        var merged = Dictionary(remote.map { ($0.id, $0) }) { a, _ in a }
        for key in state.goneSaved.keys { merged[key] = nil }
        for key in state.newSaved { if let mine = state.saved[key] { merged[key] = mine } }
        if merged != state.saved { state.saved = merged }
    }
}

private extension JSONDecoder {
    static func nuvio<T: Decodable>(_ type: T.Type, from data: Data) -> T? { try? JSONDecoder().decode(type, from: data) }
}
