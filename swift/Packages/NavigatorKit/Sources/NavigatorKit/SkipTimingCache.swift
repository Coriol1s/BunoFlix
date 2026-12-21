import Foundation

/// The online skip timing answers last read, on disk, shared by the
/// providers. It keeps each provider's response body, not the segments, so
/// a hit is parsed again and checked against the exact runtime of the file
/// that plays. Answers with segments are kept 30 days and empty answers 3
/// days. Failures are never saved. One small JSON file in Caches, like
/// `StartupCache`.
public actor SkipTimingCache {
    /// Provider, ID, season, episode and runtime rounded to 10 seconds.
    public struct Key: Hashable, Codable, Sendable {
        public let source: SkipSegment.Source
        /// The ID the request used, such as "tvdb:81189" or "tt0903747".
        public let id: String
        public let season: Int?
        public let episode: Int?
        /// The runtime in seconds, rounded to the nearest 10.
        public let runtime: Int

        public init(source: SkipSegment.Source, id: String, season: Int?, episode: Int?, durationSeconds: Double) {
            self.source = source
            self.id = id
            self.season = season
            self.episode = episode
            runtime = Self.roundedRuntime(durationSeconds)
        }

        static func roundedRuntime(_ seconds: Double) -> Int {
            guard seconds.isFinite, seconds > 0 else { return 0 }
            return Int((seconds / 10).rounded()) * 10
        }
    }

    /// A saved answer. `body` is nil when the provider had nothing (404 or
    /// an empty body).
    public struct Entry: Codable, Equatable, Sendable {
        public let body: Data?
        public let hasSegments: Bool
        public let savedAt: Date
    }

    public static let shared = SkipTimingCache(directory: URL.cachesDirectory.appending(path: "Navigator/SkipTimings"))
    public static let hitLifetime: TimeInterval = 30 * 24 * 60 * 60
    public static let missLifetime: TimeInterval = 3 * 24 * 60 * 60
    /// TheIntroDB's terms allow only temporary client-side caching for
    /// performance, so its answers last one day, found or not.
    public static let theIntroDBLifetime: TimeInterval = 24 * 60 * 60

    /// How long an answer from this source stays valid.
    public static func lifetime(source: SkipSegment.Source, hasSegments: Bool) -> TimeInterval {
        if source == .theIntroDB { return theIntroDBLifetime }
        return hasSegments ? hitLifetime : missLifetime
    }

    static let maxEntries = 500
    static let maxBodyBytes = 16 * 1024
    static let maxFileBytes = 1_000_000

    private struct Record: Codable {
        let key: Key
        let entry: Entry
    }

    private let directory: URL
    private let now: @Sendable () -> Date
    /// The file's records, newest first, read on first use.
    private var records: [Record]?

    public init(directory: URL, now: @escaping @Sendable () -> Date = { .now }) {
        self.directory = directory
        self.now = now
    }

    private var file: URL { directory.appending(path: "timings.json") }

    /// The saved answer for this key, or nil when there is none or it expired.
    public func entry(for key: Key) -> Entry? {
        let time = now()
        return load().first { $0.key == key && Self.valid($0, now: time) }?.entry
    }

    /// Saves an answer. A body over 16 KB is not saved. Keeps the newest
    /// 500 answers.
    public func save(_ body: Data?, for key: Key, hasSegments: Bool) throws {
        if let body, body.count > Self.maxBodyBytes { return }
        let time = now()
        var saved = load().filter { $0.key != key && Self.valid($0, now: time) }
        saved.insert(Record(key: key, entry: Entry(body: body, hasSegments: hasSegments, savedAt: time)), at: 0)
        saved = Array(saved.prefix(Self.maxEntries))
        let encoder = JSONEncoder()
        var data = try encoder.encode(saved)
        while data.count > Self.maxFileBytes, !saved.isEmpty {
            saved.removeLast(max(1, saved.count / 8))
            data = try encoder.encode(saved)
        }
        records = saved
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }

    public func removeAll() throws {
        records = []
        if FileManager.default.fileExists(atPath: file.path()) { try FileManager.default.removeItem(at: file) }
    }

    private static func valid(_ record: Record, now: Date) -> Bool {
        let entry = record.entry
        let lifetime = lifetime(source: record.key.source, hasSegments: entry.hasSegments)
        return entry.savedAt > now.addingTimeInterval(-lifetime) && entry.savedAt <= now.addingTimeInterval(60)
    }

    private func load() -> [Record] {
        if let records { return records }
        var loaded: [Record] = []
        if let attributes = try? FileManager.default.attributesOfItem(atPath: file.path()),
           let size = attributes[.size] as? NSNumber, size.intValue <= Self.maxFileBytes,
           let data = try? Data(contentsOf: file), let decoded = try? JSONDecoder().decode([Record].self, from: data) {
            loaded = decoded
        }
        records = loaded
        return loaded
    }
}
