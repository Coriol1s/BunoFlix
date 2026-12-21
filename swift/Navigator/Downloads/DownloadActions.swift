#if os(iOS)
import NavigatorKit
import SwiftUI

// parity: downloads.background
extension AppModel {
    /// The signed-in account that owns local downloads, or nil when signed out.
    var downloadAccount: DownloadAccount? { service?.downloadAccount }
}

extension DownloadManager {
    /// The records the signed-in account can see, or every sample while
    /// the preview library is on.
    func records(for account: DownloadAccount?) -> [DownloadRecord] {
        if isPreviewing { return records }
        guard let account else { return [] }
        return records.filter { $0.account == account }
    }

    /// The record a title's controls show. When several versions of one
    /// title are saved, the one that needs attention wins: an active
    /// transfer, then a paused or failed one, then a ready file.
    func record(forItem itemID: String, account: DownloadAccount?) -> DownloadRecord? {
        records(for: account)
            .filter { $0.item.id == itemID }
            .min { $0.state.displayOrder < $1.state.displayOrder }
    }

    /// Resolves the authorized file and adds it to the queue. A nil source
    /// takes the server's default version.
    func start(_ item: MediaItem, sourceID: String?, service: JellyfinService,
               metadata: MetadataClient? = nil) async throws {
        let plan = try await service.downloadPlan(for: item, mediaSourceID: sourceID, metadata: metadata)
        try enqueue(plan)
    }

    /// Resumes or retries with a freshly signed request. A sample in the
    /// preview library needs no server.
    func resume(_ record: DownloadRecord, service: JellyfinService?) async throws {
        if isPreviewing { return try resume(record.id, request: URLRequest(url: record.account.server)) }
        guard let service else { throw DownloadResumeError.signedOut }
        let request = try await service.downloadRequest(for: record)
        try resume(record.id, request: request)
    }
}

enum DownloadResumeError: LocalizedError {
    case signedOut

    var errorDescription: String? { "Sign in to Jellyfin to resume this download." }
}

extension DownloadState {
    /// Sort order for the record a title shows.
    var displayOrder: Int {
        switch self {
        case .transferring: 0
        case .queued: 1
        case .waiting: 2
        case .paused: 3
        case .failed: 4
        case .ready: 5
        }
    }
}

/// Plays one success haptic, or one failure haptic, and tells VoiceOver, when a download finishes
/// while the app is open, wherever you are in it. Rings on screen show the
/// visual side.
/// It lives in its own view so progress updates redraw only this.
struct DownloadFinishHaptic: View {
    @Environment(AppModel.self) private var app
    @Environment(DownloadManager.self) private var downloads
    @Environment(HapticsService.self) private var haptics

    var body: some View {
        let records = downloads.records(for: app.downloadAccount)
        let pending = Set(records.filter { $0.state != .ready }.map(\.id))
        let failed = Set(records.filter { $0.state == .failed }.map(\.id))
        Color.clear
            // a failed download stays in `pending`, so its own set tells when
            // one new file fails. a retry that fails again counts as new
            .onChange(of: failed) { old, new in
                guard !new.subtracting(old).isEmpty else { return }
                haptics.play(.failure)
            }
            .onChange(of: pending) { old, new in
                let finished = old.subtracting(new)
                let ready = records.filter { finished.contains($0.id) && $0.state == .ready }
                guard let first = ready.first else { return }
                haptics.play(.success)
                AccessibilityNotification.Announcement(ready.count == 1
                    ? "\(first.item.name) downloaded"
                    : "\(ready.count) downloads finished").post()
            }
            .accessibilityHidden(true)
    }
}

/// What tapping a ring does for a record in its current state.
enum DownloadRingAction {
    case pause
    case resume
    case play

    init(_ record: DownloadRecord, canResume: Bool) {
        switch record.state {
        case .ready: self = .play
        case .transferring, .queued: self = .pause
        case .waiting: self = canResume ? .resume : .pause
        case .paused, .failed: self = .resume
        }
    }

    func title(for record: DownloadRecord) -> String {
        switch self {
        case .pause: "Pause download"
        case .resume: record.state == .failed ? "Retry download" : "Resume download"
        case .play: record.isPlayed || record.positionSeconds == 0 ? "Play offline" : "Resume offline"
        }
    }
}
#endif
