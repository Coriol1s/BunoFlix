import Foundation
import JellyfinAPI

extension JellyfinService {
    /// Reconcile a local play with the live item. A more recent playback on
    /// another device wins. Apply absolute fields, not a synthetic playback
    /// session or play-count increment.
    public func syncDownloadProgress(_ record: DownloadRecord) async throws {
        guard record.account == downloadAccount else { throw DownloadResolutionError.wrongAccount }
        guard let playedAt = record.lastPlayedAt else { return }

        let item = try await client.send(Paths.getItem(itemID: record.item.id, userID: session.userID)).value
        if let remote = item.userData?.lastPlayedDate, remote > playedAt { return }
        try Task.checkCancellation()

        let update = UpdateUserItemDataDto(
            // An unfinished rewatch must not mark a previously played title
            // unplayed. Only a completed viewing sets the played flag.
            isPlayed: record.isPlayed ? true : nil,
            lastPlayedDate: playedAt,
            playbackPositionTicks: record.isPlayed ? 0 : PlaybackTicks.ticks(record.positionSeconds)
        )
        _ = try await client.send(Paths.updateItemUserData(itemID: record.item.id, userID: session.userID, update))
    }
}

/// Flush pending progress when the app is active, and after a downloaded file
/// closes. Failed uploads stay in the download manifest for a later attempt.
@MainActor
public final class DownloadProgressSync {
    public static let shared = DownloadProgressSync()

    private var account: DownloadAccount?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var anotherPass = false

    public init() {}

    public func flush(service: JellyfinService?, manager: DownloadManager) {
        guard let service else {
            stop()
            return
        }
        let account = service.downloadAccount
        if self.account != account {
            stop()
            self.account = account
        }
        if task != nil {
            anotherPass = true
            return
        }

        guard !manager.pendingProgressRecords.isEmpty else { return }
        let generation = generation
        task = Task { [weak self] in
            guard let self else { return }
            repeat {
                anotherPass = false
                for record in manager.pendingProgressRecords {
                    guard !Task.isCancelled, self.generation == generation,
                          record.account == account, let playedAt = record.lastPlayedAt else { break }
                    do {
                        try await service.syncDownloadProgress(record)
                        guard !Task.isCancelled, self.generation == generation else { break }
                        manager.markProgressSynced(id: record.id, playedAt: playedAt)
                    } catch {
                        // No network, invalid session or a server error.
                        // Keep every unacknowledged record for the next flush.
                        anotherPass = false
                        break
                    }
                }
            } while anotherPass && !Task.isCancelled && self.generation == generation
            if self.generation == generation { task = nil }
        }
    }

    public func stop() {
        generation = UUID()
        task?.cancel()
        task = nil
        account = nil
        anotherPass = false
    }
}
