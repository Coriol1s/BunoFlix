import Foundation

// TheIntroDB, SkipDB and IntroDB supply online skip timings. Each client
// builds one request, reads the disk cache first and returns segments that
// are checked against the query's runtime, with `trust` set. The merge rules
// live in `SkipSegmentPlan`. Plan: apple/docs/skip-and-next-episode.md,
// section 2. The parsing rules follow the desktop `normalizeSkipSegments`
// in lib/media/skip-segments.ts and its tests.

/// Builds skip timing lookups for the enabled online providers.
public enum SkipTimingProviders {
    /// The longest time one request may take, in seconds.
    public static let requestTimeout: TimeInterval = 5

    /// The session for provider requests: no cookies, no shared cache.
    public static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = requestTimeout
        return URLSession(configuration: configuration)
    }()

    /// The lookups for the enabled sources, in the order TheIntroDB, SkipDB,
    /// IntroDB. `.jellyfin` is not an online source and is ignored.
    public static func lookups(enabled: Set<SkipSegment.Source>, session: URLSession = SkipTimingProviders.session,
                               cache: SkipTimingCache? = .shared,
                               rateLimiter: SkipTimingRateLimiter = .shared) -> [any SkipTimingLookup] {
        let http = SkipTimingHTTP(session: session, rateLimiter: rateLimiter)
        var lookups: [any SkipTimingLookup] = []
        if enabled.contains(.theIntroDB) { lookups.append(TheIntroDBClient(http: http, cache: cache)) }
        if enabled.contains(.skipDB) { lookups.append(SkipDBClient(http: http, cache: cache)) }
        if enabled.contains(.introDB) { lookups.append(IntroDBClient(http: http, cache: cache)) }
        return lookups
    }

    /// "Navigator/<version>", with no device or account details.
    static let userAgent: String = {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        guard let version, version.range(of: #"\A[0-9]+(\.[0-9]+){0,3}\z"#, options: .regularExpression) != nil else {
            return "Navigator"
        }
        return "Navigator/\(version)"
    }()
}

/// Why an online lookup gave no answer. The caller treats every case as
/// "no timings from this provider".
public enum SkipTimingError: Error, Equatable, Sendable {
    /// The request took longer than `SkipTimingProviders.requestTimeout`.
    case timedOut
    /// The provider asked Navigator to wait until this time.
    case rateLimited(until: Date)
    case httpStatus(Int)
    case unavailable
    case invalidResponse
    /// The response is for another title or episode.
    case mismatchedResponse
}

// MARK: - TheIntroDB

/// TheIntroDB: `api.theintrodb.org/v4/media`. Returns a release group with
/// its runtime, so a group more than 15 s from the file is unverified.
public struct TheIntroDBClient: SkipTimingLookup {
    public var source: SkipSegment.Source { .theIntroDB }
    private static let endpoint = URL(string: "https://api.theintrodb.org/v4/media")!
    let http: SkipTimingHTTP
    let cache: SkipTimingCache?

    public init(session: URLSession = SkipTimingProviders.session, cache: SkipTimingCache? = .shared,
                rateLimiter: SkipTimingRateLimiter = .shared) {
        self.init(http: SkipTimingHTTP(session: session, rateLimiter: rateLimiter), cache: cache)
    }

    init(http: SkipTimingHTTP, cache: SkipTimingCache?) {
        self.http = http
        self.cache = cache
    }

    public func segments(for query: SkipTimingQuery) async throws -> [SkipSegment] {
        guard let request = Self.request(for: query) else { return [] }
        return try await SkipTimingFetch.segments(source: source, request: request, query: query, http: http,
                                                  cache: cache, parse: Self.parse)
    }

    /// The request URL and the cache ID, or nil when the query has no usable ID.
    static func request(for query: SkipTimingQuery) -> SkipTimingRequest? {
        guard query.hasValidRuntime, query.hasValidNumbers(minimumSeason: 0) else { return nil }
        let tvdb = query.tvdbID.flatMap { $0 > 0 ? $0 : nil }
        let tmdb = query.tmdbID.flatMap { $0 > 0 ? $0 : nil }
        let imdb = query.imdbID.flatMap { $0.isIMDbID ? $0 : nil }
        // Shows are keyed by TVDB first, movies by TMDB first.
        let ids: [(String, String)?] = query.kind == .episode
            ? [tvdb.map { ("tvdb_id", String($0)) }, tmdb.map { ("tmdb_id", String($0)) }, imdb.map { ("imdb_id", $0) }]
            : [tmdb.map { ("tmdb_id", String($0)) }, imdb.map { ("imdb_id", $0) }, tvdb.map { ("tvdb_id", String($0)) }]
        guard let (name, value) = ids.compactMap(\.self).first else { return nil }
        var items = [URLQueryItem(name: name, value: value)]
        if query.kind == .episode, let season = query.season, let episode = query.episode {
            items.append(URLQueryItem(name: "season", value: String(season)))
            items.append(URLQueryItem(name: "episode", value: String(episode)))
            if let id = query.tvdbEpisodeID, id > 0 {
                items.append(URLQueryItem(name: "tvdb_episode_id", value: String(id)))
            }
        }
        items += [
            URLQueryItem(name: "duration_ms", value: String(Int((query.durationSeconds * 1000).rounded()))),
            URLQueryItem(name: "details", value: "true"),
            URLQueryItem(name: "merge_unknown", value: "false"),
        ]
        return SkipTimingRequest(url: endpoint, items: items, cacheID: "\(name.dropLast(3)):\(value)")
    }

    static func parse(_ body: ProviderJSON, query: SkipTimingQuery) throws -> [SkipSegment] {
        guard body.object != nil else { return [] }
        let duration = query.durationSeconds
        // TheIntroDB can fall back to a popular release whose runtime is far off.
        var groupTrust = SkipSegment.Trust.verified
        var groupMatchesExactly = false
        if let group = body["group_duration_ms"]?.number, group.isFinite, group > 0 {
            let offset = abs(group - duration * 1000)
            if offset > 15_000 { groupTrust = .unverified } else if offset <= 2000 { groupMatchesExactly = true }
        }
        var result: [SkipSegment] = []
        for (key, kind) in [("intro", SkipSegment.Kind.intro), ("recap", .recap), ("credits", .credits), ("preview", .preview)] {
            for row in SkipTimingParse.rows(body[key]) {
                let confidence = SkipTimingParse.confidence(row)
                guard confidence != .invalid,
                      let (start, end) = SkipTimingParse.range(row, duration: duration) else { continue }
                var trust = groupTrust
                // An exact runtime alone does not make weak consensus safe to auto-skip.
                if groupMatchesExactly, (confidence.number ?? 1) >= 0.8 { trust = .exact }
                result.append(SkipSegment(kind: kind, start: start, end: end, source: .theIntroDB, trust: trust,
                                          confidence: confidence.number))
            }
        }
        return SkipTimingParse.sorted(result)
    }
}

// MARK: - SkipDB

/// SkipDB: `api.skipdb.tv/api/segments`. Each segment says how its
/// reference release matches the file's runtime. Asks for the original
/// boundaries (`adjust=none`), never a shifted guess.
public struct SkipDBClient: SkipTimingLookup {
    public var source: SkipSegment.Source { .skipDB }
    private static let endpoint = URL(string: "https://api.skipdb.tv/api/segments")!
    let http: SkipTimingHTTP
    let cache: SkipTimingCache?

    public init(session: URLSession = SkipTimingProviders.session, cache: SkipTimingCache? = .shared,
                rateLimiter: SkipTimingRateLimiter = .shared) {
        self.init(http: SkipTimingHTTP(session: session, rateLimiter: rateLimiter), cache: cache)
    }

    init(http: SkipTimingHTTP, cache: SkipTimingCache?) {
        self.http = http
        self.cache = cache
    }

    public func segments(for query: SkipTimingQuery) async throws -> [SkipSegment] {
        guard let request = Self.request(for: query) else { return [] }
        return try await SkipTimingFetch.segments(source: source, request: request, query: query, http: http,
                                                  cache: cache, parse: Self.parse)
    }

    static func request(for query: SkipTimingQuery) -> SkipTimingRequest? {
        guard query.hasValidRuntime, query.hasValidNumbers(minimumSeason: 0),
              let imdb = query.imdbID, imdb.isIMDbID else { return nil }
        var items = [URLQueryItem(name: "imdb_id", value: imdb)]
        if query.kind == .episode, let season = query.season, let episode = query.episode {
            items.append(URLQueryItem(name: "season", value: String(season)))
            items.append(URLQueryItem(name: "episode", value: String(episode)))
        }
        items.append(URLQueryItem(name: "duration", value: SkipTimingParse.seconds(query.durationSeconds)))
        items.append(URLQueryItem(name: "adjust", value: "none"))
        return SkipTimingRequest(url: endpoint, items: items, cacheID: imdb)
    }

    private static let kinds: [(String, SkipSegment.Kind)] = [("intro", .intro), ("recap", .recap), ("outro", .credits),
                                                              ("preview", .preview)]

    static func parse(_ body: ProviderJSON, query: SkipTimingQuery) throws -> [SkipSegment] {
        // No segment rows (all null, or a season estimate only) is no answer.
        guard let segments = body["segments"],
              kinds.contains(where: { !SkipTimingParse.rows(segments[$0.0]).isEmpty }) else { return [] }
        // A response for another title or episode is never used.
        guard body["imdb_id"]?.string == query.imdbID else { throw SkipTimingError.mismatchedResponse }
        if query.kind == .episode {
            guard body["season"]?.integer == query.season, body["episode"]?.integer == query.episode else {
                throw SkipTimingError.mismatchedResponse
            }
        }
        let duration = query.durationSeconds
        var result: [SkipSegment] = []
        for (key, kind) in kinds {
            for row in SkipTimingParse.rows(segments[key]) {
                guard let trust = matchTrust(row), let confidence = row["confidence"]?.number,
                      let (start, end) = SkipTimingParse.range(row, duration: duration) else { continue }
                result.append(SkipSegment(kind: kind, start: start, end: end, source: .skipDB, trust: trust,
                                          confidence: confidence))
            }
        }
        return SkipTimingParse.sorted(result)
    }

    /// The desktop match rules. Nil drops the segment.
    static func matchTrust(_ row: ProviderJSON) -> SkipSegment.Trust? {
        guard let confidence = row["confidence"]?.number, confidence.isFinite, confidence >= 0.5, confidence <= 1,
              let offset = row["offset_ms"]?.number, offset.isFinite else { return nil }
        let adjusted = row["adjusted"]?.boolean
        switch row["match"]?.string {
        case "exact", "shifted":
            let exact = row["match"]?.string == "exact"
            // With adjust=none SkipDB labels an unshifted nearby release
            // "exact" even when its offset is more than 2 seconds.
            if adjusted == true || abs(offset) > 15_000 || (exact && abs(offset) > 2000 && adjusted != false) { return nil }
            if confidence < 0.8 { return .unverified }
            return exact && abs(offset) <= 2000 ? .exact : .verified
        case "out-of-range", "agnostic":
            // Only the original boundaries; never a shift from the runtime difference.
            if adjusted == true || (row["match"]?.string == "agnostic" && offset != 0) { return nil }
            return .unverified
        default:
            return nil
        }
    }
}

// MARK: - IntroDB

/// IntroDB: `api.introdb.app/segments`. It has no runtime check, so its
/// timings are `.verified` at best.
public struct IntroDBClient: SkipTimingLookup {
    public var source: SkipSegment.Source { .introDB }
    private static let endpoint = URL(string: "https://api.introdb.app/segments")!
    let http: SkipTimingHTTP
    let cache: SkipTimingCache?

    public init(session: URLSession = SkipTimingProviders.session, cache: SkipTimingCache? = .shared,
                rateLimiter: SkipTimingRateLimiter = .shared) {
        self.init(http: SkipTimingHTTP(session: session, rateLimiter: rateLimiter), cache: cache)
    }

    init(http: SkipTimingHTTP, cache: SkipTimingCache?) {
        self.http = http
        self.cache = cache
    }

    public func segments(for query: SkipTimingQuery) async throws -> [SkipSegment] {
        guard let request = Self.request(for: query) else { return [] }
        return try await SkipTimingFetch.segments(source: source, request: request, query: query, http: http,
                                                  cache: cache, parse: Self.parse)
    }

    static func request(for query: SkipTimingQuery) -> SkipTimingRequest? {
        guard query.hasValidRuntime, let imdb = query.imdbID,
              imdb.range(of: #"\Att[0-9]{7,8}\z"#, options: .regularExpression) != nil else { return nil }
        var items = [URLQueryItem(name: "imdb_id", value: imdb)]
        switch query.kind {
        case .movie:
            items.append(URLQueryItem(name: "is_movie", value: "true"))
        case .episode:
            guard let season = query.season, season >= 1, let episode = query.episode, episode >= 1 else { return nil }
            items.append(URLQueryItem(name: "season", value: String(season)))
            items.append(URLQueryItem(name: "episode", value: String(episode)))
        }
        return SkipTimingRequest(url: endpoint, items: items, cacheID: imdb)
    }

    static func parse(_ body: ProviderJSON, query: SkipTimingQuery) throws -> [SkipSegment] {
        guard body.object != nil else { return [] }
        let duration = query.durationSeconds
        var result: [SkipSegment] = []
        // `post_credits` is left out for now.
        for (key, kind) in [("intro", SkipSegment.Kind.intro), ("recap", .recap), ("outro", .credits)] {
            for row in SkipTimingParse.rows(body[key]) {
                let confidence = SkipTimingParse.confidence(row)
                guard confidence != .invalid,
                      let (start, end) = SkipTimingParse.range(row, duration: duration) else { continue }
                result.append(SkipSegment(kind: kind, start: start, end: end, source: .introDB, trust: .verified,
                                          confidence: confidence.number))
            }
        }
        return SkipTimingParse.sorted(result)
    }
}

// MARK: - Shared request and parsing

/// One provider request: the URL with its query and the ID part of its
/// cache key.
struct SkipTimingRequest: Sendable {
    let url: URL
    let cacheID: String

    init(url: URL, items: [URLQueryItem], cacheID: String) {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.queryItems = items
        self.url = components.url!
        self.cacheID = cacheID
    }
}

enum SkipTimingFetch {
    /// Reads the cache, then the network. A 404 or an empty body is a
    /// miss. Failures throw and are not cached.
    static func segments(source: SkipSegment.Source, request: SkipTimingRequest, query: SkipTimingQuery,
                         http: SkipTimingHTTP, cache: SkipTimingCache?,
                         parse: (ProviderJSON, SkipTimingQuery) throws -> [SkipSegment]) async throws -> [SkipSegment] {
        let key = SkipTimingCache.Key(source: source, id: request.cacheID, season: query.season,
                                      episode: query.episode, durationSeconds: query.durationSeconds)
        if let cache, let cached = await cache.entry(for: key) {
            guard let body = cached.body else { return [] }
            // A saved body that no longer parses is ignored, not trusted.
            if let json = try? ProviderJSON.decode(body), let segments = try? parse(json, query) { return segments }
        }
        let body = try await http.body(for: request.url, source: source)
        try Task.checkCancellation()
        guard let body else {
            try? await cache?.save(nil, for: key, hasSegments: false)
            return []
        }
        guard let json = try? ProviderJSON.decode(body) else { throw SkipTimingError.invalidResponse }
        let segments = try parse(json, query)
        try? await cache?.save(body, for: key, hasSegments: !segments.isEmpty)
        return segments
    }
}

enum SkipTimingParse {
    /// A provider field as a list: an array of objects, one object, or none.
    static func rows(_ value: ProviderJSON?) -> [ProviderJSON] {
        guard let value else { return [] }
        if value.array != nil { return value.rows }
        return value.object != nil ? [value] : []
    }

    /// A row's confidence, when it has one.
    enum Confidence: Equatable {
        case none
        case value(Double)
        /// Present but not in 0 < c <= 1. A zero is an empty average.
        case invalid

        var number: Double? { if case .value(let value) = self { value } else { nil } }
    }

    static func confidence(_ row: ProviderJSON) -> Confidence {
        guard let field = row["confidence"], !field.isNull else { return .none }
        guard let value = field.number, value.isFinite, value > 0, value <= 1 else { return .invalid }
        return .value(value)
    }

    /// The range in seconds. A null start is 0 and a null end is the
    /// runtime. Missing fields, null on both sides, or a range outside
    /// the runtime drop the row. Times are never shifted.
    static func range(_ row: ProviderJSON, duration: Double) -> (Double, Double)? {
        guard let start = edge(row, "start"), let end = edge(row, "end") else { return nil }
        if start == nil, end == nil { return nil }
        let from = start.map { $0 / 1000 } ?? 0
        let to = end.map { $0 / 1000 } ?? duration
        guard from >= 0, to <= duration + 1, to > from else { return nil }
        return (from, to)
    }

    /// One edge in milliseconds: nil when missing or invalid, `.some(nil)`
    /// when null. Falls back to `<edge>_sec`, which IntroDB also sends.
    private static func edge(_ row: ProviderJSON, _ name: String) -> Double?? {
        if let field = row["\(name)_ms"] {
            if field.isNull { return .some(nil) }
            guard let value = field.number, value.isFinite else { return nil }
            return .some(value)
        }
        if let field = row["\(name)_sec"] {
            if field.isNull { return .some(nil) }
            guard let value = field.number, value.isFinite else { return nil }
            return .some(value * 1000)
        }
        return nil
    }

    static func sorted(_ segments: [SkipSegment]) -> [SkipSegment] {
        segments.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    }

    /// Seconds as short decimal text: 1342.1, not 1342.0999999.
    static func seconds(_ value: Double) -> String {
        let rounded = (value * 1000).rounded() / 1000
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }
}

extension SkipTimingQuery {
    var hasValidRuntime: Bool { durationSeconds.isFinite && durationSeconds > 0 }

    /// An episode needs its season and episode numbers. Season 0 holds specials.
    func hasValidNumbers(minimumSeason: Int) -> Bool {
        guard kind == .episode else { return true }
        guard let season, season >= minimumSeason, let episode, episode >= 1 else { return false }
        return true
    }
}

// MARK: - HTTP

/// GET with a 5 s cap, a plain User-Agent and the rate limit back-off.
struct SkipTimingHTTP: Sendable {
    let session: URLSession
    let rateLimiter: SkipTimingRateLimiter
    var timeout: TimeInterval = SkipTimingProviders.requestTimeout

    /// The body of a successful response, or nil for a 404 or an empty body.
    func body(for url: URL, source: SkipSegment.Source, now: Date = .now) async throws -> Data? {
        if let until = await rateLimiter.blockedUntil(source, now: now) { throw SkipTimingError.rateLimited(until: until) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(SkipTimingProviders.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        let (data, response) = try await limited(request)
        switch response.statusCode {
        case 200..<300:
            return data.contains(where: { !Self.whitespace.contains($0) }) ? data : nil
        case 404:
            return nil
        case 429:
            let until = SkipTimingRateLimiter.resetDate(for: response, now: .now)
            await rateLimiter.limit(source, until: until)
            throw SkipTimingError.rateLimited(until: until)
        default:
            throw SkipTimingError.httpStatus(response.statusCode)
        }
    }

    private static let whitespace: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D]

    /// Races the request against the timeout. Cancelling the calling task
    /// cancels the request.
    private func limited(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let session = session
        let timeout = timeout
        return try await withThrowingTaskGroup(of: (Data, HTTPURLResponse).self) { group in
            group.addTask {
                let data: Data
                let response: URLResponse
                do {
                    (data, response) = try await session.data(for: request)
                } catch {
                    try Task.checkCancellation()
                    if (error as? URLError)?.code == .timedOut { throw SkipTimingError.timedOut }
                    throw SkipTimingError.unavailable
                }
                guard let response = response as? HTTPURLResponse else { throw SkipTimingError.invalidResponse }
                return (data, response)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw SkipTimingError.timedOut
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw SkipTimingError.unavailable }
            return result
        }
    }
}

/// Remembers, in memory, which providers asked Navigator to wait after a
/// 429 response, and until when.
public actor SkipTimingRateLimiter {
    public static let shared = SkipTimingRateLimiter()
    /// The wait when a 429 response gives no reset time.
    static let defaultWait: TimeInterval = 60
    /// The longest wait Navigator honors, so a bad header cannot turn a
    /// provider off for good.
    static let maximumWait: TimeInterval = 60 * 60

    private var limits: [SkipSegment.Source: Date] = [:]

    public init() {}

    public func blockedUntil(_ source: SkipSegment.Source, now: Date = .now) -> Date? {
        guard let until = limits[source] else { return nil }
        if until > now { return until }
        limits[source] = nil
        return nil
    }

    public func limit(_ source: SkipSegment.Source, until: Date) {
        limits[source] = max(limits[source] ?? until, until)
    }

    /// The end of the wait from `X-RateLimit-Reset` or `Retry-After`.
    /// TheIntroDB sends seconds until the reset (for example 10). An
    /// epoch time in seconds or milliseconds is accepted too.
    static func resetDate(for response: HTTPURLResponse, now: Date) -> Date {
        let header = response.value(forHTTPHeaderField: "X-RateLimit-Reset")
            ?? response.value(forHTTPHeaderField: "Retry-After")
        var wait = defaultWait
        if let text = header?.trimmingCharacters(in: .whitespaces), let value = Double(text), value.isFinite, value >= 0 {
            if value > 1_000_000_000_000 {
                wait = value / 1000 - now.timeIntervalSince1970
            } else if value > 1_000_000_000 {
                wait = value - now.timeIntervalSince1970
            } else {
                wait = value
            }
        }
        return now.addingTimeInterval(min(max(wait, 1), maximumWait))
    }
}
