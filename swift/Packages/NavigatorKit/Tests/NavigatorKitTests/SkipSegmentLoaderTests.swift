import Foundation
@testable import NavigatorKit
import Synchronization
import Testing

private final class CallLog: Sendable {
    private let calls = Mutex<[SkipSegment.Source]>([])
    func record(_ source: SkipSegment.Source) { calls.withLock { $0.append(source) } }
    var all: [SkipSegment.Source] { calls.withLock { $0 } }
}

private struct FakeProvider: SkipTimingLookup {
    let source: SkipSegment.Source
    var delay: Duration = .zero
    var blocking = false
    var segments: [SkipSegment] = []
    var fails = false
    let log: CallLog

    func segments(for query: SkipTimingQuery) async throws -> [SkipSegment] {
        log.record(source)
        if blocking {
            // Ignores cancellation, like a provider stuck in a slow parser.
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { continuation.resume() }
            }
        } else if delay > .zero {
            try await Task.sleep(for: delay)
        }
        if fails { throw URLError(.timedOut) }
        return segments
    }
}

struct SkipSegmentLoaderTests {
    let duration = 1342.1
    let query = SkipTimingQuery(kind: .episode, imdbID: "tt1442437", season: 8, episode: 16, durationSeconds: 1342.1)
    let online = PlaybackPreferenceValues(onlineSkipTimingsEnabled: true)

    func collect(_ stream: AsyncStream<[SkipSegment]>) async -> [[SkipSegment]] {
        var values: [[SkipSegment]] = []
        for await value in stream { values.append(value) }
        return values
    }

    @Test func jellyfinCoveringEveryWantedKindSkipsOnlineLookups() async {
        let log = CallLog()
        let server = [
            SkipSegment(kind: .intro, start: 30, end: 90, source: .jellyfin),
            SkipSegment(kind: .recap, start: 0, end: 20, source: .jellyfin),
            SkipSegment(kind: .credits, start: 1263, end: 1342.1, source: .jellyfin),
        ]
        let values = await collect(SkipSegmentLoader.segments(
            durationSeconds: duration, preferences: online,
            providers: [FakeProvider(source: .skipDB, log: log)],
            jellyfin: { server }, query: { log.record(.jellyfin); return query }))
        #expect(values == [server.sorted { $0.start < $1.start }])
        #expect(log.all.isEmpty, "Neither the query nor a provider runs")
    }

    @Test func onlineTimingsFillMissingIntrosByDefault() async {
        let log = CallLog()
        let intro = SkipSegment(kind: .intro, start: 65.7, end: 78, source: .skipDB)
        let values = await collect(SkipSegmentLoader.segments(
            durationSeconds: duration, preferences: PlaybackPreferenceValues(),
            providers: [FakeProvider(source: .skipDB, segments: [intro], log: log)],
            jellyfin: { [] }, query: { query }))
        #expect(values.last == [intro])
        #expect(log.all == [.skipDB])
    }

    @Test func disablingOnlineTimingsKeepsJellyfinSegments() async {
        let log = CallLog()
        let recap = SkipSegment(kind: .recap, start: 0, end: 20, source: .jellyfin)
        let values = await collect(SkipSegmentLoader.segments(
            durationSeconds: duration, preferences: PlaybackPreferenceValues(onlineSkipTimingsEnabled: false),
            providers: [FakeProvider(source: .skipDB, log: log)],
            jellyfin: { [recap] }, query: { log.record(.jellyfin); return query }))
        #expect(values == [[recap]])
        #expect(log.all.isEmpty, "Neither the query nor a provider runs")
    }

    @Test func remergesAsEachProviderAnswers() async {
        let log = CallLog()
        let server = [SkipSegment(kind: .intro, start: 30, end: 90, source: .jellyfin)]
        let providers: [any SkipTimingLookup] = [
            FakeProvider(source: .skipDB, delay: .milliseconds(150), segments: [
                SkipSegment(kind: .intro, start: 65.7, end: 78, source: .skipDB),
                SkipSegment(kind: .credits, start: 1263, end: 1342.1, source: .skipDB, confidence: 0.9),
            ], log: log),
            FakeProvider(source: .theIntroDB, segments: [
                SkipSegment(kind: .credits, start: 1270, end: .infinity, source: .theIntroDB, trust: .verified),
            ], log: log),
            FakeProvider(source: .introDB, fails: true, log: log),
        ]
        let values = await collect(SkipSegmentLoader.segments(
            durationSeconds: duration, preferences: online, providers: providers,
            jellyfin: { server }, query: { query }))
        #expect(values.first == server, "Jellyfin answers first")
        #expect(values.count == 3)
        #expect(values[1].last?.source == .theIntroDB, "A fast provider does not wait for a slow one")
        #expect(values.last?.map(\.source) == [.jellyfin, .skipDB], "Late SkipDB replaces lower sources; Jellyfin keeps the intro")
        #expect(Set(log.all) == [.skipDB, .theIntroDB, .introDB])
    }

    @Test func followsTheViewersProviderOrder() async {
        let log = CallLog()
        let skipDB = SkipSegment(kind: .intro, start: 65.7, end: 78, source: .skipDB)
        let introDB = SkipSegment(kind: .intro, start: 66, end: 79, source: .introDB)
        let values = await collect(SkipSegmentLoader.segments(
            durationSeconds: duration, preferences: PlaybackPreferenceValues(onlineSourceOrder: [.introDB, .skipDB, .theIntroDB]),
            providers: [FakeProvider(source: .skipDB, segments: [skipDB], log: log),
                        FakeProvider(source: .introDB, segments: [introDB], log: log)],
            jellyfin: { [] }, query: { query }))
        #expect(values.last == [introDB])
    }

    @Test func respectsProviderSwitchesAndSkipsJellyfinWithoutSegments() async {
        let log = CallLog()
        var preferences = online
        preferences.enabledOnlineSources = [.introDB]
        let values = await collect(SkipSegmentLoader.segments(
            durationSeconds: duration, preferences: preferences,
            providers: [FakeProvider(source: .skipDB, log: log),
                        FakeProvider(source: .introDB, segments: [SkipSegment(kind: .intro, start: 74, end: 87, source: .introDB, trust: .verified)], log: log)],
            jellyfin: nil, query: { query }))
        #expect(log.all == [.introDB])
        #expect(values.last?.map(\.source) == [.introDB])
    }

    @Test func capsEachProviderAtTheTimeout() async {
        let log = CallLog()
        let started = ContinuousClock.now
        let values = await collect(SkipSegmentLoader.segments(
            durationSeconds: duration, preferences: online,
            providers: [FakeProvider(source: .skipDB, blocking: true,
                                     segments: [SkipSegment(kind: .intro, start: 65.7, end: 78, source: .skipDB)], log: log)],
            timeout: .milliseconds(100),
            jellyfin: { throw URLError(.notConnectedToInternet) }, query: { query }))
        #expect(ContinuousClock.now - started < .seconds(1))
        #expect(values == [[]], "A failed Jellyfin request and a timed out provider count as no answer")
    }

    @Test func noQueryMeansNoLookups() async {
        let log = CallLog()
        let values = await collect(SkipSegmentLoader.segments(
            durationSeconds: duration, preferences: online, providers: [FakeProvider(source: .skipDB, log: log)],
            jellyfin: { [] }, query: { nil }))
        #expect(values == [[]])
        #expect(log.all.isEmpty)
    }
}
