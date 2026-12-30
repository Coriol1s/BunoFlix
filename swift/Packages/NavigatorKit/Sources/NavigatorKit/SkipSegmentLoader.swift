import Foundation
import Synchronization

/// Loads skip segments from Jellyfin first. Enabled online providers can
/// fill in missing kinds. See apple/docs/skip-and-next-episode.md, sections 1 and 2.
///
/// The stream yields a merged plan (see `SkipSegmentPlan.merge`) once
/// Jellyfin answers, then again each time an online provider changes it.
/// It finishes when every source has answered. Failures count as no answer,
/// and nothing here ever holds up playback. Cancel the consuming task, or
/// stop iterating, to stop every request.
public enum SkipSegmentLoader {
    /// The longest wait for one online provider.
    public static let onlineTimeout: Duration = .seconds(5)

    /// Segments for `item`, played from `session`. Finishes at once, with
    /// no value, when the session has no duration.
    public static func segments(service: JellyfinService, item: MediaItem, session: PlaybackSession,
                                preferences: PlaybackPreferenceValues,
                                providers: [any SkipTimingLookup]) -> AsyncStream<[SkipSegment]> {
        guard let duration = session.durationSeconds else { return AsyncStream { $0.finish() } }
        return segments(service: service, item: item, hasSegments: session.hasSegments, durationSeconds: duration,
                        preferences: preferences, providers: providers)
    }

    /// Segments for `item`. Skips the Jellyfin request when `hasSegments`
    /// is false.
    public static func segments(service: JellyfinService, item: MediaItem, hasSegments: Bool?, durationSeconds: Double,
                                preferences: PlaybackPreferenceValues,
                                providers: [any SkipTimingLookup]) -> AsyncStream<[SkipSegment]> {
        let itemID = item.id
        let jellyfin: (@Sendable () async throws -> [SkipSegment])? = if hasSegments == false {
            nil
        } else {
            { try await service.jellyfinSegments(itemID: itemID) }
        }
        return segments(
            durationSeconds: durationSeconds,
            preferences: preferences,
            providers: providers,
            jellyfin: jellyfin,
            query: { await service.skipTimingQuery(for: item, durationSeconds: durationSeconds) }
        )
    }

    /// Segments from the online sources alone, for a video that isn't in
    /// the library.
    public static func segments(query: SkipTimingQuery, preferences: PlaybackPreferenceValues,
                                providers: [any SkipTimingLookup]) -> AsyncStream<[SkipSegment]> {
        segments(durationSeconds: query.durationSeconds, preferences: preferences, providers: providers,
                 jellyfin: nil, query: { query })
    }

    /// The loader with its sources passed in, for tests.
    static func segments(durationSeconds: Double,
                         preferences: PlaybackPreferenceValues,
                         providers: [any SkipTimingLookup],
                         timeout: Duration = onlineTimeout,
                         jellyfin: (@Sendable () async throws -> [SkipSegment])?,
                         query: @escaping @Sendable () async -> SkipTimingQuery?) -> AsyncStream<[SkipSegment]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [SkipSegment].self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            let server = (try? await jellyfin?()) ?? []
            var plan = SkipSegmentPlan.merge(jellyfin: server, online: [], duration: durationSeconds,
                                             order: preferences.onlineSourceOrder)
            continuation.yield(plan)

            // Online sources only fill kinds Jellyfin did not provide.
            let missing = preferences.wantedKinds.subtracting(plan.map(\.kind))
            let sources = preferences.activeOnlineSources
            let active = providers.filter { sources.contains($0.source) }
            guard !missing.isEmpty, !active.isEmpty, !Task.isCancelled, let lookup = await query() else {
                continuation.finish()
                return
            }

            await withTaskGroup(of: [SkipSegment].self) { group in
                for provider in active {
                    group.addTask { await answer(from: provider, query: lookup, timeout: timeout) }
                }
                var online: [SkipSegment] = []
                for await answer in group {
                    online += answer.filter { missing.contains($0.kind) && $0.source != .jellyfin }
                    let next = SkipSegmentPlan.merge(jellyfin: server, online: online, duration: durationSeconds,
                                                     order: preferences.onlineSourceOrder)
                    if next != plan, !Task.isCancelled {
                        plan = next
                        continuation.yield(plan)
                    }
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// One provider's segments, or none after `timeout`, an error or
    /// cancellation. It returns on time even when the provider ignores
    /// cancellation.
    static func answer(from provider: any SkipTimingLookup, query: SkipTimingQuery, timeout: Duration) async -> [SkipSegment] {
        let race = Race()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                race.start(continuation)
                race.add(Task {
                    let value = (try? await provider.segments(for: query)) ?? []
                    race.finish(value)
                })
                race.add(Task {
                    try? await Task.sleep(for: timeout)
                    race.finish([])
                })
            }
        } onCancel: {
            race.finish([])
        }
    }

    /// The first of a lookup and its timer to finish wins. The other is
    /// cancelled.
    private final class Race: Sendable {
        private struct State {
            var continuation: CheckedContinuation<[SkipSegment], Never>?
            var tasks: [Task<Void, Never>] = []
            var done = false
        }

        private let state = Mutex(State())

        func start(_ continuation: CheckedContinuation<[SkipSegment], Never>) {
            let finished = state.withLock { state in
                if !state.done { state.continuation = continuation }
                return state.done
            }
            if finished { continuation.resume(returning: []) }
        }

        func add(_ task: Task<Void, Never>) {
            let finished = state.withLock { state in
                if !state.done { state.tasks.append(task) }
                return state.done
            }
            if finished { task.cancel() }
        }

        func finish(_ value: [SkipSegment]) {
            let (continuation, tasks) = state.withLock { state -> (CheckedContinuation<[SkipSegment], Never>?, [Task<Void, Never>]) in
                guard !state.done else { return (nil, []) }
                state.done = true
                defer { state.continuation = nil; state.tasks = [] }
                return (state.continuation, state.tasks)
            }
            continuation?.resume(returning: value)
            tasks.forEach { $0.cancel() }
        }
    }
}
