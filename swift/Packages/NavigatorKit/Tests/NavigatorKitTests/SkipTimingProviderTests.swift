import Foundation
@testable import NavigatorKit
import Testing

/// Provider responses. The Breaking Bad S1E1 bodies are live responses from
/// 2026-12-10 (runtime asked: 3486 s). The Modern Family bodies are the
/// desktop fixtures in scripts/fixtures.
enum SkipFixtures {
    static let theIntroDBBreakingBad = #"{"tvdb_id":81189,"type":"tv","season":1,"episode":1,"group_duration_ms":3500000,"intro":[{"start_ms":228664,"end_ms":246511,"confidence":0.8499999909132792,"submission_count":16}],"credits":[{"start_ms":3433024,"end_ms":null,"confidence":0.8499999963055499,"submission_count":20}]}"#
    static let skipDBBreakingBad = #"{"imdb_id":"tt0903747","season":1,"episode":1,"segments":{"intro":{"start_ms":229500,"end_ms":246500,"adjusted":false,"offset_ms":-14000,"match":"exact","confidence":0.9},"recap":null,"outro":{"start_ms":3434000,"end_ms":3500000,"adjusted":false,"offset_ms":-14000,"match":"exact","confidence":0.9},"preview":null},"intro_length_estimate_ms":17000}"#
    static let introDBBreakingBad = #"{"imdb_id":"tt0903747","media_type":"tv","is_movie":false,"season":1,"episode":1,"intro":null,"recap":null,"outro":{"start_sec":3431,"end_sec":3500,"start_ms":3431000,"end_ms":3500000,"confidence":1,"submission_count":1,"updated_at":"2026-04-14T12:21:01.935Z"},"post_credits":null,"no_intro":true,"no_recap":true,"no_outro":false}"#

    static let theIntroDBModernFamily = #"{"tvdb_id":95011,"type":"tv","season":8,"episode":16,"group_duration_ms":1301049,"credits":[{"start_ms":641366,"end_ms":null,"confidence":0,"submission_count":2}]}"#
    static let introDBModernFamily = #"{"imdb_id":"tt1442437","media_type":"tv","is_movie":false,"season":8,"episode":16,"intro":null,"recap":null,"outro":null,"post_credits":null,"no_intro":false,"no_recap":false,"no_outro":false}"#
    static let skipDBExactIntro = #"{"start_ms":65700,"end_ms":78000,"adjusted":false,"offset_ms":0,"match":"exact","confidence":0.9}"#
    static let skipDBModernFamilyExact = #"{"imdb_id":"tt1442437","season":8,"episode":16,"segments":{"intro":\#(skipDBExactIntro),"recap":null,"outro":{"start_ms":1263000,"end_ms":1342100,"adjusted":false,"offset_ms":0,"match":"exact","confidence":0.9},"preview":null},"intro_length_estimate_ms":12500}"#
    static let skipDBModernFamilyOtherRelease = #"{"imdb_id":"tt1442437","season":8,"episode":16,"segments":{"intro":{"start_ms":65700,"end_ms":78000,"adjusted":false,"offset_ms":-52100,"match":"out-of-range","confidence":0.6},"recap":null,"outro":{"start_ms":1263000,"end_ms":1342100,"adjusted":false,"offset_ms":-52100,"match":"out-of-range","confidence":0.6},"preview":null},"intro_length_estimate_ms":12500}"#
    static let skipDBModernFamilyS5E11 = #"{"imdb_id":"tt1442437","season":5,"episode":11,"segments":{"intro":{"start_ms":72700,"end_ms":85300,"adjusted":false,"offset_ms":0,"match":"exact","confidence":0.9},"recap":null,"outro":{"start_ms":1240300,"end_ms":1309500,"adjusted":false,"offset_ms":0,"match":"exact","confidence":0.9},"preview":null},"intro_length_estimate_ms":12500}"#

    static let breakingBad = SkipTimingQuery(kind: .episode, imdbID: "tt0903747", tmdbID: 1396, tvdbID: 81189,
                                             season: 1, episode: 1, durationSeconds: 3486)
    static let modernFamily = SkipTimingQuery(kind: .episode, imdbID: "tt1442437", tmdbID: 1421, tvdbID: 95011,
                                              season: 8, episode: 16, durationSeconds: 1342.1)

    static func json(_ text: String) throws -> ProviderJSON { try ProviderJSON.decode(Data(text.utf8)) }

    /// A SkipDB response with one intro row, changed by `patch`.
    static func skipDBIntro(_ patch: [String: any Sendable], echo: (String, Int, Int) = ("tt1442437", 8, 16)) throws -> ProviderJSON {
        var intro = try JSONSerialization.jsonObject(with: Data(skipDBExactIntro.utf8)) as! [String: Any]
        intro.merge(patch) { $1 }
        let body: [String: Any] = ["imdb_id": echo.0, "season": echo.1, "episode": echo.2, "segments": ["intro": intro]]
        return try ProviderJSON.decode(JSONSerialization.data(withJSONObject: body))
    }
}

private func ranges(_ segments: [SkipSegment]) -> [[String]] {
    segments.map { [$0.kind.rawValue, "\($0.start)", "\($0.end)", $0.trust.rawValue] }
}

struct TheIntroDBParsingTests {
    @Test func liveBreakingBadResponseParses() throws {
        let body = try SkipFixtures.json(SkipFixtures.theIntroDBBreakingBad)
        let segments = try TheIntroDBClient.parse(body, query: SkipFixtures.breakingBad)
        // The group is 14 s longer than the file: within 15 s, so verified.
        #expect(ranges(segments) == [["intro", "228.664", "246.511", "verified"], ["credits", "3433.024", "3486.0", "verified"]])
        #expect(segments.allSatisfy { $0.source == .theIntroDB && ($0.confidence ?? 0) > 0.84 })
        var exactRuntime = SkipFixtures.breakingBad
        exactRuntime.durationSeconds = 3501
        #expect(try TheIntroDBClient.parse(body, query: exactRuntime).allSatisfy { $0.trust == .exact })
    }

    @Test func groupRuntimeMoreThan15SecondsOffIsUnverified() throws {
        let body = try SkipFixtures.json(#"{"group_duration_ms":4469000,"intro":[{"start_ms":0,"end_ms":31400,"confidence":0.3}]}"#)
        let query = SkipTimingQuery(kind: .episode, tvdbID: 1, season: 1, episode: 1, durationSeconds: 1400)
        #expect(ranges(try TheIntroDBClient.parse(body, query: query)) == [["intro", "0.0", "31.4", "unverified"]])
        var close = query
        close.durationSeconds = 4454
        #expect(try TheIntroDBClient.parse(body, query: close).first?.trust == .verified)
        // Exact runtime with weak consensus stays verified, so it never auto-skips.
        close.durationSeconds = 4469
        #expect(try TheIntroDBClient.parse(body, query: close).first?.trust == .verified)
    }

    @Test func zeroAndInvalidConfidenceAreDropped() throws {
        // Modern Family S08E16: credits from 10:41 with confidence 0 would skip half the story.
        let body = try SkipFixtures.json(SkipFixtures.theIntroDBModernFamily)
        #expect(try TheIntroDBClient.parse(body, query: SkipFixtures.modernFamily).isEmpty)
        let invalid = try SkipFixtures.json(#"{"intro":[{"start_ms":1000,"end_ms":2000,"confidence":1.2},{"start_ms":1000,"end_ms":2000,"confidence":"high"},{"start_ms":3000,"end_ms":4000,"confidence":null}]}"#)
        let segments = try TheIntroDBClient.parse(invalid, query: SkipFixtures.modernFamily)
        #expect(ranges(segments) == [["intro", "3.0", "4.0", "verified"]])
        #expect(segments.first?.confidence == nil)
    }

    @Test func nullEdgesMissingFieldsAndBounds() throws {
        let body = try SkipFixtures.json(#"""
        {"intro":[{"start_ms":null,"end_ms":30000},{"start_ms":null,"end_ms":null},{"start_ms":5000},{"start_ms":-1,"end_ms":9000},
                  {"start_ms":9000,"end_ms":9000},{"start_ms":"1","end_ms":9000}],
         "recap":{"start_ms":40000,"end_ms":50000},
         "credits":[{"start_ms":1300000,"end_ms":null},{"start_ms":1300000,"end_ms":1343000},{"start_ms":1300000,"end_ms":1343200}],
         "preview":[{"start_ms":1330000,"end_ms":1340000}]}
        """#)
        // Null start is 0, null end is the runtime, an end up to 1 s past the runtime stays, and no time moves.
        #expect(ranges(try TheIntroDBClient.parse(body, query: SkipFixtures.modernFamily)) == [
            ["intro", "0.0", "30.0", "verified"], ["recap", "40.0", "50.0", "verified"],
            ["credits", "1300.0", "1342.1", "verified"], ["credits", "1300.0", "1343.0", "verified"],
            ["preview", "1330.0", "1340.0", "verified"],
        ])
    }

    @Test func providerOrderedCreditsAreNotJudgedHere() throws {
        // Breaking Bad S5E14: opening titles labelled as credits. The plan's
        // half-runtime rule drops the first range; the provider keeps both.
        let body = try SkipFixtures.json(#"{"credits":[{"start_ms":291000,"end_ms":307000,"confidence":0.1},{"start_ms":2787000,"end_ms":2846000,"confidence":0.175}]}"#)
        let query = SkipTimingQuery(kind: .episode, tvdbID: 81189, season: 5, episode: 14, durationSeconds: 2847)
        #expect(try TheIntroDBClient.parse(body, query: query).map(\.start) == [291, 2787])
    }

    @Test func requestPrefersTVDBForShowsAndTMDBForMovies() throws {
        var query = SkipFixtures.breakingBad
        query.tvdbEpisodeID = 349232
        let request = try #require(TheIntroDBClient.request(for: query))
        #expect(queryItems(request.url) == ["tvdb_id": "81189", "season": "1", "episode": "1", "tvdb_episode_id": "349232",
                                            "duration_ms": "3486000", "details": "true", "merge_unknown": "false"])
        #expect(request.cacheID == "tvdb:81189")
        let movie = SkipTimingQuery(kind: .movie, imdbID: "tt0133093", tmdbID: 603, durationSeconds: 8160.4)
        let movieRequest = try #require(TheIntroDBClient.request(for: movie))
        #expect(queryItems(movieRequest.url) == ["tmdb_id": "603", "duration_ms": "8160400", "details": "true", "merge_unknown": "false"])
        let imdbOnly = SkipTimingQuery(kind: .episode, imdbID: "tt0903747", season: 0, episode: 2, durationSeconds: 600)
        #expect(queryItems(try #require(TheIntroDBClient.request(for: imdbOnly)).url)["imdb_id"] == "tt0903747")
        #expect(TheIntroDBClient.request(for: .init(kind: .episode, imdbID: "nm123", season: 1, episode: 1, durationSeconds: 600)) == nil)
        #expect(TheIntroDBClient.request(for: .init(kind: .episode, tvdbID: 1, season: 1, durationSeconds: 600)) == nil)
        #expect(TheIntroDBClient.request(for: .init(kind: .movie, tmdbID: 1, durationSeconds: .nan)) == nil)
    }
}

struct SkipDBParsingTests {
    @Test func modernFamilyExactReleaseIsExact() throws {
        let segments = try SkipDBClient.parse(try SkipFixtures.json(SkipFixtures.skipDBModernFamilyExact), query: SkipFixtures.modernFamily)
        #expect(ranges(segments) == [["intro", "65.7", "78.0", "exact"], ["credits", "1263.0", "1342.1", "exact"]])
        #expect(segments.allSatisfy { $0.source == .skipDB && $0.confidence == 0.9 })
        var s5e11 = SkipFixtures.modernFamily
        s5e11.season = 5
        s5e11.episode = 11
        s5e11.durationSeconds = 1309.5
        #expect(ranges(try SkipDBClient.parse(try SkipFixtures.json(SkipFixtures.skipDBModernFamilyS5E11), query: s5e11)) == [
            ["intro", "72.7", "85.3", "exact"], ["credits", "1240.3", "1309.5", "exact"],
        ])
    }

    @Test func otherReleaseKeepsOnlyInRangeTimingsAsUnverified() throws {
        var query = SkipFixtures.modernFamily
        query.durationSeconds = 1290
        // The credits end at 1342.1, past this 1290 s file, so they drop. Nothing shifts.
        #expect(ranges(try SkipDBClient.parse(try SkipFixtures.json(SkipFixtures.skipDBModernFamilyOtherRelease), query: query)) == [
            ["intro", "65.7", "78.0", "unverified"],
        ])
    }

    @Test func liveBreakingBadResponseParses() throws {
        // "exact" 14 s off with adjusted false: a nearby release, so verified.
        // The outro ends at 3500 s, past the 3486 s file, so it drops.
        let segments = try SkipDBClient.parse(try SkipFixtures.json(SkipFixtures.skipDBBreakingBad), query: SkipFixtures.breakingBad)
        #expect(ranges(segments) == [["intro", "229.5", "246.5", "verified"]])
    }

    @Test func echoedIDsMustMatchTheRequest() throws {
        let wrongEpisode = try SkipFixtures.skipDBIntro([:], echo: ("tt1442437", 8, 15))
        #expect(throws: SkipTimingError.mismatchedResponse) { try SkipDBClient.parse(wrongEpisode, query: SkipFixtures.modernFamily) }
        let wrongShow = try SkipFixtures.skipDBIntro([:], echo: ("tt0903747", 8, 16))
        #expect(throws: SkipTimingError.mismatchedResponse) { try SkipDBClient.parse(wrongShow, query: SkipFixtures.modernFamily) }
        let missingEcho = try SkipFixtures.json(#"{"segments":{"intro":\#(SkipFixtures.skipDBExactIntro)}}"#)
        #expect(throws: SkipTimingError.mismatchedResponse) { try SkipDBClient.parse(missingEcho, query: SkipFixtures.modernFamily) }
        // A season estimate with no segment is just no answer.
        let estimate = try SkipFixtures.json(#"{"intro_length_estimate_ms":12500,"segments":{"intro":null}}"#)
        #expect(try SkipDBClient.parse(estimate, query: SkipFixtures.modernFamily).isEmpty)
        #expect(try SkipDBClient.parse(try SkipFixtures.json("{}"), query: SkipFixtures.modernFamily).isEmpty)
    }

    @Test(arguments: [
        // Ported from the desktop rejects.
        ["confidence": 1.2], ["confidence": 0.4], ["offset_ms": 5000, "adjusted": true], ["match": "shifted", "offset_ms": 16000],
        ["start_ms": -1], ["end_ms": 9_999_999], ["match": "unknown"], ["offset_ms": "0"],
        ["match": "exact", "offset_ms": 3000, "adjusted": NSNull()], ["match": "agnostic", "offset_ms": 5],
        ["match": "out-of-range", "adjusted": true],
    ] as [[String: any Sendable]])
    func matchRulesDropUnusableRows(patch: [String: any Sendable]) throws {
        #expect(try SkipDBClient.parse(try SkipFixtures.skipDBIntro(patch), query: SkipFixtures.modernFamily).isEmpty)
    }

    @Test func matchRulesSetTrust() throws {
        func trust(_ patch: [String: any Sendable], duration: Double = 1342.1) throws -> SkipSegment.Trust? {
            var query = SkipFixtures.modernFamily
            query.durationSeconds = duration
            return try SkipDBClient.parse(try SkipFixtures.skipDBIntro(patch), query: query).first?.trust
        }
        #expect(try trust([:]) == .exact)
        #expect(try trust(["offset_ms": 1500]) == .exact)
        #expect(try trust(["confidence": 0.7]) == .unverified)
        #expect(try trust(["match": "shifted", "offset_ms": -3000, "confidence": 0.82]) == .verified)
        #expect(try trust(["match": "shifted", "offset_ms": 0]) == .verified)
        #expect(try trust(["match": "exact", "adjusted": false, "offset_ms": -10000], duration: 1332.1) == .verified)
        #expect(try trust(["match": "out-of-range", "offset_ms": -52100]) == .unverified)
        #expect(try trust(["match": "agnostic", "offset_ms": 0]) == .unverified)
        let shifted = try SkipDBClient.parse(try SkipFixtures.skipDBIntro(["match": "exact", "adjusted": false, "offset_ms": -10000]),
                                             query: SkipFixtures.modernFamily)
        #expect(shifted.first?.start == 65.7, "SkipDB times are never shifted")
    }

    @Test func requestAsksForOriginalBoundaries() throws {
        let request = try #require(SkipDBClient.request(for: SkipFixtures.modernFamily))
        #expect(queryItems(request.url) == ["imdb_id": "tt1442437", "season": "8", "episode": "16", "duration": "1342.1", "adjust": "none"])
        let movie = SkipTimingQuery(kind: .movie, imdbID: "tt0133093", durationSeconds: 8160)
        #expect(queryItems(try #require(SkipDBClient.request(for: movie)).url) == ["imdb_id": "tt0133093", "duration": "8160", "adjust": "none"])
        #expect(SkipDBClient.request(for: .init(kind: .episode, tmdbID: 1421, season: 8, episode: 16, durationSeconds: 1342)) == nil)
    }
}

struct IntroDBParsingTests {
    @Test func liveBreakingBadResponseParses() throws {
        let body = try SkipFixtures.json(SkipFixtures.introDBBreakingBad)
        var query = SkipFixtures.breakingBad
        query.durationSeconds = 3500.2
        let segments = try IntroDBClient.parse(body, query: query)
        #expect(ranges(segments) == [["credits", "3431.0", "3500.0", "verified"]])
        #expect(segments.first?.confidence == 1 && segments.first?.source == .introDB)
        // The outro ends past a 3486 s file.
        #expect(try IntroDBClient.parse(body, query: SkipFixtures.breakingBad).isEmpty)
    }

    @Test func nullSegmentsAndPostCreditsGiveNothing() throws {
        #expect(try IntroDBClient.parse(try SkipFixtures.json(SkipFixtures.introDBModernFamily), query: SkipFixtures.modernFamily).isEmpty)
        let postCredits = try SkipFixtures.json(#"{"post_credits":{"start_ms":1330000,"end_ms":1340000},"intro":{"start_sec":10,"end_sec":40}}"#)
        #expect(ranges(try IntroDBClient.parse(postCredits, query: SkipFixtures.modernFamily)) == [["intro", "10.0", "40.0", "verified"]])
    }

    @Test func requestValidatesIDsAndNumbers() throws {
        let request = try #require(IntroDBClient.request(for: SkipFixtures.breakingBad))
        #expect(queryItems(request.url) == ["imdb_id": "tt0903747", "season": "1", "episode": "1"])
        let movie = SkipTimingQuery(kind: .movie, imdbID: "tt0133093", durationSeconds: 8160)
        #expect(queryItems(try #require(IntroDBClient.request(for: movie)).url) == ["imdb_id": "tt0133093", "is_movie": "true"])
        for query in [
            SkipTimingQuery(kind: .episode, imdbID: "tt123456", season: 1, episode: 1, durationSeconds: 600),
            SkipTimingQuery(kind: .episode, imdbID: "tt123456789", season: 1, episode: 1, durationSeconds: 600),
            SkipTimingQuery(kind: .episode, imdbID: "tt0903747", season: 0, episode: 1, durationSeconds: 600),
            SkipTimingQuery(kind: .episode, imdbID: "tt0903747", season: 1, episode: 0, durationSeconds: 600),
            SkipTimingQuery(kind: .episode, imdbID: "tt0903747", season: 1, durationSeconds: 600),
            SkipTimingQuery(kind: .episode, imdbID: "tt0903747", season: 1, episode: 1, durationSeconds: 0),
        ] {
            #expect(IntroDBClient.request(for: query) == nil)
        }
    }
}

struct SkipTimingCacheTests {
    @Test func keyRoundsTheRuntimeToTenSeconds() {
        func runtime(_ seconds: Double) -> Int {
            SkipTimingCache.Key(source: .skipDB, id: "tt1", season: 1, episode: 1, durationSeconds: seconds).runtime
        }
        #expect(runtime(1342.1) == 1340)
        #expect(runtime(1344.9) == 1340)
        #expect(runtime(1345) == 1350)
        #expect(runtime(1336) == 1340)
        #expect(runtime(.nan) == 0)
        let key = SkipTimingCache.Key(source: .skipDB, id: "tt1", season: 1, episode: 1, durationSeconds: 1342.1)
        #expect(key == SkipTimingCache.Key(source: .skipDB, id: "tt1", season: 1, episode: 1, durationSeconds: 1338))
        #expect(key != SkipTimingCache.Key(source: .introDB, id: "tt1", season: 1, episode: 1, durationSeconds: 1342.1))
        #expect(key != SkipTimingCache.Key(source: .skipDB, id: "tt1", season: 1, episode: 2, durationSeconds: 1342.1))
    }

    @Test func hitsLast30DaysAndMisses3Days() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = TestClock(Date(timeIntervalSince1970: 1_000_000))
        let cache = SkipTimingCache(directory: directory, now: clock.read)
        let hit = SkipTimingCache.Key(source: .skipDB, id: "tt1", season: 1, episode: 1, durationSeconds: 1300)
        let miss = SkipTimingCache.Key(source: .introDB, id: "tt1", season: 1, episode: 1, durationSeconds: 1300)
        try await cache.save(Data("{}".utf8), for: hit, hasSegments: true)
        try await cache.save(nil, for: miss, hasSegments: false)
        let reopened = SkipTimingCache(directory: directory, now: clock.read)
        #expect(await reopened.entry(for: hit)?.body == Data("{}".utf8))
        #expect(await reopened.entry(for: miss)?.body == nil)
        #expect(await reopened.entry(for: miss) != nil)
        clock.advance(by: 3 * 86_400 - 1)
        #expect(await reopened.entry(for: miss) != nil)
        clock.advance(by: 2)
        #expect(await reopened.entry(for: miss) == nil)
        #expect(await reopened.entry(for: hit) != nil)
        clock.advance(by: 27 * 86_400)
        #expect(await reopened.entry(for: hit) == nil)
        // An entry saved in the future is not trusted.
        let future = SkipTimingCache(directory: directory, now: { Date(timeIntervalSince1970: 0) })
        #expect(await future.entry(for: hit) == nil)
    }

    @Test func theIntroDBAnswersLastOneDay() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = TestClock(Date(timeIntervalSince1970: 1_000_000))
        let cache = SkipTimingCache(directory: directory, now: clock.read)
        let hit = SkipTimingCache.Key(source: .theIntroDB, id: "tvdb:1", season: 1, episode: 1, durationSeconds: 1300)
        let miss = SkipTimingCache.Key(source: .theIntroDB, id: "tvdb:1", season: 1, episode: 2, durationSeconds: 1300)
        try await cache.save(Data("{}".utf8), for: hit, hasSegments: true)
        try await cache.save(nil, for: miss, hasSegments: false)
        clock.advance(by: 86_400 - 1)
        #expect(await cache.entry(for: hit) != nil)
        #expect(await cache.entry(for: miss) != nil)
        clock.advance(by: 2)
        #expect(await cache.entry(for: hit) == nil)
        #expect(await cache.entry(for: miss) == nil)
    }

    @Test func boundsEntriesAndIgnoresBrokenFiles() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = SkipTimingCache(directory: directory)
        func key(_ number: Int) -> SkipTimingCache.Key {
            .init(source: .theIntroDB, id: "tvdb:\(number)", season: 1, episode: 1, durationSeconds: 1300)
        }
        for number in 0...SkipTimingCache.maxEntries {
            try await cache.save(Data(#"{"n":\#(number)}"#.utf8), for: key(number), hasSegments: true)
        }
        #expect(await cache.entry(for: key(0)) == nil)
        #expect(await cache.entry(for: key(SkipTimingCache.maxEntries)) != nil)
        try await cache.save(Data(count: SkipTimingCache.maxBodyBytes + 1), for: key(-1), hasSegments: true)
        #expect(await cache.entry(for: key(-1)) == nil)
        try Data("broken".utf8).write(to: directory.appending(path: "timings.json"))
        #expect(await SkipTimingCache(directory: directory).entry(for: key(1)) == nil)
    }
}

struct SkipTimingFactoryTests {
    @Test func lookupsFollowTheFixedOrder() {
        let all = SkipTimingProviders.lookups(enabled: [.introDB, .jellyfin, .skipDB, .theIntroDB], cache: nil)
        #expect(all.map(\.source) == [.theIntroDB, .skipDB, .introDB])
        #expect(SkipTimingProviders.lookups(enabled: [.introDB], cache: nil).map(\.source) == [.introDB])
        #expect(SkipTimingProviders.lookups(enabled: [], cache: nil).isEmpty)
    }

    @Test func rateLimitResetHeaderForms() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func reset(_ headers: [String: String]) throws -> TimeInterval {
            let url = try #require(URL(string: "https://api.example.test"))
            let response = try #require(HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: headers))
            return SkipTimingRateLimiter.resetDate(for: response, now: now).timeIntervalSince(now)
        }
        #expect(try reset(["X-RateLimit-Reset": "10"]) == 10)
        #expect(try reset(["X-RateLimit-Reset": "1800000030"]) == 30)
        #expect(try reset(["X-RateLimit-Reset": "1800000045000"]) == 45)
        #expect(try reset(["Retry-After": "20"]) == 20)
        #expect(try reset([:]) == 60)
        #expect(try reset(["X-RateLimit-Reset": "999999999"]) == 3600)
        #expect(try reset(["X-RateLimit-Reset": "soon"]) == 60)
    }
}

/// Network behavior through a stubbed session. Serialized: the stub's
/// handler is shared.
@Suite(.serialized)
struct SkipTimingNetworkTests {
    @Test func requestsCarryQueryAndPlainUserAgent() async throws {
        let session = SkipStubProtocol.session { request in
            switch request.url?.host() {
            case "api.theintrodb.org": (200, [:], SkipFixtures.theIntroDBBreakingBad)
            case "api.skipdb.tv": (200, [:], SkipFixtures.skipDBBreakingBad)
            default: (200, [:], SkipFixtures.introDBBreakingBad)
            }
        }
        let lookups = SkipTimingProviders.lookups(enabled: [.theIntroDB, .skipDB, .introDB], session: session, cache: nil,
                                                  rateLimiter: SkipTimingRateLimiter())
        var results: [SkipSegment.Source: [SkipSegment]] = [:]
        for lookup in lookups { results[lookup.source] = try await lookup.segments(for: SkipFixtures.breakingBad) }
        #expect(results[.theIntroDB]?.count == 2)
        #expect(results[.skipDB]?.count == 1)
        #expect(results[.introDB]?.isEmpty == true)
        let requests = SkipStubProtocol.requests
        #expect(requests.map { $0.url?.host() } == ["api.theintrodb.org", "api.skipdb.tv", "api.introdb.app"])
        #expect(requests.map { $0.url?.path() } == ["/v4/media", "/api/segments", "/segments"])
        for request in requests {
            let agent = try #require(request.value(forHTTPHeaderField: "User-Agent"))
            #expect(agent == "Navigator" || agent.hasPrefix("Navigator/"))
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.timeoutInterval <= SkipTimingProviders.requestTimeout)
        }
        #expect(queryItems(try #require(requests[1].url))["duration"] == "3486")
    }

    @Test func notFoundIsCachedAsAMissAndFailuresAreNot() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = SkipTimingCache(directory: directory)
        var status = 404
        let session = SkipStubProtocol.session { _ in (status, [:], "") }
        let client = IntroDBClient(session: session, cache: cache, rateLimiter: SkipTimingRateLimiter())
        #expect(try await client.segments(for: SkipFixtures.breakingBad).isEmpty)
        #expect(try await client.segments(for: SkipFixtures.breakingBad).isEmpty)
        #expect(SkipStubProtocol.requests.count == 1, "A cached miss makes no second request")

        let skipDB = SkipDBClient(session: SkipStubProtocol.session { _ in (status, [:], "") }, cache: cache,
                                  rateLimiter: SkipTimingRateLimiter())
        status = 500
        await #expect(throws: SkipTimingError.httpStatus(500)) { try await skipDB.segments(for: SkipFixtures.breakingBad) }
        status = 200
        #expect(try await skipDB.segments(for: SkipFixtures.breakingBad).isEmpty, "An empty body is no answer")
        #expect(SkipStubProtocol.requests.count == 2, "The failure was not cached")
    }

    @Test func invalidJSONAndMismatchesThrowAndAreNotCached() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = SkipTimingCache(directory: directory)
        var body = "invalid json"
        let client = SkipDBClient(session: SkipStubProtocol.session { _ in (200, [:], body) }, cache: cache,
                                  rateLimiter: SkipTimingRateLimiter())
        await #expect(throws: SkipTimingError.invalidResponse) { try await client.segments(for: SkipFixtures.modernFamily) }
        body = SkipFixtures.skipDBModernFamilyExact.replacingOccurrences(of: #""episode":16"#, with: #""episode":15"#)
        await #expect(throws: SkipTimingError.mismatchedResponse) { try await client.segments(for: SkipFixtures.modernFamily) }
        body = SkipFixtures.skipDBModernFamilyExact
        #expect(try await client.segments(for: SkipFixtures.modernFamily).count == 2)
        #expect(SkipStubProtocol.requests.count == 3)
    }

    @Test func cachedBodiesAreCheckedAgainstTheExactRuntime() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = TheIntroDBClient(session: SkipStubProtocol.session { _ in (200, [:], SkipFixtures.theIntroDBBreakingBad) },
                                      cache: SkipTimingCache(directory: directory), rateLimiter: SkipTimingRateLimiter())
        #expect(try await client.segments(for: SkipFixtures.breakingBad).last?.end == 3486)
        var nearby = SkipFixtures.breakingBad
        nearby.durationSeconds = 3488
        #expect(try await client.segments(for: nearby).last?.end == 3488, "A null end is this file's runtime")
        #expect(SkipStubProtocol.requests.count == 1)
    }

    @Test func rateLimitBacksOffUntilTheReset() async throws {
        let limiter = SkipTimingRateLimiter()
        let client = TheIntroDBClient(session: SkipStubProtocol.session { _ in (429, ["X-RateLimit-Reset": "10"], "") },
                                      cache: nil, rateLimiter: limiter)
        await #expect(throws: SkipTimingError.self) { try await client.segments(for: SkipFixtures.breakingBad) }
        let until = try #require(await limiter.blockedUntil(.theIntroDB))
        #expect(until.timeIntervalSinceNow > 8 && until.timeIntervalSinceNow <= 10)
        await #expect(throws: SkipTimingError.rateLimited(until: until)) { try await client.segments(for: SkipFixtures.breakingBad) }
        #expect(SkipStubProtocol.requests.count == 1, "No request while backing off")
        #expect(await limiter.blockedUntil(.skipDB) == nil, "Each provider backs off on its own")
        #expect(await limiter.blockedUntil(.theIntroDB, now: until.addingTimeInterval(1)) == nil)
    }

    @Test func slowRequestsTimeOut() async throws {
        let session = SkipStubProtocol.session { _ in nil }
        var http = SkipTimingHTTP(session: session, rateLimiter: SkipTimingRateLimiter())
        http.timeout = 0.2
        let client = SkipDBClient(http: http, cache: nil)
        let started = Date.now
        await #expect(throws: SkipTimingError.timedOut) { try await client.segments(for: SkipFixtures.modernFamily) }
        #expect(Date.now.timeIntervalSince(started) < 2)
    }

    @Test func cancellingTheTaskStopsTheRequest() async throws {
        let session = SkipStubProtocol.session { _ in nil }
        let client = SkipDBClient(session: session, cache: nil, rateLimiter: SkipTimingRateLimiter())
        let task = Task { try await client.segments(for: SkipFixtures.modernFamily) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let started = Date.now
        await #expect(throws: (any Error).self) { try await task.value }
        #expect(Date.now.timeIntervalSince(started) < 1)
    }
}

private func queryItems(_ url: URL) -> [String: String] {
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: Date

    init(_ time: Date) { self.time = time }

    var read: @Sendable () -> Date { { [self] in lock.withLock { time } } }

    func advance(by seconds: TimeInterval) { lock.withLock { time += seconds } }
}

/// Answers provider requests from a handler. A nil answer never responds,
/// for timeout and cancellation checks.
private final class SkipStubProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = (URLRequest) -> (Int, [String: String], String)?

    nonisolated(unsafe) private static var handler: Handler = { _ in nil }
    nonisolated(unsafe) private static var recorded: [URLRequest] = []
    private static let lock = NSLock()

    static var requests: [URLRequest] { lock.withLock { recorded } }

    /// A fresh session that uses this stub, with the request log cleared.
    static func session(_ handler: @escaping Handler) -> URLSession {
        lock.withLock {
            self.handler = handler
            recorded = []
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SkipStubProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let answer = Self.lock.withLock {
            Self.recorded.append(request)
            return Self.handler(request)
        }
        guard let (status, headers, body) = answer else { return }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
