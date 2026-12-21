import CryptoKit
import Foundation
import Observation

/// The app-level owner of a native file transfer session and offline library.
///
/// The background daemon carries the media bytes. The main actor owns only
/// metadata, scheduling and short file operations. The session delegate uses
/// the main operation queue so transaction and callback order are explicit.
@MainActor
@Observable
public final class DownloadManager {
    public static let sessionIdentifier = "app.navigator.apple.downloads.v1"
    public static let shared = DownloadManager()

    private let storage: DownloadStorage
    @ObservationIgnored private let configuration: URLSessionConfiguration
    @ObservationIgnored private let delegate: DownloadSessionDelegate
    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private var sidecarSession: URLSession?
    @ObservationIgnored private var tasks: [UUID: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var requests: [UUID: URLRequest] = [:]
    @ObservationIgnored private var sidecarTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var activationResolved = false
    @ObservationIgnored private var resumedAttempts: Set<DownloadAttempt> = []
    @ObservationIgnored private var retryTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var progressSamples: [UUID: ProgressSample] = [:]
    @ObservationIgnored private var backgroundCompletions: [() -> Void] = []
    @ObservationIgnored private var lastProgressSave = Date.distantPast
    @ObservationIgnored private var storageAvailable = true
    private var allRecords: [UUID: DownloadRecord] = [:]
    private var account: DownloadAccount?
    /// Sample records that stand in for the library while `isPreviewing`.
    /// They live in memory only and are never saved.
    private var previewRecords: [UUID: DownloadRecord] = [:]
    @ObservationIgnored private var previewArtwork: [UUID: [DownloadArtwork: URL]] = [:]
    @ObservationIgnored private var previewTicker: Task<Void, Never>?
    /// True while sample records replace the library, for design review.
    public private(set) var isPreviewing = false

    /// Current account only. Hidden records retain their own local playback state.
    public var records: [DownloadRecord] {
        if isPreviewing { return previewRecords.values.sorted { $0.createdAt > $1.createdAt } }
        guard let account else { return [] }
        return allRecords.values.filter { $0.account == account }.sorted { $0.createdAt > $1.createdAt }
    }

    private struct ProgressSample {
        let date: Date
        let bytes: Int64
    }

    public init(directory: URL? = nil, configuration: URLSessionConfiguration? = nil) {
        let root = directory ?? URL.applicationSupportDirectory.appending(path: "Navigator/Downloads", directoryHint: .isDirectory)
        storage = DownloadStorage(root: root)
        if let configuration {
            self.configuration = configuration
        } else {
            #if os(iOS)
            self.configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
            self.configuration.sessionSendsLaunchEvents = true
            self.configuration.isDiscretionary = false
            #else
            // macOS package tests can inject a foreground session; tvOS has no download UI.
            self.configuration = URLSessionConfiguration.default
            #endif
            // BunoFlix: Settings > Downloads can allow mobile data (read at launch).
            let cellular = UserDefaults.standard.bool(forKey: "bunoflix.downloads.cellular")
            self.configuration.allowsCellularAccess = cellular
            self.configuration.allowsExpensiveNetworkAccess = cellular
            self.configuration.allowsConstrainedNetworkAccess = false
            self.configuration.waitsForConnectivity = true
            self.configuration.httpMaximumConnectionsPerHost = 2
            self.configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.configuration.timeoutIntervalForRequest = 120
            self.configuration.timeoutIntervalForResource = 7 * 24 * 60 * 60
        }
        // Server authorization travels explicitly in its header. Do not let
        // the shared cookie or credential stores add it to provider requests.
        self.configuration.httpShouldSetCookies = false
        self.configuration.httpCookieStorage = nil
        self.configuration.httpCookieAcceptPolicy = .never
        self.configuration.urlCredentialStorage = nil
        delegate = DownloadSessionDelegate()
        delegate.manager = self
        do {
            try storage.prepare()
            for var record in try storage.load() {
                record.bytesPerSecond = 0
                allRecords[record.id] = record
                recoverFile(for: record.id)
            }
            try persist()
            // A crash after committing a deletion but before removing its
            // files can leave a UUID folder with no record.
            try? storage.removeOrphans(keeping: Set(allRecords.keys))
        } catch {
            // Never replace an unreadable manifest with an empty library.
            storageAvailable = false
        }
        #if !os(tvOS)
        if storageAvailable { attachSession() }
        #endif
    }

    /// Cancel the previous account's actively scheduled work, but keep its
    /// records and files private until the same account signs in again.
    public func activate(account nextAccount: DownloadAccount?) {
        guard nextAccount != account || !activationResolved else { return }
        activationResolved = true
        account = nextAccount
        // On a cold launch, restoration may discover a different account
        // from the account that originally scheduled the daemon tasks.
        let inactiveIDs = allRecords.values.filter { $0.account != nextAccount }.map(\.id)
        for id in inactiveIDs {
            sidecarTasks.removeValue(forKey: id)?.cancel()
            if allRecords[id]?.state.acceptsTransferEvents == true { pauseTransfer(id) }
            requests.removeValue(forKey: id)
        }
    }

    public func enqueue(_ plan: JellyfinDownloadPlan) throws {
        try requireStorage()
        guard account == plan.account else { throw DownloadError.accountMismatch }
        guard DownloadValidation.isValidRequest(plan.request, account: plan.account, sourceID: plan.mediaSourceID,
                                                delivery: plan.delivery),
              plan.delivery == .serverFile || (plan.expectedBytes ?? 0) > 0 else {
            throw DownloadError.invalidRequest
        }
        guard !allRecords.values.contains(where: {
            $0.account == plan.account && $0.item.id == plan.item.id && $0.mediaSourceID == plan.mediaSourceID
        }) else { throw DownloadError.alreadyDownloaded }
        let record = DownloadRecord(plan: plan)
        try checkSpace(adding: record.expectedBytes)
        try storage.prepareRecord(record.id)
        allRecords[record.id] = record
        do {
            try persist()
            try start(record.id, request: plan.request, permitResume: false)
        } catch {
            allRecords.removeValue(forKey: record.id)
            requests.removeValue(forKey: record.id)
            try? persist()
            try? storage.removeRecord(record.id)
            throw error
        }
        fetchSidecars(for: record.id, plan: plan)
    }

    public func pause(_ id: UUID) {
        if isPreviewing { return setPreviewState(id, .paused) }
        guard ownRecord(id) != nil else { return }
        pauseTransfer(id)
    }

    private func pauseTransfer(_ id: UUID) {
        guard var record = allRecords[id], record.state.acceptsTransferEvents else { return }
        retryTasks.removeValue(forKey: id)?.cancel()
        record.state = .paused
        record.errorMessage = nil
        record.bytesPerSecond = 0
        allRecords[id] = record
        saveBestEffort()
        if let task = tasks.removeValue(forKey: id), let generation = record.attempt {
            record.receivedBytes = max(record.receivedBytes, task.countOfBytesReceived)
            allRecords[id] = record
            resumedAttempts.remove(DownloadAttempt(id: id, generation: generation))
            task.cancel(byProducingResumeData: { [weak self] data in
                Task { @MainActor in self?.capturePauseData(data, id: id, generation: generation) }
            })
        }
        requests.removeValue(forKey: id)
        progressSamples.removeValue(forKey: id)
    }

    public func canResume(_ id: UUID) -> Bool {
        if isPreviewing { return previewRecords[id].map { $0.state == .paused || $0.state == .failed } ?? false }
        guard let record = ownRecord(id), tasks[id] == nil, retryTasks[id] == nil else { return false }
        return record.state == .paused || record.state == .failed || record.state == .waiting
    }

    public func resume(_ id: UUID, request: URLRequest) throws {
        if isPreviewing { return setPreviewState(id, .transferring) }
        try requireStorage()
        guard var record = ownRecord(id) else { throw DownloadError.notFound }
        guard record.state == .paused || record.state == .waiting || record.state == .failed,
              tasks[id] == nil else { throw DownloadError.invalidState }
        guard DownloadValidation.isValidRequest(request, account: record.account, sourceID: record.mediaSourceID,
                                                delivery: record.delivery) else {
            throw DownloadError.invalidRequest
        }
        retryTasks.removeValue(forKey: id)?.cancel()
        record.retryCount = 0
        allRecords[id] = record
        try start(id, request: request, permitResume: true)
    }

    public func remove(_ id: UUID) {
        if isPreviewing {
            previewRecords.removeValue(forKey: id)
            previewArtwork.removeValue(forKey: id)
            return
        }
        guard let record = ownRecord(id) else { return }
        // Invalidate the generation in persistent storage first. A delayed
        // completion event must never recreate the deleted record.
        allRecords.removeValue(forKey: id)
        do {
            try persist()
        } catch {
            allRecords[id] = record
            return
        }
        tasks.removeValue(forKey: id)?.cancel()
        retryTasks.removeValue(forKey: id)?.cancel()
        sidecarTasks.removeValue(forKey: id)?.cancel()
        requests.removeValue(forKey: id)
        progressSamples.removeValue(forKey: id)
        try? storage.removeRecord(id)
    }

    public func localURL(for id: UUID) -> URL? {
        guard let record = ownRecord(id), record.state == .ready else { return nil }
        let url = storage.mediaURL(record)
        guard let size = storage.fileSize(at: url), size > 0,
              record.expectedBytes == nil || record.expectedBytes == size,
              size == record.receivedBytes else { return nil }
        return url
    }

    /// The saved poster.
    public func artworkURL(for id: UUID) -> URL? {
        artworkURL(for: id, kind: .poster)
    }

    /// A saved artwork file, or nil when it was not saved.
    public func artworkURL(for id: UUID, kind: DownloadArtwork) -> URL? {
        if isPreviewing { return previewArtwork[id]?[kind] }
        guard let record = ownRecord(id) else { return nil }
        let saved = kind == .poster ? record.posterAvailable : record.artwork?.contains(kind) == true
        guard saved else { return nil }
        let url = storage.artworkURL(record, kind: kind)
        return storage.fileSize(at: url).map { $0 > 0 } == true ? url : nil
    }

    public func localPlaybackSession(for id: UUID) -> PlaybackSession? {
        guard let record = ownRecord(id), let url = localURL(for: id) else { return nil }
        let subtitles: [ExternalSubtitle] = record.subtitles.compactMap {
            let url = storage.subtitleURL(record, index: $0.streamIndex)
            guard storage.fileSize(at: url).map({ $0 > 0 }) == true else { return nil }
            return ExternalSubtitle(streamIndex: $0.streamIndex, url: url, language: $0.language,
                                    title: $0.title, codec: $0.codec, isForced: $0.isForced,
                                    isDefault: $0.isDefault)
        }
        return PlaybackSession(itemID: record.item.id, mediaSourceID: record.mediaSourceID,
                               playSessionID: nil, url: url, method: .directPlay,
                               startSeconds: record.isPlayed ? 0 : record.positionSeconds,
                               durationSeconds: record.durationSeconds, container: record.container,
                               streams: record.streams, externalSubtitles: subtitles,
                               secondarySubtitleURLs: SecondarySubtitle.vttURLs(subtitles), chapters: record.chapters,
                               technicalLine: record.technicalLine, hasSegments: false)
    }

    public func saveProgress(id: UUID, position: Double, played: Bool) {
        guard var record = ownRecord(id), record.state == .ready, position.isFinite else { return }
        record.positionSeconds = max(0, min(position, record.durationSeconds ?? position))
        guard record.positionSeconds != allRecords[id]?.positionSeconds || record.isPlayed != played else { return }
        record.isPlayed = played
        record.lastPlayedAt = Date()
        allRecords[id] = record
        saveBestEffort()
    }

    /// Only unacknowledged progress for the active account.
    public var pendingProgressRecords: [DownloadRecord] {
        records.filter { record in
            guard let date = record.lastPlayedAt else { return false }
            return record.progressSyncedAt.map { $0 < date } ?? true
        }.sorted { ($0.lastPlayedAt ?? .distantPast) < ($1.lastPlayedAt ?? .distantPast) }
    }

    public func markProgressSynced(id: UUID, playedAt: Date) {
        guard var record = ownRecord(id), record.lastPlayedAt == playedAt else { return }
        record.progressSyncedAt = playedAt
        allRecords[id] = record
        saveBestEffort()
    }

    /// Used by the app delegate when iOS wakes the app for a background session.
    public func handleBackgroundEvents(identifier: String, completion: @escaping () -> Void) {
        guard identifier == configuration.identifier, storageAvailable else {
            completion()
            return
        }
        backgroundCompletions.append(completion)
        attachSession()
    }

    // MARK: Session setup and recovery

    private func attachSession() {
        guard session == nil, storageAvailable else { return }
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: .main)
        self.session = session
        // Snapshot the generation before requesting the native tasks. New
        // jobs created while the daemon replies cannot be marked missing.
        let attempts = allRecords.values.compactMap { record in
            record.attempt.map { DownloadAttempt(id: record.id, generation: $0) }
        }
        session.getAllTasks { [weak self] existing in
            Task { @MainActor in
                self?.reconcile(existing, attempts: attempts)
            }
        }
    }

    private func reconcile(_ existing: [URLSessionTask], attempts: [DownloadAttempt]) {
        for task in existing {
            guard let task = task as? URLSessionDownloadTask,
                  let attempt = DownloadAttempt(task.taskDescription),
                  let record = allRecords[attempt.id], record.attempt == attempt.generation else {
                task.cancel()
                continue
            }
            if record.state == .paused || (activationResolved && record.account != account) {
                if let current = tasks[record.id], current.taskIdentifier != task.taskIdentifier {
                    task.cancel()
                } else {
                    task.cancel(byProducingResumeData: { [weak self] data in
                        Task { @MainActor in self?.capturePauseData(data, id: record.id, generation: attempt.generation) }
                    })
                }
                continue
            }
            guard record.state.acceptsTransferEvents else {
                task.cancel()
                continue
            }
            if let current = tasks[attempt.id], current.taskIdentifier != task.taskIdentifier {
                // Keep the already-authoritative task, not a stale duplicate.
                task.cancel()
                continue
            }
            tasks[attempt.id] = task
            if task.state == .suspended {
                task.resume()
            }
            var adopted = record
            adopted.state = .transferring
            adopted.receivedBytes = max(0, task.countOfBytesReceived)
            adopted.bytesPerSecond = 0
            adopted.errorMessage = nil
            allRecords[record.id] = adopted
        }
        for attempt in attempts {
            guard var record = allRecords[attempt.id], record.attempt == attempt.generation,
                  record.state.acceptsTransferEvents, tasks[record.id] == nil else { continue }
            recoverFile(for: record.id)
            record = allRecords[record.id] ?? record
            if record.state.acceptsTransferEvents {
                // Keep the attempt. A pending daemon completion may arrive
                // after this snapshot and still needs to be accepted.
                record.state = .waiting
                record.errorMessage = "Resume to continue the download."
                record.bytesPerSecond = 0
                allRecords[record.id] = record
            }
        }
        saveBestEffort()
    }

    private func recoverFile(for id: UUID) {
        guard var record = allRecords[id] else { return }
        let url = storage.mediaURL(record)
        if let size = storage.fileSize(at: url), size > 0,
           record.expectedBytes == nil || size == record.expectedBytes,
           record.attempt != nil || record.state == .ready {
            // Only validated successful delegate events publish to this path.
            record.receivedBytes = size
            record.state = .ready
            record.errorMessage = nil
            record.attempt = nil
            record.credentialDigest = nil
            try? storage.storeResume(nil, for: record)
        } else if record.state == .queued, record.attempt == nil {
            record.state = .waiting
            record.errorMessage = "Resume to continue the download."
        } else if record.state == .ready {
            record.state = .failed
            record.receivedBytes = 0
            record.errorMessage = "The saved video file is missing or incomplete."
        }
        allRecords[id] = record
    }

    // MARK: Transfer lifecycle

    private func start(_ id: UUID, request: URLRequest, permitResume: Bool) throws {
        guard var record = ownRecord(id) else { throw DownloadError.notFound }
        attachSession()
        guard let session else { throw DownloadError.unavailableStorage }
        let original = record
        let digest = Self.credentialDigest(request)
        let resumeData = permitResume && record.credentialDigest == digest ? storage.loadResume(record) : nil
        // The daemon can discard its partial file at any time. Reserve the
        // full resource in case the opaque resume request restarts the GET.
        try checkSpace(adding: record.expectedBytes, excluding: record.id)
        let attempt = DownloadAttempt(id: record.id, generation: UUID())
        record.attempt = attempt.generation
        record.credentialDigest = digest
        record.state = .transferring
        record.errorMessage = nil
        record.bytesPerSecond = 0
        var request = request
        request.httpShouldHandleCookies = false
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if resumeData == nil {
            try storage.storeResume(nil, for: record)
            record.receivedBytes = 0
        }
        allRecords[id] = record
        do {
            // Durable generation mapping must exist before task.resume().
            try persist()
        } catch {
            allRecords[id] = original
            throw error
        }
        let task: URLSessionDownloadTask
        if let resumeData {
            task = session.downloadTask(withResumeData: resumeData)
            resumedAttempts.insert(attempt)
        } else {
            task = session.downloadTask(with: request)
        }
        if let expectedBytes = record.expectedBytes {
            task.countOfBytesClientExpectsToReceive = max(0, expectedBytes - record.receivedBytes)
        }
        task.taskDescription = attempt.description
        tasks[id] = task
        requests[id] = request
        progressSamples[id] = nil
        task.resume()
    }

    static func credentialDigest(_ request: URLRequest) -> String {
        // The opaque resume blob can contain the previous request. A changed
        // server token or signed provider URL invalidates it. Only this hash,
        // not the header or provider URL, enters our durable manifest.
        let header = request.value(forHTTPHeaderField: "Authorization") ?? ""
        let identity = (request.url?.absoluteString ?? "") + "\n" + header
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func capturePauseData(_ data: Data?, id: UUID, generation: UUID) {
        guard let record = allRecords[id], record.attempt == generation, record.state == .paused,
              let data, !data.isEmpty else { return }
        do {
            try storage.storeResume(data, for: record)
        } catch {
            try? storage.storeResume(nil, for: record)
        }
    }

    fileprivate func didWrite(_ task: URLSessionDownloadTask, written: Int64, expected: Int64) {
        guard let attempt = DownloadAttempt(task.taskDescription),
              var record = allRecords[attempt.id], record.attempt == attempt.generation,
              record.state.acceptsTransferEvents else { return }
        let now = Date()
        let old = progressSamples[record.id]
        if let old, now.timeIntervalSince(old.date) < 0.5 { return }
        if let old, written >= old.bytes {
            record.bytesPerSecond = Double(written - old.bytes) / max(0.001, now.timeIntervalSince(old.date))
        }
        record.receivedBytes = max(0, written)
        // A server-reported length is only an estimate; preserve the selected
        // version's known size. Final validation checks the actual response.
        if record.expectedBytes == nil, let response = task.response as? HTTPURLResponse {
            if response.statusCode == 200, expected > 0 {
                record.expectedBytes = expected
            } else if response.statusCode == 206,
                      let range = response.value(forHTTPHeaderField: "Content-Range"),
                      let total = range.split(separator: "/").last.flatMap({ Int64($0) }), total > 0 {
                record.expectedBytes = total
            }
        }
        record.state = .transferring
        record.errorMessage = nil
        progressSamples[record.id] = ProgressSample(date: now, bytes: written)
        allRecords[record.id] = record
        if now.timeIntervalSince(lastProgressSave) > 3 {
            lastProgressSave = now
            saveBestEffort()
        }
    }

    fileprivate func didWait(_ task: URLSessionTask) {
        guard let attempt = DownloadAttempt(task.taskDescription), var record = allRecords[attempt.id],
              record.attempt == attempt.generation, record.state.acceptsTransferEvents else { return }
        record.state = .waiting
        record.errorMessage = "Waiting for Wi-Fi or network access."
        record.bytesPerSecond = 0
        allRecords[record.id] = record
        saveBestEffort()
    }

    fileprivate func didFinish(_ task: URLSessionDownloadTask, location: URL) {
        guard let attempt = DownloadAttempt(task.taskDescription), var record = allRecords[attempt.id],
              record.attempt == attempt.generation, record.state.acceptsTransferEvents else { return }
        do {
            guard let size = storage.fileSize(at: location),
                  let url = task.response?.url,
                  DownloadValidation.isValidResponseURL(url, account: record.account, delivery: record.delivery),
                  record.delivery == .serverFile || (record.expectedBytes ?? 0) > 0 else {
                throw DownloadError.invalidResponse
            }
            try DownloadValidation.validate(response: task.response, fileSize: size,
                                            expectedBytes: record.expectedBytes, delivery: record.delivery)
            try storage.prepareRecord(record.id)
            // Move before the delegate returns. Only a validated response is
            // published to this path; that makes a crash before persist recoverable.
            try storage.publish(location, to: storage.mediaURL(record))
            record.state = .ready
            record.receivedBytes = size
            record.expectedBytes = size
            record.bytesPerSecond = 0
            record.attempt = nil
            record.credentialDigest = nil
            record.errorMessage = nil
            allRecords[record.id] = record
            resumedAttempts.remove(attempt)
            try? storage.storeResume(nil, for: record)
            saveBestEffort()
            finishTracking(record.id)
        } catch let error as DownloadError {
            resumedAttempts.remove(attempt)
            try? storage.storeResume(nil, for: record)
            let status = (task.response as? HTTPURLResponse)?.statusCode
            let retry = status == 429 || (status.map { (500...599).contains($0) } ?? false)
            fail(record, error: error.localizedDescription, retryable: retry,
                 retryAfter: (task.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After"))
        } catch {
            resumedAttempts.remove(attempt)
            fail(record, error: DownloadError.unavailableStorage.localizedDescription, retryable: false)
        }
    }

    fileprivate func didComplete(_ task: URLSessionTask, error: Error?) {
        guard let attempt = DownloadAttempt(task.taskDescription), let record = allRecords[attempt.id],
              record.attempt == attempt.generation else { return }
        let wasResuming = resumedAttempts.remove(attempt) != nil
        let nsError = error as NSError?
        if record.state == .paused {
            capturePauseData(nsError?.userInfo[NSURLSessionDownloadTaskResumeData] as? Data,
                             id: record.id, generation: attempt.generation)
            return
        }
        // didFinish marked successful or HTTP-failed jobs before this callback.
        guard record.state.acceptsTransferEvents, retryTasks[record.id] == nil else { return }
        if let data = nsError?.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            try? storage.storeResume(data, for: record)
        } else {
            try? storage.storeResume(nil, for: record)
        }
        let urlCode = (error as? URLError)?.code
        let temporary: Set<URLError.Code> = [.networkConnectionLost, .timedOut, .notConnectedToInternet,
                                              .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
                                              .resourceUnavailable, .cannotDecodeRawData]
        let suspended = nsError?.userInfo[NSURLErrorBackgroundTaskCancelledReasonKey] != nil
        if suspended || urlCode == .cancelled {
            var paused = record
            paused.state = .paused
            paused.errorMessage = "Resume to continue the download."
            paused.bytesPerSecond = 0
            allRecords[record.id] = paused
            saveBestEffort()
            finishTracking(record.id)
            return
        }
        // A stale/unusable resume blob has no data in the next attempt. Retry
        // using the fresh authorized GET rather than parsing the opaque blob.
        let transientNetworkError = urlCode.map { temporary.contains($0) } == true
        if wasResuming && !transientNetworkError { try? storage.storeResume(nil, for: record) }
        let retryable = transientNetworkError || (error != nil && wasResuming)
        fail(record, error: "The download did not finish. Try again.", retryable: retryable)
    }

    private func fail(_ record: DownloadRecord, error: String, retryable: Bool, retryAfter: String? = nil) {
        var updated = record
        updated.bytesPerSecond = 0
        updated.errorMessage = error
        tasks[record.id] = nil
        progressSamples[record.id] = nil
        let serverDelay = Self.retryDelay(retryAfter) ?? 0
        if retryable, updated.retryCount < 3, serverDelay <= 24 * 60 * 60,
           let request = requests[record.id],
           account == record.account, let generation = record.attempt {
            updated.state = .waiting
            updated.retryCount += 1
            allRecords[record.id] = updated
            saveBestEffort()
            let delay = max(Double(1 << updated.retryCount) + Double.random(in: 0...0.5),
                            serverDelay)
            retryTasks[record.id] = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self, self.ownRecord(record.id)?.attempt == generation,
                      self.ownRecord(record.id)?.state == .waiting else { return }
                self.retryTasks[record.id] = nil
                do {
                    try self.start(record.id, request: request, permitResume: true)
                } catch {
                    if var failed = self.ownRecord(record.id) {
                        failed.state = .failed
                        failed.errorMessage = "The download could not restart."
                        self.allRecords[record.id] = failed
                        self.saveBestEffort()
                        self.finishTracking(record.id)
                    }
                }
            }
            return
        }
        updated.state = .failed
        allRecords[record.id] = updated
        saveBestEffort()
        finishTracking(record.id)
    }

    private static func retryDelay(_ header: String?) -> Double? {
        guard let header else { return nil }
        if let seconds = Double(header), seconds.isFinite { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: header).map { max(0, $0.timeIntervalSinceNow) }
    }

    private func finishTracking(_ id: UUID) {
        tasks[id] = nil
        requests[id] = nil
        retryTasks.removeValue(forKey: id)?.cancel()
        progressSamples[id] = nil
    }

    fileprivate func redirectRequest(for task: URLSessionTask, request: URLRequest) -> URLRequest? {
        if let attempt = DownloadAttempt(task.taskDescription) {
            guard let record = allRecords[attempt.id], record.attempt == attempt.generation,
                  record.state.acceptsTransferEvents else { return nil }
            if record.delivery == .authorizedRemote {
                guard DownloadValidation.isAuthorizedRemoteRequest(request, allowRange: true) else { return nil }
                var sanitized = request
                sanitized.httpShouldHandleCookies = false
                return sanitized
            }
        }
        // Original Jellyfin and metadata requests may only redirect within
        // the same server origin. Never forward server authorization elsewhere.
        guard let origin = task.originalRequest?.url, let next = request.url,
              DownloadValidation.sameOrigin(origin, next) else { return nil }
        return request
    }

    fileprivate func backgroundEventsFinished() {
        saveBestEffort()
        let completions = backgroundCompletions
        backgroundCompletions.removeAll()
        completions.forEach { $0() }
    }

    // MARK: Preview library

    /// Replaces the library with sample records, for design review and
    /// screenshots without a server. Samples are never saved, have no
    /// media file and draw their artwork from the given URLs. Transfers
    /// advance on their own, so rings fill and finish.
    public func showPreview(_ samples: [DownloadPreviewSample]) {
        previewRecords = [:]
        previewArtwork = [:]
        let account = DownloadPreviewSample.account
        for (index, sample) in samples.enumerated() {
            let plan = JellyfinDownloadPlan(
                account: account, item: sample.item, mediaSourceID: sample.item.id, container: "mkv",
                technicalLine: sample.technicalLine, versionTitle: sample.versionTitle,
                expectedBytes: sample.expectedBytes, durationSeconds: sample.durationSeconds,
                streams: [], chapters: [], request: URLRequest(url: account.server)
            )
            var record = DownloadRecord(plan: plan, createdAt: Date(timeIntervalSinceNow: Double(index - samples.count)))
            record.state = sample.state
            record.receivedBytes = Int64(Double(sample.expectedBytes) * min(1, max(0, sample.received)))
            record.bytesPerSecond = sample.state == .transferring ? sample.bytesPerSecond : 0
            record.positionSeconds = (sample.durationSeconds ?? 0) * min(1, max(0, sample.watched))
            record.isPlayed = sample.isPlayed
            record.errorMessage = sample.state == .failed ? "The server stopped responding. Try again." : nil
            previewRecords[record.id] = record
            previewArtwork[record.id] = sample.artwork
        }
        isPreviewing = true
        previewTicker?.cancel()
        previewTicker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                self?.advancePreview(by: 0.5)
            }
        }
    }

    /// Moves sample transfers forward. A finished transfer starts the next
    /// queued sample.
    func advancePreview(by seconds: Double) {
        for (id, var record) in previewRecords where record.state == .transferring {
            let expected = record.expectedBytes ?? 0
            record.receivedBytes = min(expected, record.receivedBytes + Int64(record.bytesPerSecond * seconds))
            if record.receivedBytes >= expected {
                record.state = .ready
                record.bytesPerSecond = 0
            }
            previewRecords[id] = record
        }
        if !previewRecords.values.contains(where: { $0.state == .transferring }),
           let next = previewRecords.values.filter({ $0.state == .queued }).min(by: { $0.createdAt < $1.createdAt }) {
            setPreviewState(next.id, .transferring)
        }
    }

    private func setPreviewState(_ id: UUID, _ state: DownloadState) {
        guard var record = previewRecords[id] else { return }
        record.state = state
        record.errorMessage = nil
        let expected = Double(record.expectedBytes ?? 0)
        // About two minutes for a whole file, so a demo ring visibly moves.
        record.bytesPerSecond = state == .transferring ? max(1, expected / 120) : 0
        previewRecords[id] = record
    }

    // MARK: Optional metadata assets

    private func fetchSidecars(for id: UUID, plan: JellyfinDownloadPlan) {
        guard !plan.artworkRequests.isEmpty || !plan.subtitleRequests.isEmpty else { return }
        if sidecarSession == nil {
            let config = URLSessionConfiguration.ephemeral
            config.allowsCellularAccess = configuration.allowsCellularAccess
            config.allowsExpensiveNetworkAccess = configuration.allowsExpensiveNetworkAccess
            config.allowsConstrainedNetworkAccess = configuration.allowsConstrainedNetworkAccess
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.httpCookieAcceptPolicy = .never
            config.urlCredentialStorage = nil
            config.timeoutIntervalForResource = 60
            if let protocolClasses = configuration.protocolClasses {
                config.protocolClasses = protocolClasses
            }
            sidecarSession = URLSession(configuration: config, delegate: delegate, delegateQueue: .main)
        }
        guard let sidecarSession else { return }
        sidecarTasks[id] = Task { [weak self] in
            // Sequential subtitle requests avoid Jellyfin's concurrent
            // extraction edge cases. Media transfer does not wait for them.
            defer { self?.sidecarTasks[id] = nil }
            // The poster first: Downloads shows it while the rest arrive.
            for kind in DownloadArtwork.allCases {
                guard !Task.isCancelled, self?.ownRecord(id) != nil else { return }
                guard var request = plan.artworkRequests[kind],
                      Self.isAllowedArtworkRequest(request, server: plan.account.server) else { continue }
                request.httpShouldHandleCookies = false
                guard let data = await Self.sidecarData(session: sidecarSession, request: request, limit: 4 * 1024 * 1024),
                      !Task.isCancelled, Self.isImage(data), let self, var record = self.ownRecord(id) else { continue }
                do {
                    try self.storage.storeSidecar(data, at: self.storage.artworkURL(record, kind: kind))
                    if kind == .poster {
                        record.posterAvailable = true
                    } else {
                        record.artwork = (record.artwork ?? []).union([kind])
                    }
                    self.allRecords[id] = record
                    self.saveBestEffort()
                } catch {}
            }
            for subtitle in plan.subtitleRequests {
                guard !Task.isCancelled, self?.ownRecord(id) != nil else { return }
                guard let origin = subtitle.request.url, DownloadValidation.sameOrigin(plan.account.server, origin),
                      let data = await Self.sidecarData(session: sidecarSession, request: subtitle.request, limit: 4 * 1024 * 1024),
                      !Task.isCancelled, Self.isWebVTT(data), let self, var record = self.ownRecord(id) else { continue }
                do {
                    try self.storage.storeSidecar(data, at: self.storage.subtitleURL(record, index: subtitle.streamIndex))
                    record.subtitles.removeAll { $0.streamIndex == subtitle.streamIndex }
                    record.subtitles.append(SavedDownloadSubtitle(streamIndex: subtitle.streamIndex, language: subtitle.language,
                                                                  title: subtitle.title, codec: subtitle.codec,
                                                                  isForced: subtitle.isForced, isDefault: subtitle.isDefault))
                    self.allRecords[id] = record
                    self.saveBestEffort()
                } catch {}
            }
        }
    }

    /// Artwork may come from the signed-in Jellyfin server or from a
    /// credential-free public HTTPS metadata host (TMDB, Metahub). Never allow
    /// Authorization or other credentials on off-origin requests.
    nonisolated static func isAllowedArtworkRequest(_ request: URLRequest, server: URL) -> Bool {
        guard let origin = request.url else { return false }
        if DownloadValidation.sameOrigin(server, origin) { return true }
        guard let components = URLComponents(url: origin, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.host?.isEmpty == false,
              components.user == nil, components.password == nil, components.fragment == nil,
              request.httpMethod == nil || request.httpMethod == "GET" else {
            return false
        }
        let forbiddenHeaders = Set(["authorization", "cookie", "proxy-authorization",
                                    "x-emby-token", "x-mediabrowser-token"])
        return (request.allHTTPHeaderFields ?? [:]).keys.allSatisfy {
            !forbiddenHeaders.contains($0.lowercased())
        }
    }

    @concurrent
    private static func sidecarData(session: URLSession, request: URLRequest, limit: Int) async -> Data? {
        // Stream small metadata responses with a hard upper bound, never
        // hold an unbounded response in memory.
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let origin = request.url, let final = http.url,
                  DownloadValidation.sameOrigin(origin, final),
                  http.expectedContentLength <= Int64(limit) else { return nil }
            var data = Data()
            data.reserveCapacity(min(limit, max(0, Int(http.expectedContentLength))))
            for try await byte in bytes {
                guard data.count < limit else { return nil }
                data.append(byte)
            }
            return data.isEmpty ? nil : data
        } catch {
            return nil
        }
    }

    private static func isWebVTT(_ data: Data) -> Bool {
        data.starts(with: "WEBVTT".utf8) || data.starts(with: [0xef, 0xbb, 0xbf] + Array("WEBVTT".utf8))
    }

    private static func isImage(_ data: Data) -> Bool {
        data.starts(with: [0xff, 0xd8, 0xff]) || // JPEG
        data.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) || // PNG
        data.starts(with: "GIF8".utf8) ||
        (data.starts(with: "RIFF".utf8) && data.dropFirst(8).starts(with: "WEBP".utf8))
    }

    // MARK: Durable metadata and disk admission

    private func ownRecord(_ id: UUID) -> DownloadRecord? {
        guard let account, let record = allRecords[id], record.account == account else { return nil }
        return record
    }

    private func requireStorage() throws {
        guard storageAvailable else { throw DownloadError.unavailableStorage }
    }

    private func persist() throws {
        try storage.save(allRecords.values.sorted { $0.createdAt < $1.createdAt })
    }

    private func saveBestEffort() {
        // Keep the record in memory on a transient write failure. Do not
        // turn an already-loaded store into an empty or irrecoverable library.
        try? persist()
    }

    private func checkSpace(adding bytes: Int64?, excluding: UUID? = nil) throws {
        guard let available = storage.capacity() else { return }
        let outstanding = allRecords.values.filter {
            $0.id != excluding && $0.state.acceptsTransferEvents
        }.reduce(Int64(0)) { sum, record in
            let remaining = max(0, (record.expectedBytes ?? 0) - record.receivedBytes)
            let (next, overflow) = sum.addingReportingOverflow(remaining)
            return overflow ? Int64.max : next
        }
        let margin = Int64(64 * 1024 * 1024)
        guard available > margin, outstanding <= available - margin,
              (bytes ?? 0) <= available - margin - outstanding else { throw DownloadError.insufficientSpace }
    }
}

/// The main operation queue is explicit at session initialization. Synchronous
/// delivery preserves ordering and lets us move the temporary file before
/// URLSession removes it.
@MainActor
private final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate {
    weak var manager: DownloadManager?

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        MainActor.assumeIsolated {
            manager?.didWrite(downloadTask, written: totalBytesWritten, expected: totalBytesExpectedToWrite)
        }
    }

    nonisolated func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
        MainActor.assumeIsolated { manager?.didWait(task) }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        MainActor.assumeIsolated { manager?.didFinish(downloadTask, location: location) }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated { manager?.didComplete(task, error: error) }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated { manager?.backgroundEventsFinished() }
    }

    // Foreground tests use a normal session. Reject cross-origin redirects
    // when Foundation delivers this callback. Background sessions can follow
    // redirects without invoking it; completion validation also checks origin.
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                                newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        MainActor.assumeIsolated {
            completionHandler(manager?.redirectRequest(for: task, request: request))
        }
    }
}
