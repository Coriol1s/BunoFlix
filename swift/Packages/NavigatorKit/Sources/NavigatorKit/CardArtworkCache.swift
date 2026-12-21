import Foundation
import Synchronization

/// Card artwork lookups for titles without a textless poster, shared by
/// every card and kept on disk, so a title looks up once and a restart
/// draws the composed poster on its first frame.
///
/// Cards read it synchronously during layout (`cached(_:)`). Home fills it
/// before it publishes its rows (`MetadataClient.prefetchCardArtwork`), so
/// cards never show the plain poster and then swap.
public final class CardArtworkCache: Sendable {
    public static let shared = CardArtworkCache(file: URL.cachesDirectory.appending(path: "Navigator/Startup/card-artwork.json"))

    static let maxEntries = 4000
    static let maxAge: TimeInterval = 30 * 24 * 60 * 60
    // an empty result is retried sooner: tmdb may add art for new titles.
    static let emptyMaxAge: TimeInterval = 7 * 24 * 60 * 60

    struct Entry: Codable, Sendable {
        let artwork: CardArtwork
        let savedAt: Date
    }

    private struct State {
        var found: [String: Entry] = [:]
        var pending: [String: Task<CardArtwork?, Never>] = [:]
        var restored = false
        var save: Task<Void, Never>?
    }

    private let state = Mutex(State())
    private let file: URL?
    private let saveDelay: Duration

    public init(file: URL?, saveDelay: Duration = .seconds(1)) {
        self.file = file
        self.saveDelay = saveDelay
    }

    /// The cache key: the lookup depends on the TMDB token, so its
    /// revision is part of it. The revision is saved with the settings, so
    /// keys stay valid across launches.
    public static func key(kind: CatalogKind, id: String, tmdbRevision: Int) -> String {
        "\(kind.rawValue):\(id)-\(tmdbRevision)"
    }

    /// The artwork found for `key`, without waiting.
    public func cached(_ key: String) -> CardArtwork? {
        state.withLock { $0.found[key]?.artwork }
    }

    public func isPending(_ key: String) -> Bool {
        state.withLock { $0.pending[key] != nil }
    }

    /// Reads the disk copy once. A lookup found this launch wins.
    public func restore(now: Date = .now) async {
        guard let file, !state.withLock({ $0.restored }) else { return }
        let saved = Self.read(file, now: now)
        state.withLock { state in
            guard !state.restored else { return }
            state.restored = true
            for (key, entry) in saved where state.found[key] == nil { state.found[key] = entry }
        }
    }

    /// The cached artwork, or one shared lookup for every caller. A failed
    /// lookup (nil) is not kept, so the next card tries again.
    public func artwork(key: String, now: Date = .now, lookup: @escaping @Sendable () async -> CardArtwork?) async -> CardArtwork? {
        let task: Task<CardArtwork?, Never> = state.withLock { state in
            if let entry = state.found[key] { return Task { entry.artwork } }
            if let task = state.pending[key] { return task }
            // unstructured, so a lookup a card or prefetch started still
            // fills the cache after that card scrolls away.
            let task = Task { await lookup() }
            state.pending[key] = task
            return task
        }
        let artwork = await task.value
        let stored = state.withLock { state -> Bool in
            state.pending[key] = nil
            guard let artwork, state.found[key]?.artwork != artwork else { return false }
            state.found[key] = Entry(artwork: artwork, savedAt: now)
            if state.found.count > Self.maxEntries { Self.trim(&state.found) }
            return true
        }
        if stored { scheduleSave() }
        return artwork
    }

    /// Keeps the newest entries, with room to grow before the next trim.
    private static func trim(_ found: inout [String: Entry]) {
        let keep = maxEntries * 9 / 10
        let newest = found.sorted { $0.value.savedAt > $1.value.savedAt }.prefix(keep)
        found = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
    }

    private func scheduleSave() {
        guard let file else { return }
        let delay = saveDelay
        state.withLock { state in
            state.save?.cancel()
            // one write after a burst of finds, not one per card.
            state.save = Task { [weak self] in
                guard (try? await Task.sleep(for: delay)) != nil, let self else { return }
                let snapshot = self.state.withLock { $0.found }
                Self.write(snapshot, to: file)
            }
        }
    }

    /// Writes the cache now, for tests and app suspension.
    public func flush() async {
        let pending = state.withLock { state -> Task<Void, Never>? in
            defer { state.save = nil }
            return state.save
        }
        pending?.cancel()
        guard let file else { return }
        Self.write(state.withLock { $0.found }, to: file)
    }

    static func valid(_ entry: Entry, now: Date) -> Bool {
        let artwork = entry.artwork
        let empty = artwork.textlessPoster == nil && artwork.textlessBackdrop == nil && artwork.logo == nil
        let age = now.timeIntervalSince(entry.savedAt)
        return age >= -60 && age < (empty ? emptyMaxAge : maxAge)
    }

    private static func read(_ file: URL, now: Date) -> [String: Entry] {
        guard let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return saved.filter { valid($0.value, now: now) }
    }

    private static func write(_ found: [String: Entry], to file: URL) {
        guard let data = try? JSONEncoder().encode(found) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}

/// Provider copies of titles kept in memory, by title revision, so a card,
/// hero slide or title page made again draws the provider's backdrop and
/// logo on its first frame instead of the summary's and then a swap.
public final class TitleDetailCache: Sendable {
    public static let shared = TitleDetailCache()
    private let entries = Mutex<[String: CatalogTitle]>([:])

    public init() {}

    public func cached(kind: CatalogKind, id: String, revision: Int) -> CatalogTitle? {
        entries.withLock { $0[Self.key(kind, id, revision)] }
    }

    public func put(_ title: CatalogTitle, revision: Int) {
        entries.withLock { entries in
            if entries.count >= 600 { entries.removeAll(keepingCapacity: true) }
            entries[Self.key(title.kind, title.id, revision)] = title
        }
    }

    private static func key(_ kind: CatalogKind, _ id: String, _ revision: Int) -> String {
        "\(kind.rawValue):\(id)-\(revision)"
    }
}
