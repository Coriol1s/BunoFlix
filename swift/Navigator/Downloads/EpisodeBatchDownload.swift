#if os(iOS)
import NavigatorKit
import SwiftUI

// parity: downloads.episode-batch
/// Saves several episodes of a show as one release ("Match selected
/// release"), on the same Streams page as a single download.
///
/// The viewer chooses a version of the first episode there, or Navigator
/// takes it when it is the only one. `ReleaseMatcher` then picks the same
/// release for each other episode, matching to the chosen version and
/// never to the previous episode. An episode with no close match opens
/// the Streams page again, so the viewer chooses its version too. Episodes
/// already in Downloads are skipped. The download manager owns every
/// transfer once it is queued.
@MainActor
@Observable
final class EpisodeBatchDownload {
    /// A Streams page to show: the versions of one episode in the batch.
    struct Choice: Identifiable {
        let item: MediaItem
        let selection: StreamSelection
        let heading: String
        let note: String
        var id: String { item.id }
    }

    /// The page to open next. The title page opens it and clears it.
    var choice: Choice?
    /// The episode whose version the open Streams page chooses.
    private(set) var awaiting: String?

    private static let parallelLookups = 3

    private var reference: ReleaseFingerprint?
    private var unmatched: [(SeriesEpisode, StreamSelection)] = []
    private var failures = 0
    private var stopMessage: String?
    private var task: Task<Void, Never>?
    private var service: JellyfinService?
    private var metadata: MetadataClient?
    private var downloads: DownloadManager?
    private var haptics: HapticsService?
    private weak var state: TitleDownloadState?

    var isRunning: Bool { task != nil || awaiting != nil }

    /// Loads the episodes in `scope` and starts the first choice. `anchor`
    /// is the item on the Download pill, which shows the lookup.
    func start(_ scope: EpisodeDownloadScope, series: MediaItem, account: DownloadAccount, anchor: String?,
               service: JellyfinService, metadata: MetadataClient? = nil, downloads: DownloadManager,
               haptics: HapticsService, state: TitleDownloadState) {
        guard !isRunning else { return }
        reset()
        self.service = service
        self.metadata = metadata
        self.downloads = downloads
        self.haptics = haptics
        self.state = state
        if let anchor { state.beginPreparing(anchor) }
        haptics.play(.impact)
        task = Task {
            defer {
                if let anchor { state.endPreparing(anchor) }
                task = nil
            }
            do {
                let episodes = try await service.loadEpisodes(seriesID: series.id, season: scope.seasonNumber)
                let existing = Set(downloads.records(for: account).map(\.item.id))
                let pending = scope.select(from: episodes, excluding: existing)
                guard !pending.isEmpty else {
                    state.errorMessage = scope.select(from: episodes).isEmpty
                        ? (scope == .unwatched ? "There are no unwatched episodes to download." : "There are no episodes to download.")
                        : "These episodes are already downloaded."
                    return
                }
                for (index, episode) in pending.enumerated() {
                    let selection = try await service.loadMediaSources(for: episode.item)
                    try Task.checkCancellation()
                    guard !selection.sources.isEmpty else {
                        failures += 1
                        continue
                    }
                    let rest = Array(pending[(index + 1)...])
                    if selection.sources.count == 1, let only = selection.sources.first {
                        reference = only.releaseFingerprint
                        await save(episode.item, sourceID: only.id)
                        await match(rest)
                    } else {
                        let count = pending.count == 1 ? "1 episode" : "\(pending.count) episodes"
                        present(episode, selection, heading: "Download \(count)",
                                note: pending.count == 1 ? "Choose a version." : "Choose a version. The other episodes use the same one.")
                        pendingRest = rest
                    }
                    return
                }
                finish()
            } catch is CancellationError {
            } catch {
                state.errorMessage = "Could not load these episodes. Check your server connection and try again."
            }
        }
    }

    /// The episodes after the first, while its version is being chosen.
    private var pendingRest: [SeriesEpisode] = []

    /// The viewer chose `source` for the episode on the Streams page.
    func choose(_ source: JellyfinMediaSource, for item: MediaItem) {
        guard awaiting == item.id else { return }
        awaiting = nil
        task = Task {
            defer { task = nil }
            if reference == nil {
                reference = source.releaseFingerprint
                await save(item, sourceID: source.id)
                let rest = pendingRest
                pendingRest = []
                await match(rest)
            } else {
                await save(item, sourceID: source.id)
                nextChoice()
            }
        }
    }

    /// The Streams page closed without a choice: stop, keeping what is
    /// already queued.
    func cancelChoice() {
        guard awaiting != nil else { return }
        awaiting = nil
        pendingRest = []
        unmatched = []
        finish(cancelled: true)
    }

    // MARK: Matching

    /// Loads versions a few episodes at a time, matches each to the chosen
    /// release, and saves the matches in episode order.
    private func match(_ episodes: [SeriesEpisode]) async {
        guard let reference, let service else { return finish() }
        var found: [String: StreamSelection] = [:]
        await withTaskGroup(of: (String, StreamSelection?).self) { group in
            var next = episodes.makeIterator()
            for _ in 0..<Self.parallelLookups {
                guard let episode = next.next() else { break }
                group.addTask { await Self.versions(of: episode, using: service) }
            }
            while let (id, selection) = await group.next() {
                if let selection { found[id] = selection }
                if let episode = next.next() {
                    group.addTask { await Self.versions(of: episode, using: service) }
                }
            }
        }
        for episode in episodes {
            guard !Task.isCancelled, stopMessage == nil else { break }
            guard let selection = found[episode.id], !selection.sources.isEmpty else {
                failures += 1
                continue
            }
            let result = ReleaseMatcher.match(reference, in: selection.sources.map(\.releaseFingerprint))
            if let sourceID = result.sourceID {
                await save(episode.item, sourceID: sourceID)
            } else {
                unmatched.append((episode, selection))
            }
        }
        nextChoice()
    }

    private nonisolated static func versions(of episode: SeriesEpisode, using service: JellyfinService) async
        -> (String, StreamSelection?) {
        (episode.id, try? await service.loadMediaSources(for: episode.item))
    }

    /// Opens the Streams page for the next episode without a close match,
    /// or finishes.
    private func nextChoice() {
        guard stopMessage == nil, !unmatched.isEmpty else { return finish() }
        let (episode, selection) = unmatched.removeFirst()
        let code = TitleFormat.episodeCode(season: episode.coordinates.season, episode: episode.coordinates.episode)
        present(episode, selection, heading: "Choose a version for \(code)",
                note: "This episode has no version that matches your first choice.")
    }

    private func present(_ episode: SeriesEpisode, _ selection: StreamSelection, heading: String, note: String) {
        awaiting = episode.item.id
        choice = Choice(item: episode.item, selection: selection, heading: heading, note: note)
    }

    // MARK: Queueing

    private func save(_ item: MediaItem, sourceID: String) async {
        guard stopMessage == nil, let service, let downloads else { return }
        do {
            try await downloads.start(item, sourceID: sourceID, service: service, metadata: metadata)
        } catch DownloadError.alreadyDownloaded {
        } catch let error as DownloadError where [.insufficientSpace, .unavailableStorage, .accountMismatch].contains(error) {
            // The rest of the batch cannot succeed either.
            stopMessage = error.localizedDescription
        } catch {
            failures += 1
        }
    }

    private func finish(cancelled: Bool = false) {
        if let stopMessage {
            state?.errorMessage = stopMessage
        } else if failures > 0 {
            state?.errorMessage = failures == 1
                ? "1 episode could not be downloaded. Touch and hold its card to try again."
                : "\(failures) episodes could not be downloaded. Touch and hold a card to try again."
        } else if !cancelled {
            haptics?.play(.success)
        }
        reset()
    }

    private func reset() {
        reference = nil
        unmatched = []
        pendingRest = []
        failures = 0
        stopMessage = nil
    }
}
#endif
