import CryptoKit
import Foundation

/// A library title page as it last loaded: the details, a show's seasons,
/// the episodes of the seasons it showed and the resume episode. The page
/// draws it at once and then refreshes it from the server.
public struct LibraryTitleSnapshot: Hashable, Codable, Sendable {
    public var details: TitleDetails
    public var seasons: [SeriesSeason]
    public var episodesBySeason: [Int: [SeriesEpisode]]
    public var resume: SeriesEpisode?

    public init(details: TitleDetails, seasons: [SeriesSeason] = [], episodesBySeason: [Int: [SeriesEpisode]] = [:],
                resume: SeriesEpisode? = nil) {
        self.details = details
        self.seasons = seasons
        self.episodesBySeason = episodesBySeason
        self.resume = resume
    }
}

public actor StartupCache {
    public struct Scope: Hashable, Codable, Sendable {
        public let server: URL?
        public let userID: String?

        public static let publicDiscovery = Scope(server: nil, userID: nil)

        /// Nuvio mode's Home, one per Nuvio profile.
        public static func nuvio(_ profile: String) -> Scope { Scope(server: URL(string: "nuvio://home"), userID: profile) }

        public init(session: StoredSession) {
            var server = URLComponents(url: session.server, resolvingAgainstBaseURL: false)
            server?.user = nil
            server?.password = nil
            server?.query = nil
            server?.fragment = nil
            self.init(server: server?.url, userID: session.userID)
        }

        private init(server: URL?, userID: String?) {
            self.server = server
            self.userID = userID
        }
    }

    public static let shared = StartupCache(directory: URL.cachesDirectory.appending(path: "Navigator/Startup"))
    public static let maxAge: TimeInterval = 7 * 24 * 60 * 60

    private enum CacheError: Error { case entryTooLarge }

    private let directory: URL
    private static let maxFileBytes = 1_600_000
    // titles get a larger file: they are the shared metadata every screen reads.
    static let maxTitlesFileBytes = 4_000_000
    static let maxTitles = 128
    /// The decoded titles file by revision, so a lookup does not read and
    /// decode the file again. Writes replace it.
    private var titleMemo: [Int: [TitleRecord]] = [:]
    private static let maxTitleBytes = 96 * 1024
    private static let maxLibraryTitleBytes = 192 * 1024

    public init(directory: URL) { self.directory = directory }

    public func home(scope: Scope, titleRevision: Int = 0, now: Date = .now) -> LibraryHomeContent? {
        homeRecord(scope: scope, titleRevision: titleRevision, now: now)?.content
    }

    public func saveHome(_ content: LibraryHomeContent, scope: Scope, titleRevision: Int = 0, now: Date = .now) throws {
        let previous = homeRecord(scope: scope, titleRevision: titleRevision, now: now)
        try saveHomeRecord(.init(scope: scope, revision: titleRevision, updatedAt: now, content: content,
                                 hiddenEpisodeIDs: previous?.hiddenEpisodeIDs ?? []))
    }

    func homeRecord(scope: Scope, titleRevision: Int, now: Date = .now) -> HomeRecord? {
        guard let value: HomeRecord = read(file("home", scope: scope, revision: titleRevision)), value.scope == scope,
              value.revision == titleRevision, Self.valid(value.updatedAt, now: now) else { return nil }
        return value
    }

    func saveHomeRecord(_ record: HomeRecord) throws {
        let url = file("home", scope: record.scope, revision: record.revision)
        do {
            try write(record, to: url)
        } catch CacheError.entryTooLarge {
            var compact = record.content
            compact.index = nil
            try write(HomeRecord(scope: record.scope, revision: record.revision, updatedAt: record.updatedAt,
                                 content: compact, hiddenEpisodeIDs: record.hiddenEpisodeIDs), to: url)
        }
    }

    public func title(imdbID: String, kind: CatalogKind, titleRevision: Int = 0, now: Date = .now) -> CatalogTitle? {
        titles(revision: titleRevision, now: now).first { $0.title.id == imdbID && $0.title.kind == kind }?.title
    }

    public func saveTitle(_ title: CatalogTitle, titleRevision: Int = 0, now: Date = .now) throws {
        guard title.id.isIMDbID else { return }
        var records = titles(revision: titleRevision, now: now)
        let existing = records.first { $0.title.id == title.id && $0.title.kind == title.kind }
        records.removeAll { $0.title.id == title.id && $0.title.kind == title.kind }
        var merged = CatalogTitle.merge(existing?.title, title) ?? title
        if try JSONEncoder().encode(merged).count > Self.maxTitleBytes {
            merged.episodes = nil
            merged.seasons = nil
            merged.people = nil
            merged.castNames = nil
        }
        guard try JSONEncoder().encode(merged).count <= Self.maxTitleBytes else { return }
        records.insert(.init(updatedAt: now, title: merged), at: 0)
        records = Array(records.prefix(Self.maxTitles))
        let encoder = JSONEncoder()
        while try encoder.encode(records).count > Self.maxTitlesFileBytes { records.removeLast() }
        try write(records, to: file("titles", scope: .publicDiscovery, revision: titleRevision), limit: Self.maxTitlesFileBytes)
        titleMemo[titleRevision] = records
    }

    /// The library title page last saved for this account and metadata
    /// revision, by its Jellyfin item ID.
    public func libraryTitle(id: String, scope: Scope, titleRevision: Int = 0, now: Date = .now) -> LibraryTitleSnapshot? {
        libraryTitles(scope: scope, revision: titleRevision, now: now).first { $0.id == id }?.snapshot
    }

    /// Saves a library title page. Keeps the 32 most recent titles. A page
    /// too large to keep whole drops its episodes first.
    public func saveLibraryTitle(_ snapshot: LibraryTitleSnapshot, id: String, scope: Scope, titleRevision: Int = 0,
                                 now: Date = .now) throws {
        let encoder = JSONEncoder()
        var saved = snapshot
        if try encoder.encode(saved).count > Self.maxLibraryTitleBytes { saved.episodesBySeason = [:] }
        guard try encoder.encode(saved).count <= Self.maxLibraryTitleBytes else { return }
        var records = libraryTitles(scope: scope, revision: titleRevision, now: now)
        records.removeAll { $0.id == id }
        records.insert(.init(id: id, updatedAt: now, snapshot: saved), at: 0)
        records = Array(records.prefix(32))
        while try encoder.encode(records).count > Self.maxFileBytes { records.removeLast() }
        try write(records, to: file("library-titles", scope: scope, revision: titleRevision))
    }

    public func clearHome(scope: Scope) throws {
        let prefix = "home-\(try key(for: scope))-"
        guard FileManager.default.fileExists(atPath: directory.path()) else { return }
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where file.lastPathComponent.hasPrefix(prefix) {
            try FileManager.default.removeItem(at: file)
        }
    }

    struct HomeRecord: Codable {
        let scope: Scope
        let revision: Int
        let updatedAt: Date
        let content: LibraryHomeContent
        let hiddenEpisodeIDs: [String]
        /// Whether the discovery rows hold only library titles. Records saved
        /// before this setting existed have none and were library only.
        var libraryOnly: Bool?
    }

    private struct TitleRecord: Codable {
        let updatedAt: Date
        let title: CatalogTitle
    }

    private struct LibraryTitleRecord: Codable {
        let id: String
        let updatedAt: Date
        let snapshot: LibraryTitleSnapshot
    }

    private func libraryTitles(scope: Scope, revision: Int, now: Date) -> [LibraryTitleRecord] {
        let records: [LibraryTitleRecord]? = read(file("library-titles", scope: scope, revision: revision))
        return (records ?? []).filter { Self.valid($0.updatedAt, now: now) }
    }

    private func titles(revision: Int, now: Date) -> [TitleRecord] {
        let records: [TitleRecord]
        if let memo = titleMemo[revision] {
            records = memo
        } else {
            records = read(file("titles", scope: .publicDiscovery, revision: revision), limit: Self.maxTitlesFileBytes) ?? []
            titleMemo[revision] = records
        }
        return records.filter { Self.valid($0.updatedAt, now: now) && $0.title.id.isIMDbID }
    }

    private static func valid(_ saved: Date, now: Date) -> Bool {
        saved > now.addingTimeInterval(-maxAge) && saved <= now.addingTimeInterval(60)
    }

    private func key(for scope: Scope) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return SHA256.hash(data: try encoder.encode(scope)).map { String(format: "%02x", $0) }.joined()
    }

    private func file(_ name: String, scope: Scope, revision: Int) -> URL? {
        guard let hash = try? key(for: scope) else { return nil }
        return directory.appending(path: "\(name)-\(hash)-\(revision).json")
    }

    private func read<Value: Decodable>(_ url: URL?, limit: Int = StartupCache.maxFileBytes) -> Value? {
        guard let url, let attributes = try? FileManager.default.attributesOfItem(atPath: url.path()),
              let length = attributes[.size] as? NSNumber, length.intValue <= limit,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    private func write<Value: Encodable>(_ value: Value, to url: URL?, limit: Int = StartupCache.maxFileBytes) throws {
        guard let url else { throw CocoaError(.fileWriteInvalidFileName) }
        let data = try JSONEncoder().encode(value)
        guard data.count <= limit else { throw CacheError.entryTooLarge }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
