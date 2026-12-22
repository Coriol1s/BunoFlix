#if canImport(UIKit)
import AetherEngine
import AVFoundation
import AVKit
import Combine
import MediaPlayer
import NavigatorKit
import Observation
import UIKit

/// The player on AetherEngine: FFmpeg demuxing and VideoToolbox decoding,
/// so MKV, HEVC, AV1, HDR10 and Dolby Vision play as the server stores them.
/// Ported from `mobile/native/aether/NavigatorAether.swift`.
@MainActor
@Observable
public final class AetherPlayerEngine: PlayerEngine {
    public let client = PlaybackClient.aether

    public private(set) var status = PlayerStatus.idle
    public private(set) var position = 0.0
    public private(set) var duration = 0.0
    public private(set) var buffered = 0.0
    public private(set) var hasFirstFrame = false
    public private(set) var isBuffering = false
    public private(set) var canSeek = false
    public private(set) var rate = 1.0
    public private(set) var maxRate = 2.0
    public private(set) var audioTracks: [PlayerTrack] = []
    public private(set) var subtitleTracks: [PlayerTrack] = []
    public private(set) var selectedAudioTrackID: Int?
    public private(set) var selectedSubtitleTrackID: Int?
    public private(set) var subtitleText = ""
    public private(set) var subtitleBitmaps: [PlayerSubtitleBitmap] = []
    public private(set) var chapters: [PlayerChapter] = []
    public private(set) var pictureInPictureSourceID = 0
    public private(set) var codedVideoSize = CGSize.zero
    public private(set) var subtitleDelay = 0.0
    public private(set) var audioDelay = 0.0
    public let supportsAudioDelay = true

    /// Every route draws its subtitles in the host except the remote HLS
    /// bypass, where AVPlayer draws the origin's own renditions.
    public var supportsSubtitleDelay: Bool {
        selectedSubtitleTrackID != nil && engine.videoRoute != .remoteBypass
    }

    public var videoFit = PlayerVideoFit.fit {
        didSet { engine.videoGravity = videoFit.gravity }
    }

    @ObservationIgnored private let engine: AetherEngine
    @ObservationIgnored private var surface: AetherPlayerView?
    @ObservationIgnored private var request: PlayerLoadRequest?
    @ObservationIgnored private var loadTask: Task<Void, Error>?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var extractor: FrameExtractor?
    @ObservationIgnored private var wantsPlayback = true
    @ObservationIgnored private var failure: String?
    @ObservationIgnored private var pipSource: ObjectIdentifier?
    @ObservationIgnored private var bitmapIDs: [String] = []
    @ObservationIgnored private var liveReset: AnyCancellable?

    /// The app keeps one engine for its lifetime, as AetherEngine asks.
    @ObservationIgnored private static var sharedEngine: AetherEngine?

    public init() throws {
        if let shared = Self.sharedEngine {
            engine = shared
        } else {
            let created = try AetherEngine()
            Self.sharedEngine = created
            engine = created
        }
        // The app plays no audio of its own and shows the bare player layer.
        engine.nativeAudioSessionActivationEnabled = true
        engine.deactivatesAudioSessionOnStop = true
        // no cue history or read-ahead until the viewer retimes subtitles; see applySubtitleReach
        engine.maximumSubtitleOffsetSeconds = 0
        // The player has its own transport, so the engine publishes Now
        // Playing and answers the lock screen and the Siri Remote.
        engine.ownsVideoNowPlayingSession = true
        engine.ownsVideoNowPlayingCommands = true
        engine.ownsSoftwareNowPlaying = true
        engine.remoteSkipInterval = PlayerTimelineMath.seekStep
        engine.videoGravity = .resizeAspect
        // the engine gave up on a live channel's connection and asks for a new
        // one. it can often reopen it in place; if not, the player starts over.
        liveReset = engine.liveSourceReset.receive(on: DispatchQueue.main).sink { [weak self] in
            MainActor.assumeIsolated { self?.reopenLiveSource() }
        }
    }

    private func reopenLiveSource() {
        guard let request, request.isLive else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, self.request?.url == request.url, !self.engine.retryLiveSourceRecovery() else { return }
            self.failure = "live-source-reset"
            self.engine.stop()
            self.tick()
        }
    }

    // MARK: Loading

    public func load(_ request: PlayerLoadRequest) async throws {
        loadTask?.cancel()
        if self.request?.url != request.url { dropExtractor() }
        self.request = request
        // timing belongs to one file. the shared engine keeps both values
        // across loads, so a new episode would inherit the last one's.
        setSubtitleDelay(0)
        setAudioDelay(0)
        wantsPlayback = request.autoplay
        failure = nil
        hasFirstFrame = false
        status = .loading
        startTimer()
        engine.setNowPlayingInfo(Self.nowPlayingInfo(request.nowPlaying, artwork: nil))
        loadArtwork(request.nowPlaying)
        try await open(request, restore: false)
    }

    private func open(_ request: PlayerLoadRequest, restore: Bool) async throws {
        var options = LoadOptions(httpHeaders: request.headers)
        options.autoplay = wantsPlayback
        options.externalSubtitles = request.externalSubtitles.map {
            ExternalSubtitleTrack(url: $0.url, name: $0.title, language: $0.language, isForced: $0.isForced, isDefault: $0.isDefault, formatHint: "vtt")
        }
        if let selectedSubtitleTrackID, !restore {
            options.initialSubtitleTrackID = selectedSubtitleTrackID
        }
        // AVFoundation's direct HLS route sends custom headers to every host
        // in the playlist. Keep signed HLS on Aether's origin-scoped path.
        if request.isLive {
            options.isLive = true
            options.liveEdgeCushionSeconds = request.liveCushion
        }
        options.nativeRemoteHLS = request.headers.isEmpty && !request.url.isFileURL && request.url.pathExtension.lowercased() == "m3u8"
        // a channel's own address: every host in it wants the same browser headers.
        if request.isLive { options.nativeRemoteHLS = request.liveNativeHLS }

        let engine = engine
        let start = request.startSeconds > 1 ? request.startSeconds : nil
        let task = Task { @MainActor in
            if restore {
                try await engine.reloadAtCurrentPosition()
            } else {
                try await engine.load(url: request.url, startPosition: start, options: options)
            }
        }
        loadTask = task
        do {
            try await task.value
            guard loadTask == task else { return }
            loadTask = nil
            if !wantsPlayback {
                engine.pause()
            } else if engine.state != .playing {
                engine.play()
            }
            if rate != 1 { engine.setRate(Float(rate)) }
            tick()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard loadTask == task else { throw error }
            loadTask = nil
            failure = engine.errorInfo.map { String(describing: $0.kind) } ?? String(describing: type(of: error))
            tick()
            throw error
        }
    }

    // MARK: Transport

    public func play() {
        wantsPlayback = true
        guard let request else { return }
        if engine.state == .ended {
            var restart = request
            restart.startSeconds = 0
            Task { try? await open(restart, restore: false) }
        } else if engine.needsForegroundVideoRestore {
            Task { try? await open(request, restore: true) }
        } else {
            engine.play()
        }
        tick()
    }

    public func pause() {
        wantsPlayback = false
        engine.pause()
        tick()
    }

    public func seek(to seconds: Double) async {
        guard engine.canSeek, seconds.isFinite else { return }
        position = max(0, seconds)
        await engine.seek(to: max(0, seconds), exact: true)
        tick()
    }

    public func setRate(_ rate: Double) {
        let clamped = min(rate, Double(engine.maxSupportedRate))
        self.rate = clamped
        engine.setRate(Float(clamped))
    }

    public func selectAudioTrack(_ id: Int) {
        guard engine.audioTracks.contains(where: { $0.id == id }) else { return }
        engine.selectAudioTrack(index: id)
        tick()
    }

    public func selectSubtitleTrack(_ id: Int?) {
        if let id {
            guard engine.subtitleTracks.contains(where: { $0.id == id }) else { return }
            engine.selectSubtitleTrack(index: id)
        } else {
            engine.clearSubtitle()
        }
        tick()
    }

    // parity: player.subtitle-delay
    public func setSubtitleDelay(_ seconds: Double) {
        let value = PlayerSyncMath.normalize(seconds)
        subtitleDelay = value
        let reach = PlayerSyncMath.cueReach(for: value)
        engine.maximumSubtitleDelaySeconds = reach.delay
        engine.maximumSubtitleAdvanceSeconds = reach.advance
        // subtitles burned into software picture in picture frames follow the same offset
        engine.setSoftwareSubtitleDelay(value)
        tick()
    }

    // parity: player.audio-delay
    public func setAudioDelay(_ seconds: Double) {
        let value = PlayerSyncMath.normalize(seconds)
        guard value != audioDelay || engine.audioDelaySeconds != value else { return }
        audioDelay = value
        // the engine re-anchors at the playhead itself (a seek or a short reload)
        engine.setAudioDelay(value)
    }

    public func setAirPlayReceiverShowsVideo(_ shows: Bool) {
        engine.setAirPlayReceiverShowsVideo(shows)
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        loadTask?.cancel()
        loadTask = nil
        engine.stop()
        dropExtractor()
        request = nil
        status = .idle
    }

    // MARK: Stills

    public func thumbnail(at seconds: Double, maxWidth: Int) async -> CGImage? {
        guard request != nil, seconds.isFinite, seconds >= 0 else { return nil }
        // First from bytes the session already holds, which opens nothing new.
        if engine.supportsCacheBackedStills, let image = await engine.scrubThumbnail(atSeconds: seconds, maxWidth: maxWidth) {
            return image
        }
        // Then from a second, read-only connection, which reaches any point
        // of the file. Jellyfin serves several connections per file. The
        // extractor stands back while playback is short of buffer, so ask
        // again a few times before giving up on this frame.
        guard let extractor = stillExtractor() else { return nil }
        for attempt in 0..<Self.stillAttempts {
            if attempt > 0 {
                try? await Task.sleep(for: Self.stillRetryDelay)
            }
            guard !Task.isCancelled else { return nil }
            switch await extractor.thumbnailOutcome(at: seconds, maxWidth: maxWidth) {
            case .image(let image): return image
            case .unavailable: return nil
            case .yielded: continue
            }
        }
        return nil
    }

    // MARK: Source prewarm

    /// Fetches the opening bytes of a session's file (and the Matroska cues
    /// or MP4 index a cold open would read) before `load`, so a later load
    /// of the same URL starts without waiting for them. Held in memory by
    /// AetherEngine, at most 64 MB across all warms, and released under
    /// memory pressure. Cancelling the task stores nothing.
    // the url carries the play session id, so only the exact session the
    // player later loads can adopt these bytes.
    @discardableResult
    public nonisolated static func prewarm(_ session: PlaybackSession, bytes: Int = 8 << 20) async -> Bool {
        guard ["http", "https"].contains(session.url.scheme ?? "") else { return false }
        if AetherEngine.isPrewarmed(url: session.url) { return true }
        let report = await AetherEngine.prewarm(url: session.url, httpHeaders: session.httpHeaders, byteBudget: bytes)
        return report.isWarm
    }

    public func prewarmThumbnails() {
        guard let extractor = stillExtractor() else { return }
        Task { await extractor.prewarm() }
    }

    /// One extractor per load, tied to the session so it gives way to a
    /// starved playback pipeline. The cold open is the slow part on a remote
    /// file, which is why a scrub prewarms it.
    private func stillExtractor() -> FrameExtractor? {
        if let extractor { return extractor }
        guard let request else { return nil }
        let extractor = engine.makeFrameExtractor(url: request.url, httpHeaders: request.headers)
        self.extractor = extractor
        return extractor
    }

    private func dropExtractor() {
        guard let extractor else { return }
        self.extractor = nil
        Task { await extractor.shutdown() }
    }

    private static let stillAttempts = 4
    private static let stillRetryDelay: Duration = .milliseconds(400)

    // MARK: Video surface

    public func makeVideoView() -> UIView {
        if let surface { return surface }
        let view = AetherPlayerView(frame: .zero)
        view.backgroundColor = .black
        engine.bind(view: view)
        surface = view
        return view
    }

    public func pictureRect(in bounds: CGRect) -> CGRect {
        if let rect = engine.nativePlayerLayer?.videoRect, !rect.isEmpty { return rect }
        let size = engine.softwareDisplaySize ?? CGSize(
            width: Double(engine.sourceVideoWidth) * engine.sourceVideoPixelAspectRatio,
            height: Double(engine.sourceVideoHeight)
        )
        if videoFit == .stretch { return bounds }
        return SubtitleBitmapLayout.pictureRect(bounds: bounds, displaySize: size, fill: videoFit == .fill)
    }

    // MARK: Picture in Picture

    public func makePictureInPictureController() -> AVPictureInPictureController? {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return nil }
        if let layer = engine.nativePlayerLayer {
            return AVPictureInPictureController(playerLayer: layer)
        }
        return engine.softwarePiPSource?.makePictureInPictureController()
    }

    public func setPictureInPictureActive(_ active: Bool) {
        engine.pictureInPictureActive = active
    }

    // MARK: Status

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Copies the engine's state into observable values, only when they change.
    private func tick() {
        let state = engine.state
        let next: PlayerStatus
        switch state {
        case .idle: next = loadTask != nil ? .loading : (failure.map { .failed($0) } ?? .idle)
        case .loading: next = .loading
        case .playing: next = .playing
        case .paused: next = .paused
        case .seeking: next = wantsPlayback ? .playing : .paused
        case .ended: next = .ended
        case .error: next = .failed(engine.errorInfo.map { String(describing: $0.kind) } ?? failure ?? "error")
        }
        if let failure, loadTask == nil, state == .idle || state == .loading {
            update(\.status, .failed(failure))
        } else {
            update(\.status, next)
        }

        let time = engine.currentTime
        update(\.position, time.isFinite ? max(0, time) : 0)
        if engine.duration.isFinite, engine.duration > 0 { update(\.duration, engine.duration) }
        // Half-second steps, so a filling buffer does not publish every tick.
        let bufferedPosition = engine.bufferedPosition
        update(\.buffered, bufferedPosition.isFinite ? (max(0, bufferedPosition) * 2).rounded(.down) / 2 : 0)
        if engine.hasFirstFrameReadyForDisplay { update(\.hasFirstFrame, true) }
        update(\.isBuffering, engine.isBuffering)
        update(\.canSeek, engine.canSeek)
        update(\.maxRate, Double(engine.maxSupportedRate))
        update(\.audioTracks, engine.audioTracks.map(Self.track))
        let external = request?.externalSubtitles ?? []
        update(\.subtitleTracks, engine.subtitleTracks.map { info in
            var track = Self.track(info)
            // aether's registered sidecar ids use the request's array ordinal,
            // not the index of the stream on the server.
            let ordinal = info.id - AetherEngine.externalSubtitleTrackIDBase
            if info.isExternal, external.indices.contains(ordinal) {
                track.serverStreamIndex = external[ordinal].streamIndex
            }
            return track
        })
        update(\.selectedAudioTrackID, engine.activeAudioTrackIndex)
        update(\.selectedSubtitleTrackID, engine.isSubtitleActive ? engine.activeSubtitleTrackIndex : nil)
        update(\.chapters, engine.mediaChapters.map { PlayerChapter(title: $0.name, time: $0.startSeconds) })
        update(\.codedVideoSize, CGSize(width: Int(engine.sourceVideoWidth), height: Int(engine.sourceVideoHeight)))
        updateSubtitles()
        updatePictureInPictureSource()
    }

    private func updateSubtitles() {
        // On the remote HLS bypass AVPlayer draws the origin's own renditions.
        // a later offset shows each cue after its time, so match cues against an earlier clock
        let time = engine.sourceTime - subtitleDelay
        let active = engine.videoRoute != .remoteBypass && engine.isSubtitleActive && engine.sourceTimeFollowsPicture && time.isFinite
            ? engine.subtitleCues.filter { $0.startTime <= time && time < $0.endTime }
            : []
        let text = active.compactMap { cue -> String? in
            switch cue.body {
            case .text(let value): value
            case .richText(let runs): runs.map(\.text).joined()
            case .image: nil
            }
        }
        .joined(separator: "\n")
        update(\.subtitleText, text)

        let bitmaps = active.compactMap { cue -> PlayerSubtitleBitmap? in
            guard case .image(let image) = cue.body else { return nil }
            return PlayerSubtitleBitmap(id: String(describing: cue.id), image: image.cgImage, position: image.position, canvasSize: image.canvasSize)
        }
        let ids = bitmaps.map(\.id)
        if ids != bitmapIDs {
            bitmapIDs = ids
            subtitleBitmaps = bitmaps
        }
    }

    private func updatePictureInPictureSource() {
        let source: ObjectIdentifier? = if let layer = engine.nativePlayerLayer {
            ObjectIdentifier(layer)
        } else if let software = engine.softwarePiPSource {
            ObjectIdentifier(software)
        } else {
            nil
        }
        if source != pipSource {
            pipSource = source
            pictureInPictureSourceID += 1
        }
    }

    private func update<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<AetherPlayerEngine, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }

    private static func track(_ info: TrackInfo) -> PlayerTrack {
        PlayerTrack(
            id: info.id,
            name: info.name,
            language: info.language,
            codec: info.codec,
            isDefault: info.isDefault,
            isForced: info.isForced,
            isExternal: info.isExternal
        )
    }

    // MARK: Now Playing

    static func nowPlayingInfo(_ item: PlayerNowPlaying, artwork: MPMediaItemArtwork?) -> [String: Any] {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        if let subtitle = item.subtitle { info[MPMediaItemPropertyArtist] = subtitle }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        return info
    }

    private func loadArtwork(_ item: PlayerNowPlaying) {
        guard let url = item.artwork else { return }
        Task { [weak self] in
            guard let artwork = await NowPlayingArtwork.load(url) else { return }
            guard let self, self.request?.nowPlaying.artwork == url else { return }
            self.engine.setNowPlayingInfo(Self.nowPlayingInfo(item, artwork: artwork))
        }
    }
}
extension PlayerVideoFit {
    var gravity: AVLayerVideoGravity {
        switch self {
        case .fit: .resizeAspect
        case .fill: .resizeAspectFill
        case .stretch: .resize
        }
    }
}
#endif
