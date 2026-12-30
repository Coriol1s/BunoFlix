import Foundation
import NavigatorKit
import NavigatorPlayer
import NuvioKit
import Observation
import SwiftUI

// parity: player.engine
/// One playback: the engine, the server session and reports, and the chrome
/// state the overlay draws. Ported from `mobile/components/playback/player-overlay.tsx`.
@MainActor
@Observable
final class PlayerModel {
    enum Drawer: String {
        case tracks
        case chapters
        case party
        case quality
        case channels

        var title: String {
            switch self {
            case .quality: "Quality"
            case .channels: "Channels"
            case .tracks: "Audio & subtitles"
            case .chapters: "Chapters"
            case .party: "Watch party"
            }
        }
    }

    struct SeekFeedback: Equatable {
        var forward: Bool
        var amount: Int
    }

    let item: MediaItem
    /// The match on screen, for a live channel.
    let live: LiveMatch?
    /// Set when an addon's or plugin's source plays instead of a library
    /// file. Progress then goes to Nuvio and Trakt, and nothing to Jellyfin.
    private(set) var nuvio: NuvioPlayback?
    /// Why no source played. The screen goes back to the list of sources.
    @ObservationIgnored var onSourcesFailed: ((PlayerModel, String) -> Void)?
    /// The next episode, as addons name it, and its picture.
    @ObservationIgnored private var nuvioNext: NuvioTitle?
    private(set) var nextStill: URL?
    @ObservationIgnored private var scrobbled: TraktScrobbler.Action?
    @ObservationIgnored private var nuvioSaved = 0.0
    @ObservationIgnored private var nuvioOpenedAt = 0.0
    @ObservationIgnored private var nuvioTimedOut = false
    @ObservationIgnored private var liveAttempts = 0
    /// Whether to play the channel's own address first, or go through the server.
    @ObservationIgnored private var liveFromSource = true
    /// The second way to read that address: by the engine instead of AVPlayer.
    @ObservationIgnored private var liveIngest = false
    @ObservationIgnored private var liveTimedOut = false
    /// What went wrong last, for the error screen.
    private(set) var liveProblem: String?
    /// The channel's own source is gone or broken; nothing here can open it.
    private(set) var liveSourceDown = false
    @ObservationIgnored private var liveOpenedAt = Date()
    @ObservationIgnored private var liveClock: (position: Double, at: Double)?
    @ObservationIgnored private var liveSince: Double?
    @ObservationIgnored private var livePausedAt: Double?
    /// Called to change to another channel. The screen swaps the model.
    @ObservationIgnored var onSwitchLive: ((PlayerModel, LiveMatch) -> Void)?
    // parity: player.offline
    private let downloadID: UUID?
    /// Optional start offset (e.g. from Ask Buno scene finding).
    private let initialStartSeconds: Double?
    /// The version to play, or nil for the server's default.
    private(set) var mediaSourceID: String?
    let metadata: PlayerMetadata
    private(set) var engine: (any PlayerEngine)?
    private(set) var session: PlaybackSession?
    /// The server or the engine could not open the stream.
    private(set) var loadFailed = false

    private(set) var streamingQuality: StreamingQuality = .original

    private struct QualityResume {
        let position: Double
        let autoplay: Bool
        let rate: Double
        let fit: PlayerVideoFit
        // the reopened stream should keep the tracks on screen, not re-run preferences.
        let tracks: RememberedTracks
    }

    @ObservationIgnored private var qualityResume: QualityResume?

    // Chrome
    var chromeVisible = true
    var drawer: Drawer?
    private(set) var scrubbing = false
    private(set) var scrubTime: Double?
    private(set) var seekFeedback: SeekFeedback?
    // parity: player.hold-speed
    private(set) var speedBoost = false
    /// What the clock beside the bar shows; tapping it cycles. Starts at the Settings choice.
    var timeDisplay: BunoPlayerPrefs.TimeDisplay = BunoPlayerPrefs.timeDisplay
    var showTotalDuration: Bool { timeDisplay == .total }
    // parity: player.progress-report
    private(set) var progressed = false

    let scrubPreviews = ScrubPreviewLoader()
    let chapterPreviews = ChapterPreviewLoader()

    // Skip segments
    /// The merged plan, from Jellyfin and the online sources the viewer
    /// turned on. Grows as providers answer.
    private(set) var segments: [SkipSegment] = []
    /// The pill's content. It stays after its segment ends, so the pill can
    /// fade out with its label.
    private(set) var skipPrompt: SkipPrompt?
    /// The prompt's segment is under the playhead, or Undo is on offer.
    private(set) var skipPromptActive = false
    /// The first 8 seconds of a prompt, when it shows without the chrome.
    private(set) var skipPromptHolding = false

    // Next episode
    /// The episode after this one, once the server answers.
    private(set) var nextEpisode: MediaItem?
    /// The server's autoplay setting. Off: the card never counts down.
    private(set) var autoplay = true
    private(set) var upNext: UpNextPhase = .hidden
    private(set) var countdown: PlayerCountdown?

    /// Called to move to the next episode. The screen swaps the model.
    @ObservationIgnored var onAdvance: ((PlayerModel, PreparedEpisode) -> Void)?
    /// Called when the viewer stops at "Still watching?".
    @ObservationIgnored var onStop: (() -> Void)?

    @ObservationIgnored private let appModel: AppModel
    @ObservationIgnored private let run: PlayerRun
    @ObservationIgnored private var prepared: PreparedEpisode?
    @ObservationIgnored private var preferences = PlaybackPreferenceValues()
    @ObservationIgnored private var skipState = SkipSegmentState()
    @ObservationIgnored private var skipShownAt: Double = 0
    @ObservationIgnored private var undoUntil: Double?
    @ObservationIgnored private var segmentTask: Task<Void, Never>?
    @ObservationIgnored private var continuationTask: Task<Void, Never>?
    @ObservationIgnored private var preloadTask: Task<Void, Never>?
    @ObservationIgnored private var preparedNext: PreparedEpisode?
    @ObservationIgnored private var endCountdownUsed = false
    @ObservationIgnored private var schedule = PlaybackReportSchedule()
    @ObservationIgnored private let trackSelection = PlayerTrackSelection()
    // parity: player.subtitle-secondary
    let secondarySubtitle = PlayerSecondarySubtitle()
    @ObservationIgnored private var reportChain: Task<Void, Never>?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var feedbackTask: Task<Void, Never>?
    @ObservationIgnored private var lastInteraction = ProcessInfo.processInfo.systemUptime
    @ObservationIgnored private var lastCanAutoHide = false
    @ObservationIgnored private var pendingSeek: (time: Double, at: Double)?
    @ObservationIgnored private var savedRate = 1.0
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var progressStart: Double?
    @ObservationIgnored private var chapterImagesStarted = false

    /// BunoFlix: the moments Ask Buno found for a scene, best first, and the
    /// one on screen. The player offers the next while there is one.
    let sceneMatches: [BunoSceneMoment]
    private(set) var sceneIndex = 0

    /// Jumps to the next moment that could be the scene, round to the first.
    func nextSceneMatch() {
        guard sceneMatches.count > 1 else { return }
        sceneIndex = (sceneIndex + 1) % sceneMatches.count
        seek(to: sceneMatches[sceneIndex].seconds)
    }

    init(request: PlaybackRequest, appModel: AppModel, run: PlayerRun, prepared: PreparedEpisode? = nil) {
        let item = request.item
        self.item = item
        live = request.live
        nuvio = request.nuvio
        downloadID = request.downloadID
        initialStartSeconds = request.startSeconds
        sceneMatches = request.sceneMatches
        mediaSourceID = request.mediaSourceID
        self.appModel = appModel
        self.run = run
        self.prepared = prepared
        let service = request.downloadID == nil ? appModel.service : nil
        // Library artwork first, then the catalog artwork of the screen that
        // started playback (the Home hero has no library images).
        let artwork = (item.backdrop ?? item.poster).flatMap { service?.imageURL($0, maxWidth: 1920) } ?? request.artwork?.backdrop
        // the catalog backdrop backs up a library image the server lacks;
        // it reads better than a poster stretched behind the wordmark.
        let catalogBackdrop = request.artwork?.backdrop.flatMap { $0 == artwork ? nil : $0 }
        let fallback = catalogBackdrop ?? item.poster.flatMap { service?.imageURL($0, maxWidth: 1280) }
        if let live = request.live {
            let line = [live.line, live.channel == live.title ? "" : live.channel].filter { !$0.isEmpty }.joined(separator: " · ")
            metadata = PlayerMetadata(title: live.title, subtitle: line, artwork: request.artwork?.backdrop)
            return
        }
        metadata = PlayerMetadata(
            title: item.kind == .episode ? (item.seriesName ?? item.name) : item.name,
            episodeTitle: item.kind == .episode ? item.name : nil,
            episodeCode: item.episodeCode,
            releaseYear: item.kind == .episode ? nil : item.year,
            artwork: artwork,
            fallbackArtwork: fallback,
            logo: item.logo.flatMap { service?.imageURL($0, maxWidth: 1200) } ?? request.artwork?.logo
        )
    }

    // MARK: Derived state

    var firstFrame: Bool { engine?.hasFirstFrame ?? false }
    /// A live channel that breaks reconnects first; only giving up is a failure.
    var failed: Bool { loadFailed || (live == nil && engine?.failed == true) }
    var ended: Bool { engine?.ended ?? false }
    var isPlaying: Bool { engine?.isPlaying ?? false }
    var duration: Double { engine?.duration ?? session?.durationSeconds ?? 0 }

    /// The clock the labels and the bar show: the scrub position, then a
    /// pending seek until the clock reaches it, then the engine clock.
    var displayTime: Double {
        if let scrubTime { return scrubTime }
        return effectiveTime
    }

    /// The engine clock, holding a fresh seek target for up to 1.4 seconds
    /// so the bar does not jump back while the seek lands.
    var effectiveTime: Double {
        let position = engine?.position ?? 0
        if let pendingSeek, abs(position - pendingSeek.time) >= 0.8, ProcessInfo.processInfo.systemUptime - pendingSeek.at < 1.4 {
            return pendingSeek.time
        }
        return position
    }

    var controlsVisible: Bool { !firstFrame || failed || ended || drawer != nil || scrubbing || chromeVisible }
    var secondaryVisible: Bool { controlsVisible && !scrubbing }
    var centerVisible: Bool { secondaryVisible && firstFrame && !failed && drawer == nil }

    /// Server chapters carry images; the container's chapters are the fallback.
    var chapters: [PlayerChapter] {
        if let session, !session.chapters.isEmpty {
            return session.chapters.enumerated().map { index, chapter in
                PlayerChapter(title: chapter.name ?? "Chapter \(index + 1)", time: chapter.startSeconds, imageURL: chapter.imageURL)
            }
        }
        return engine?.chapters ?? []
    }

    /// The skip pill shows: Undo for 5 s after an auto-skip, or a segment
    /// under the playhead for 8 s and whenever the chrome shows. Never with
    /// a drawer, a scrub or the Up Next card.
    var skipPillVisible: Bool {
        guard let skipPrompt, skipPromptActive, firstFrame, !failed, drawer == nil, !scrubbing, !upNextVisible else { return false }
        return skipPrompt.undo || controlsVisible || skipPromptHolding
    }

    /// The Up Next card shows. A drawer hides it.
    var upNextVisible: Bool {
        nextEpisode != nil && upNext.showsCard && drawer == nil && firstFrame && !failed
    }

    /// The credits start, for marking the item played.
    private var creditsStart: Double? {
        segments.filter { $0.kind == .credits }.map(\.start).min()
    }

    /// Segments the pill offers. Credits that run to the end belong to the
    /// Up Next card when there is a next episode.
    private var pillSegments: [SkipSegment] {
        guard nextEpisode != nil, duration > 0 else { return segments }
        return segments.filter { !SkipSegmentPlan.creditsReachEnd($0, duration: duration) }
    }

    /// Segments drawn on the timeline: those the player acts on.
    var timelineSegments: [SkipSegment] {
        segments.filter { preferences.action(for: $0.kind) != .off }
    }

    var hasTracks: Bool { !(engine?.audioTracks.isEmpty ?? true) || !(engine?.subtitleTracks.isEmpty ?? true) }
    var canChangeStreamingQuality: Bool { downloadID == nil && nuvio == nil }
    /// A watch party plays library files only.
    private var inParty: Bool { nuvio == nil && BunoSyncPlay.shared.inGroup }
    var canChangeSpeed: Bool { live == nil && (engine?.maxRate ?? 1) >= 2 }

    private var canAutoHide: Bool {
        PlayerTimelineMath.shouldAutoHide(.init(
            firstFrame: firstFrame,
            isPlaying: isPlaying,
            ended: ended,
            failed: failed,
            isBuffering: engine?.isBuffering ?? false,
            isScrubbing: scrubbing,
            hasOpenPanel: drawer != nil || speedMenuOpen,
            isSpeedBoost: speedBoost
        ))
    }

    // MARK: Lifecycle

    func start() {
        guard startTask == nil, !closed else { return }
        loadFailed = false
        preferences = appModel.playbackPreferences.values
        streamingQuality = preferences.streamingQuality
        run.stillWatching.preset = preferences.stillWatching
        beginOpen()
        startLoop()
        guard live == nil else { return }
        if nuvio == nil { BunoSyncPlay.shared.attach(self) }
        // A downloaded episode must not request an online next episode.
        guard downloadID == nil else { return }
        startContinuation()
    }

    private func beginOpen() {
        let previous = reportChain
        startTask = Task { [weak self] in
            // finish the old playback session before starting another one.
            await previous?.value
            guard !Task.isCancelled else { return }
            await self?.open(preferAether: true)
            guard !Task.isCancelled else { return }
            self?.startTask = nil
        }
    }

    // parity: player.error-retry
    func retry() {
        liveAttempts = 0
        liveFromSource = true
        liveIngest = false
        liveProblem = nil
        liveSourceDown = false
        liveClock = nil
        liveSince = nil
        startTask?.cancel()
        startTask = nil
        if downloadID == nil { enqueueStop(position: qualityResume?.position) }
        engine?.stop()
        engine = nil
        session = nil
        chromeVisible = true
        start()
    }

    /// Reopen the same version and resume without sending the viewer back
    /// to the title screen. The new quality also applies to later episodes.
    func selectStreamingQuality(_ quality: StreamingQuality) {
        guard canChangeStreamingQuality, quality != streamingQuality, !closed,
              let engine, let session else { return }
        recordInput()
        startTask?.cancel()
        startTask = nil
        let resume = QualityResume(position: effectiveTime, autoplay: engine.status != .paused,
                                   rate: speedBoost ? savedRate : engine.rate, fit: engine.videoFit,
                                   tracks: trackSelection.current(engine: engine, session: session))
        qualityResume = resume
        mediaSourceID = session.mediaSourceID
        streamingQuality = quality
        appModel.playbackPreferences.streamingQuality = quality
        preferences.streamingQuality = quality

        // stop the old session before the next transcode can start.
        if schedule.started {
            let tracks = trackSelection.report(engine: engine, session: session)
            if tracks != trackSelection.lastReport { enqueueTrackReport(tracks) }
        }
        enqueueStop(position: resume.position)
        scrubPreviews.reset()
        chapterPreviews.close()
        engine.stop()
        self.engine = nil
        self.session = nil
        pendingSeek = nil
        scrubbing = false
        scrubTime = nil
        speedBoost = false
        progressed = false
        progressStart = nil
        chapterImagesStarted = false

        // preloaded playback info was negotiated with the previous cap.
        preloadTask?.cancel()
        preloadTask = nil
        preparedNext = nil
        prepared?.session = nil
        closeDrawer()
        bumpAutoHide()
        beginOpen()
    }

    // parity: player.engine-fallback
    private func open(preferAether: Bool) async {
        #if os(iOS)
        if let downloadID {
            await openDownloaded(downloadID, preferAether: preferAether)
            return
        }
        #endif
        if let nuvio {
            await openNuvio(nuvio)
            return
        }
        if live != nil {
            // after two tries the engine has had its chance; the server repackages the channel instead.
            await openLive(preferAether: preferAether && liveAttempts < 3)
            return
        }
        guard let service = appModel.service else {
            loadFailed = true
            return
        }
        var engine: any PlayerEngine
        if preferAether, let aether = try? AetherPlayerEngine() {
            engine = aether
        } else {
            engine = AVPlayerEngine()
        }
        do {
            await resolveVersion(service: service)
            guard !closed, !Task.isCancelled else { return }
            async let trackPreferences = try? service.trackPreferences()
            var session: PlaybackSession
            if let ready = prepared?.session, engine.client == .aether,
               ready.streamingQuality == streamingQuality,
               ready.mediaSourceID == mediaSourceID || mediaSourceID == nil {
                // Loaded while the last episode played.
                session = ready
                prepared?.session = nil
                await PlaybackPrefetch.shared.joinNextWarm(for: ready, name: item.name)
            } else if engine.client == .aether, streamingQuality == .original,
                      let early = await PlaybackPrefetch.shared.take(item, sourceID: mediaSourceID, service: service) {
                // looked up (and its bytes warmed) while the title page or
                // stream list was open. joins a lookup still in flight.
                // the prefetch asks for the original file, so a capped
                // quality looks up its own session
                session = early
            } else {
                if engine.client != .aether || streamingQuality != .original {
                    PlaybackPrefetch.log.info("play: prefetch not used (needs the Aether engine at Original quality)")
                }
                session = try await service.playbackSession(for: item, client: engine.client, mediaSourceID: mediaSourceID, streamingQuality: streamingQuality)
            }
            guard !closed, !Task.isCancelled else { return }
            if let resume = qualityResume {
                session.startSeconds = resume.position
            } else if let initialStartSeconds {
                session.startSeconds = initialStartSeconds
            } else if let start = PlayerLaunchHook.startOverride(itemID: item.id, duration: session.durationSeconds) {
                session.startSeconds = start
            } else if session.startSeconds > 1, BunoPlayerPrefs.resumeRewind > 0 {
                // BunoFlix: back up a little when resuming, to pick the thread up again.
                session.startSeconds = max(0, session.startSeconds - BunoPlayerPrefs.resumeRewind)
            }
            // avplayer plays the server's hls; aether only direct plays here.
            if engine.client == .aether, session.method != .directPlay {
                engine = AVPlayerEngine()
            }
            let freshTracks = await trackPreferences
            guard !closed, !Task.isCancelled else { return }
            trackSelection.reset(account: service.session, seriesID: item.seriesID, fresh: freshTracks,
                                 carry: qualityResume?.tracks)
            self.session = session
            schedule = PlaybackReportSchedule(resumePosition: session.startSeconds)
            loadSegments(service: service, session: session)
            self.engine = engine
            scrubPreviews.attach(engine)
            #if os(iOS)
            scrubPreviews.setSource(ScrubPreviewSource(trickplay: session.trickplay, preferTrickplay: preferences.preferTrickplay,
                                                       isDownloaded: downloadID != nil))
            #endif
            let nowPlaying = PlayerNowPlaying(title: metadata.title, subtitle: metadata.metadataLine, artwork: metadata.artwork)
            let resume = qualityResume
            if let resume {
                engine.videoFit = resume.fit
                engine.setRate(resume.rate)
            } else {
                engine.videoFit = BunoPlayerPrefs.defaultFit
                if BunoPlayerPrefs.rememberSpeed, BunoPlayerPrefs.lastSpeed != 1 { engine.setRate(BunoPlayerPrefs.lastSpeed) }
            }
            try await engine.load(PlayerLoadRequest(session: session, nowPlaying: nowPlaying, autoplay: resume?.autoplay ?? true))
            guard !closed, !Task.isCancelled, self.engine === engine else { return }
            qualityResume = nil
            trackSelection.ready = true
            trackSelection.apply(engine: engine, session: session)
        } catch is CancellationError {
            return
        } catch {
            guard !closed, !Task.isCancelled else { return }
            if preferAether, engine.client == .aether {
                // AVPlayer with the server's HLS is the fallback for a stream
                // the engine cannot open.
                enqueueStop(position: qualityResume?.position)
                engine.stop()
                self.engine = nil
                self.session = nil
                await reportChain?.value
                guard !closed, !Task.isCancelled else { return }
                await open(preferAether: false)
            } else {
                loadFailed = true
            }
        }
    }

    // MARK: Live

    /// Opens the channel. Every open asks the server anew, which connects to
    /// the source again.
    private func openLive(preferAether: Bool) async {
        guard let service = appModel.service else {
            loadFailed = true
            return
        }
        var engine: any PlayerEngine
        if preferAether, let aether = try? AetherPlayerEngine() { engine = aether } else { engine = AVPlayerEngine() }
        liveOpenedAt = Date()
        do {
            let session = try await service.liveSession(channelID: item.id, client: engine.client, streamingQuality: streamingQuality,
                                                        fromSource: liveFromSource)
            guard !closed, !Task.isCancelled else {
                if let id = session.liveStreamID { try? await service.closeLiveStream(id) }
                return
            }
            if engine.client == .aether, session.method != .directPlay { engine = AVPlayerEngine() }
            trackSelection.reset(account: service.session, seriesID: nil, fresh: nil)
            self.session = session
            schedule = PlaybackReportSchedule()
            self.engine = engine
            liveClock = nil
            liveSince = nil
            engine.videoFit = qualityResume?.fit ?? BunoPlayerPrefs.defaultFit
            qualityResume = nil
            var request = PlayerLoadRequest(session: session, nowPlaying: PlayerNowPlaying(
                title: metadata.title, subtitle: metadata.metadataLine, artwork: metadata.artwork))
            // it stalled before: stay further behind, with more in hand.
            if liveAttempts > 0 { request.liveCushion = 12 }
            request.liveNativeHLS = session.isFromSource && !liveIngest
            // a dead address can hang; the server is waiting as the second way in.
            liveTimedOut = false
            let opening = engine
            let limit = session.isFromSource ? Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled, let self, self.engine === opening, !opening.hasFirstFrame else { return }
                self.liveTimedOut = true
                opening.stop()
            } : nil
            defer { limit?.cancel() }
            try await engine.load(request)
            guard !closed, !Task.isCancelled, self.engine === engine else { return }
            trackSelection.ready = true
            trackSelection.apply(engine: engine, session: session)
        } catch {
            guard !closed, !Task.isCancelled, !(error is CancellationError) || liveTimedOut else { return }
            let wasSource = session?.isFromSource == true
            let problem = liveTimedOut ? "No answer in 20 seconds." : Self.describe(error, client: engine.client)
            liveProblem = wasSource ? "Direct: \(problem)" : [liveProblem.flatMap { $0.hasPrefix("Direct:") ? $0 : nil }, "Server: \(problem)"]
                .compactMap { $0 }.joined(separator: "\n")
            dropLiveEngine()
            await reportChain?.value
            guard !closed, !Task.isCancelled else { return }
            if wasSource {
                if liveIngest { liveFromSource = false }
                liveIngest.toggle()
                await openLive(preferAether: preferAether)
                return
            }
            // the converter says whether the source is to blame; a little slack for the server's clock.
            let reason = await service.converterProblem(since: liveOpenedAt.addingTimeInterval(-15))
            guard !closed, !Task.isCancelled else { return }
            if let reason, JellyfinService.isSourceDown(reason) {
                // no other way in would help.
                liveSourceDown = true
                loadFailed = true
            } else if preferAether, engine.client == .aether {
                await openLive(preferAether: false)
            } else {
                if let reason { liveProblem = [liveProblem, "Converter: \(reason)"].compactMap { $0 }.joined(separator: "\n") }
                loadFailed = true
            }
        }
    }

    /// Short enough for the screen, and without addresses: they carry the
    /// sign-in token.
    private static func describe(_ error: any Error, client: PlaybackClient) -> String {
        let system = error as NSError
        let words = system.localizedDescription.replacingOccurrences(of: #"https?://\S+"#, with: "…", options: .regularExpression)
        let cause = (system.userInfo[NSUnderlyingErrorKey] as? NSError).map { ", \($0.domain) \($0.code)" } ?? ""
        return "\(words) (\(client == .aether ? "Aether" : "AVPlayer"), \(system.domain) \(system.code)\(cause))"
    }

    private func dropLiveEngine() {
        enqueueStop()
        engine?.stop()
        engine = nil
        session = nil
        progressed = false
        progressStart = nil
    }

    /// Starts the channel over behind the loading screen.
    private func reopenLive() {
        startTask?.cancel()
        startTask = nil
        dropLiveEngine()
        liveClock = nil
        liveSince = nil
        livePausedAt = nil
        beginOpen()
    }

    /// Reconnects a channel that ended, failed or stood still.
    private func watchLive(_ engine: any PlayerEngine, now: Double) {
        guard startTask == nil, !loadFailed else { return }
        if engine.status == .paused {
            liveClock = nil
            return
        }
        if liveClock == nil || abs(engine.position - (liveClock?.position ?? 0)) > 0.2 {
            liveClock = (engine.position, now)
            if engine.hasFirstFrame {
                if liveSince == nil { liveSince = now }
                // a minute of steady picture earns the tries back.
                if let liveSince, now - liveSince > 60 { liveAttempts = 0 }
            }
        }
        let still = now - (liveClock?.at ?? now)
        guard engine.failed || engine.ended || still > (engine.hasFirstFrame ? 15 : 40) else { return }
        if case let .failed(kind) = engine.status { liveProblem = "The stream broke off (\(kind))." }
        else if engine.ended { liveProblem = "The stream ended." }
        else { liveProblem = engine.hasFirstFrame ? "The picture stood still." : "No picture arrived in 40 seconds." }
        guard liveAttempts < 5 else {
            dropLiveEngine()
            loadFailed = true
            return
        }
        liveAttempts += 1
        // no picture at all, or a second break: try the other way in.
        if session?.isFromSource == true, !engine.hasFirstFrame || liveAttempts >= 2 {
            if liveIngest { liveFromSource = false }
            liveIngest.toggle()
        } else if session?.isFromSource == false, liveAttempts >= 3 {
            liveFromSource = true
        }
        reopenLive()
    }

    /// Changes to another channel, from the list in the player.
    func switchLive(to match: LiveMatch) {
        guard match.channelID != live?.channelID else {
            closeDrawer()
            return
        }
        onSwitchLive?(self, match)
    }

    /// Opens only after `old` has let go of its channel: many sources allow
    /// one connection at a time.
    func follow(_ old: PlayerModel) { reportChain = old.reportChain }

    #if os(iOS)
    /// Resolve the media directly from durable storage. An engine failure
    /// can fall back to AVPlayer, but never to an online HLS stream.
    private func openDownloaded(_ id: UUID, preferAether: Bool) async {
        guard let local = DownloadManager.shared.localPlaybackSession(for: id), local.url.isFileURL,
              !closed, !Task.isCancelled else {
            loadFailed = true
            return
        }
        let engine: any PlayerEngine
        if preferAether, let aether = try? AetherPlayerEngine() {
            engine = aether
        } else {
            engine = AVPlayerEngine()
        }
        do {
            trackSelection.reset(account: appModel.service?.session, seriesID: item.seriesID, fresh: nil)
            session = local
            schedule = PlaybackReportSchedule(resumePosition: local.startSeconds)
            self.engine = engine
            scrubPreviews.attach(engine)
            let nowPlaying = PlayerNowPlaying(title: metadata.title, subtitle: metadata.metadataLine, artwork: metadata.artwork)
            try await engine.load(PlayerLoadRequest(session: local, nowPlaying: nowPlaying))
            guard !closed, !Task.isCancelled, self.engine === engine else { return }
            trackSelection.ready = true
            trackSelection.apply(engine: engine, session: local)
        } catch is CancellationError {
            return
        } catch {
            guard !closed, !Task.isCancelled else { return }
            engine.stop()
            if preferAether, engine.client == .aether {
                await openDownloaded(id, preferAether: false)
            } else {
                loadFailed = true
            }
        }
    }

    private func saveDownloadedProgress(_ id: UUID, sample: PlaybackReportSchedule.Sample) {
        let played = sample.ended || SkipSegmentPlan.completesItem(
            position: sample.position, duration: sample.duration
        )
        DownloadManager.shared.saveProgress(id: id, position: sample.position, played: played)
    }
    #endif

    /// Ends playback, reports the stop, and refreshes Continue Watching.
    /// Moving to the next episode passes `advancing`: the item is marked
    /// played when it counts as watched, and Home reloads only after the
    /// last episode closes.
    func close(advancing: Bool = false) {
        guard !closed else { return }
        let markPlayed = live == nil && advancing && engine.map {
            SkipSegmentPlan.completesItem(position: $0.ended ? $0.duration : $0.position, duration: $0.duration, creditsStart: creditsStart)
        } == true
        closed = true
        if live == nil, nuvio == nil { BunoSyncPlay.shared.playerClosed(self, advancing: advancing) }
        secondarySubtitle.cancel()
        loop?.cancel()
        startTask?.cancel()
        segmentTask?.cancel()
        continuationTask?.cancel()
        preloadTask?.cancel()
        scrubPreviews.reset()
        chapterPreviews.close()
        if downloadID == nil {
            // a change just before close should not wait for the 15 s progress cadence.
            if schedule.started, let engine, let session {
                let tracks = trackSelection.report(engine: engine, session: session)
                if tracks != trackSelection.lastReport { enqueueTrackReport(tracks) }
            }
            enqueueStop(position: qualityResume?.position)
        }
        let final = downloadID != nil ? schedule.close() : nil
        let engine = engine
        engine?.stop()
        setIdleTimer(disabled: false)
        #if os(iOS)
        if let downloadID {
            if let sample = final?.sample {
                saveDownloadedProgress(downloadID, sample: sample)
            }
            DownloadProgressSync.shared.flush(service: appModel.service, manager: DownloadManager.shared)
            return
        }
        #endif
        // a match leaves nothing to continue watching, and Nuvio's rows follow its own store.
        if live != nil || nuvio != nil { return }
        let service = appModel.service
        let appModel = appModel
        let previous = reportChain
        let itemID = item.id
        Task {
            await previous?.value
            // After the stop report, which would otherwise record a position.
            if markPlayed, let service {
                _ = try? await service.setPlayed(true, itemID: itemID)
            }
            // the title page under the player reloads what Play continues
            appModel.watchProgressChanged()
            if !advancing {
                await appModel.loadHome(force: true)
            }
        }
    }

    /// Send the latest track choice ahead of the stop report.
    private func enqueueTrackReport(_ tracks: PlayerTrackSelection.Report) {
        guard let session, let service = appModel.service,
              let position = schedule.lastSample?.position else { return }
        trackSelection.lastReport = tracks
        let previous = reportChain
        reportChain = Task {
            await previous?.value
            try? await service.reportPlayback(.progress, session: session, positionSeconds: position, isPaused: true,
                                              audioStreamIndex: tracks.audio, subtitleStreamIndex: tracks.subtitle)
        }
    }

    /// End the report chain for the current session. A transcode can be
    /// running before the first frame, so send a stop even without a sample.
    private func enqueueStop(position: Double? = nil) {
        let final = schedule.close()
        if let nuvio {
            if let sample = final?.sample { recordNuvio(nuvio.title, sample, final: true) }
            return
        }
        guard let session, let service = appModel.service else { return }
        let events: [PlaybackReportSchedule.Event] = final?.events ?? (session.method != .directPlay ? [.stop] : [])
        // the stop report closes a channel; one that never got to report is closed by hand.
        let unreported = events.contains(.stop) ? nil : session.liveStreamID
        guard !events.isEmpty || unreported != nil else { return }
        let time = position ?? final?.sample.position ?? session.startSeconds
        let previous = reportChain
        reportChain = Task {
            await previous?.value
            for event in events {
                try? await service.reportPlayback(event, session: session, positionSeconds: time, isPaused: true)
            }
            if let unreported { try? await service.closeLiveStream(unreported) }
        }
    }

    // MARK: Clock loop

    private func startLoop() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                self?.tick()
            }
        }
    }

    private func tick() {
        guard let engine, !closed else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let session { trackSelection.apply(engine: engine, session: session) }

        // Progressed: the clock moved a second past where the first frame
        // showed, which a resumed title must also earn.
        if !progressed, engine.hasFirstFrame {
            if let progressStart {
                if engine.position - progressStart > 1 { progressed = true }
            } else {
                progressStart = engine.position
            }
        }
        if live != nil {
            watchLive(engine, now: now)
            guard self.engine != nil else { return }
        }
        if let pendingSeek, abs(engine.position - pendingSeek.time) < 0.8 || now - pendingSeek.at >= 1.4 {
            self.pendingSeek = nil
        }

        // Auto-hide restarts its five seconds whenever hiding becomes allowed.
        let can = canAutoHide
        if can, !lastCanAutoHide { lastInteraction = now }
        lastCanAutoHide = can
        if chromeVisible, can, controlsVisible, now - lastInteraction >= BunoPlayerPrefs.controlsHide {
            withAnimation(PlayerStyle.ease(0.16)) { chromeVisible = false }
        }

        // The origin preview readers open after the first frame, so their
        // index reads do not compete with the player's own start. Chapter
        // images then load in the background, as on mobile.
        if engine.hasFirstFrame, live == nil {
            updateSkipPrompt(engine: engine, now: now)
            updateUpNext(engine: engine)
            guard !closed else { return }
        }

        if engine.hasFirstFrame, live == nil, let session {
            // parallel origin readers can restart the same server transcode.
            // many of the hosts addons use allow a single connection.
            if nuvio == nil, session.streamingQuality == .original || session.method == .directPlay {
                scrubPreviews.openOrigin(url: session.url, headers: session.httpHeaders, playhead: engine.position)
            }
            scrubPreviews.playback(position: engine.position, ahead: engine.buffered - engine.position, stalled: engine.isBuffering)
            if nuvio == nil, !chapterImagesStarted, !engine.isBuffering, !scrubbing, !chapters.isEmpty {
                chapterImagesStarted = true
                loadChapterImages(engine: engine)
            }
        }

        setIdleTimer(disabled: engine.isPlaying)
        report(engine: engine, now: now)
        if live == nil, inParty { BunoSyncPlay.shared.tick(self) }
        if nuvio != nil { watchNuvio(engine) }
    }

    private func report(engine: any PlayerEngine, now: Double) {
        guard trackSelection.ready, let session else { return }
        let tracks = trackSelection.report(engine: engine, session: session)
        let events = schedule.update(
            position: engine.position,
            // a channel has no length, and the schedule wants one.
            duration: live == nil ? engine.duration : engine.position + 1,
            ended: engine.ended,
            paused: engine.status == .paused,
            firstFrame: engine.hasFirstFrame,
            now: now,
            forceProgress: downloadID == nil && tracks != trackSelection.lastReport
        )
        guard !events.isEmpty, let sample = schedule.lastSample else { return }
        #if os(iOS)
        if let downloadID {
            saveDownloadedProgress(downloadID, sample: sample)
            return
        }
        #endif
        if let nuvio {
            trackSelection.lastReport = tracks
            recordNuvio(nuvio.title, sample, final: events.contains(.stop) || (sample.paused && scrobbled == .start))
            return
        }
        guard let service = appModel.service else { return }
        trackSelection.lastReport = tracks
        let previous = reportChain
        reportChain = Task {
            await previous?.value
            for event in events {
                try? await service.reportPlayback(event, session: session, positionSeconds: sample.position, isPaused: sample.paused,
                                                  audioStreamIndex: tracks.audio, subtitleStreamIndex: tracks.subtitle)
            }
        }
    }

    private func setIdleTimer(disabled: Bool) {
        #if os(iOS) || os(tvOS)
        if UIApplication.shared.isIdleTimerDisabled != disabled {
            UIApplication.shared.isIdleTimerDisabled = disabled
        }
        #endif
    }

    // MARK: Interaction

    /// Restart the auto-hide countdown. Every caller is viewer input, so
    /// this also resets the still watching check.
    func bumpAutoHide() {
        lastInteraction = ProcessInfo.processInfo.systemUptime
        recordInput()
    }

    /// A touch, remote or keyboard input.
    func recordInput() {
        run.stillWatching.recordInput()
    }

    func showChrome() {
        if !chromeVisible { withAnimation(PlayerStyle.ease(0.2)) { chromeVisible = true } }
        bumpAutoHide()
    }

    func togglePlay() {
        guard let engine else { return }
        let wantPlay = !engine.isPlaying
        if live != nil {
            let now = ProcessInfo.processInfo.systemUptime
            if !wantPlay {
                livePausedAt = now
                engine.pause()
            } else if let livePausedAt, now - livePausedAt > 30 {
                // what came next is gone by now, so rejoin the match as it is.
                reopenLive()
            } else {
                livePausedAt = nil
                engine.play()
            }
            showChrome()
            return
        }
        if inParty {
            // the party plays and pauses everyone together, this device included.
            if wantPlay { BunoSyncPlay.shared.requestPlay() } else { BunoSyncPlay.shared.requestPause() }
        } else {
            if wantPlay, BunoPlayerPrefs.unpauseRewind > 0, engine.hasFirstFrame {
                engineSeek(to: effectiveTime - BunoPlayerPrefs.unpauseRewind)
            }
            if wantPlay { engine.play() } else { engine.pause() }
        }
        showChrome()
    }

    /// A seek the viewer made. Skipped segments ahead of the new playhead
    /// are offered again.
    func seek(to time: Double) {
        guard let target = engineSeek(to: time) else { return }
        if inParty { BunoSyncPlay.shared.requestSeek(target) }
        skipState.rearm(afterSeekTo: target)
        undoUntil = nil
        bumpAutoHide()
    }

    /// Reopens the current stream at the same position so newly uploaded
    /// external subtitles (e.g. from SubDL) appear in the track picker.
    func reloadTracksAfterSubtitleUpload() {
        guard !closed, let engine, let session else { return }
        startTask?.cancel()
        startTask = nil
        let resume = QualityResume(
            position: effectiveTime,
            autoplay: engine.status != .paused,
            rate: speedBoost ? savedRate : engine.rate,
            fit: engine.videoFit,
            tracks: trackSelection.current(engine: engine, session: session)
        )
        qualityResume = resume
        mediaSourceID = session.mediaSourceID
        enqueueStop(position: resume.position)
        scrubPreviews.reset()
        chapterPreviews.close()
        engine.stop()
        self.engine = nil
        self.session = nil
        pendingSeek = nil
        scrubbing = false
        scrubTime = nil
        speedBoost = false
        progressed = false
        progressStart = nil
        chapterImagesStarted = false
        preloadTask?.cancel()
        preloadTask = nil
        preparedNext = nil
        prepared?.session = nil
        closeDrawer()
        bumpAutoHide()
        beginOpen()
    }

    /// Moves the playhead without counting as the viewer's seek, for skips.
    @discardableResult
    private func engineSeek(to time: Double) -> Double? {
        guard let engine, let target = PlayerTimelineMath.clampSeekTime(time, duration: engine.duration) else { return nil }
        pendingSeek = (target, ProcessInfo.processInfo.systemUptime)
        Task { await engine.seek(to: target) }
        return target
    }

    func seek(by delta: Double) {
        guard let engine, engine.canSeek,
              let target = PlayerTimelineMath.seekByDelta(effectiveTime, delta: delta, duration: engine.duration)
        else { return }
        seek(to: target)
        flashSeekFeedback(forward: delta > 0)
    }

    private func flashSeekFeedback(forward: Bool) {
        let step = Int(forward ? PlayerTimelineMath.seekStep : PlayerTimelineMath.seekBackStep)
        let amount = seekFeedback.map { $0.forward == forward ? $0.amount + step : step } ?? step
        seekFeedback = SeekFeedback(forward: forward, amount: amount)
        feedbackTask?.cancel()
        feedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled else { return }
            self?.seekFeedback = nil
        }
    }

    func surfaceTap() {
        recordInput()
        if drawer != nil {
            closeDrawer()
            return
        }
        guard firstFrame, !failed else { return }
        withAnimation(PlayerStyle.ease(chromeVisible ? 0.16 : 0.2)) { chromeVisible.toggle() }
        if chromeVisible { bumpAutoHide() }
    }

    func surfaceDoubleTap(x: Double, width: Double) {
        recordInput()
        guard firstFrame, !failed else { return }
        if drawer != nil {
            closeDrawer()
            return
        }
        if live != nil {
            PlayerHaptics.play(.impact)
            togglePlay()
            return
        }
        switch PlayerTimelineMath.doubleTapZone(x: x, width: width) {
        case .backward:
            PlayerHaptics.selection()
            seek(by: -PlayerTimelineMath.seekBackStep)
        case .forward:
            PlayerHaptics.selection()
            seek(by: PlayerTimelineMath.seekStep)
        case .center:
            // the same press as the play and pause button
            PlayerHaptics.play(.impact)
            togglePlay()
        }
    }

    func beginSpeedBoost() {
        guard let engine, canChangeSpeed, firstFrame, !failed, !ended, drawer == nil, !speedBoost else { return }
        savedRate = engine.rate
        speedBoost = true
        recordInput()
        PlayerHaptics.play(.hold)
        engine.setRate(2)
    }

    func endSpeedBoost() {
        guard speedBoost else { return }
        speedBoost = false
        PlayerHaptics.play(.drop)
        engine?.setRate(savedRate)
        bumpAutoHide()
    }

    /// The speed menu is open. The chrome stays up under it.
    private(set) var speedMenuOpen = false

    func setSpeedMenuOpen(_ open: Bool) {
        speedMenuOpen = open
        bumpAutoHide()
    }

    func setSpeed(_ rate: Double) {
        engine?.setRate(rate)
        UserDefaults.standard.set(rate, forKey: BunoPlayerPrefs.Key.lastSpeed)
        bumpAutoHide()
    }

    // parity: player.video-fit
    func cycleVideoFit() {
        guard let engine else { return }
        engine.videoFit = engine.videoFit.next
        bumpAutoHide()
    }

    func toggleDrawer(_ panel: Drawer) {
        withAnimation(PlayerStyle.ease(0.24)) {
            chromeVisible = true
            drawer = drawer == panel ? nil : panel
        }
        if drawer == .chapters, let engine { loadChapterImages(engine: engine) }
        bumpAutoHide()
    }

    private func loadChapterImages(engine: any PlayerEngine) {
        chapterPreviews.load(chapters, duration: duration, playhead: engine.position, engine: engine, source: session.flatMap { $0.streamingQuality == .original || $0.method == .directPlay ? ($0.url, $0.httpHeaders) : nil })
    }

    func closeDrawer() {
        withAnimation(PlayerStyle.ease(0.18)) { drawer = nil }
        bumpAutoHide()
    }

    func selectAudio(_ id: Int) {
        if let engine, let session { trackSelection.selectAudio(id, engine: engine, session: session) }
        bumpAutoHide()
    }

    func selectSubtitle(_ id: Int?) {
        if let engine, let session { trackSelection.selectSubtitle(id, engine: engine, session: session) }
        bumpAutoHide()
    }

    /// Text tracks the viewer can add as the second line: every text stream
    /// except the main one. Empty until the session and engine are up.
    var secondarySubtitleOptions: [SecondarySubtitleOption] {
        guard let engine, let session else { return [] }
        let main = trackSelection.selectedSubtitleServerIndex(engine: engine, session: session)
        return SecondarySubtitle.options(in: session.streams, urls: session.secondarySubtitleURLs, excluding: main)
    }

    func selectSecondarySubtitle(_ option: SecondarySubtitleOption?) {
        secondarySubtitle.select(option)
        bumpAutoHide()
    }

    /// The second line showing now. Hidden while the viewer has also chosen
    /// the same track as the main subtitle, so one track never shows twice.
    var secondarySubtitleText: String {
        guard let engine, let session, let index = secondarySubtitle.selectedIndex,
              session.secondarySubtitleURLs[index] != nil,
              index != trackSelection.selectedSubtitleServerIndex(engine: engine, session: session) else { return "" }
        return secondarySubtitle.text(clock: engine.position, delay: engine.subtitleDelay)
    }

    /// Retimes the subtitles of this file. Timing is kept for this file
    /// only, as on the web: another release of the episode is cut differently.
    func setSubtitleDelay(_ seconds: Double) {
        engine?.setSubtitleDelay(seconds)
        bumpAutoHide()
    }

    func setAudioDelay(_ seconds: Double) {
        engine?.setAudioDelay(seconds)
        bumpAutoHide()
    }

    func selectChapter(_ chapter: PlayerChapter) {
        seek(to: chapter.time)
        closeDrawer()
    }

    func toggleTimeDisplay() {
        guard controlsVisible else { return }
        PlayerHaptics.selection()
        let all = BunoPlayerPrefs.TimeDisplay.allCases
        timeDisplay = all[((all.firstIndex(of: timeDisplay) ?? 0) + 1) % all.count]
        bumpAutoHide()
    }

    // MARK: Scrubbing

    func beginScrub(at time: Double, trackWidth: Double, windowHeight: Double, displayScale: Double) {
        recordInput()
        scrubbing = true
        scrubTime = time
        chromeVisible = true
        if let engine { scrubPreviews.attach(engine) }
        scrubPreviews.begin(time, duration: duration, trackWidth: trackWidth, windowHeight: windowHeight, displayScale: displayScale)
    }

    func scrub(to time: Double, updateClock: Bool) {
        if updateClock { scrubTime = time }
        scrubPreviews.request(time, duration: duration, updateNative: updateClock)
    }

    func endScrub(commit time: Double?) {
        scrubPreviews.end()
        scrubbing = false
        scrubTime = nil
        if let time { seek(to: time) }
        bumpAutoHide()
    }
}

// MARK: - Skip segments and the next episode

extension PlayerModel {
    // MARK: Version

    /// The version playing now, when the item has several.
    private var currentVersion: PlayerContinuationMath.Version? {
        guard let session, session.versions.count > 1,
              let version = session.versions.first(where: { $0.id == session.mediaSourceID }) else { return nil }
        return .init(id: version.id, title: version.title, technicalLine: version.technicalLine)
    }

    /// Plays the version that matches the last episode's, by name or
    /// technical line, when the preload has not matched it already.
    private func resolveVersion(service: JellyfinService) async {
        guard mediaSourceID == nil, let prepared, !prepared.versionResolved, let match = prepared.match else { return }
        self.prepared?.versionResolved = true
        guard let versions = try? await service.mediaVersions(for: item) else { return }
        mediaSourceID = PlayerContinuationMath.matchingVersion(current: match, in: versions.map(Self.version))
    }

    private static func version(_ version: MediaVersion) -> PlayerContinuationMath.Version {
        .init(id: version.id, title: version.title, technicalLine: version.technicalLine)
    }

    // MARK: Segments

    /// Starts the segment loader. Playback never waits for it.
    private func loadSegments(service: JellyfinService, session: PlaybackSession) {
        segmentTask?.cancel()
        skipState = SkipSegmentState(position: session.startSeconds)
        let duration = session.durationSeconds ?? 0
        if let fake = PlayerLaunchHook.fakeSegments(duration: duration) {
            segments = SkipSegmentPlan.merge(jellyfin: fake, online: [], duration: duration)
            return
        }
        if let ready = prepared?.segments {
            segments = ready
            return
        }
        let values = preferences
        let item = item
        segmentTask = Task { [weak self] in
            let stream = SkipSegmentLoader.segments(
                service: service, item: item, session: session, preferences: values,
                providers: SkipTimingProviders.lookups(enabled: values.activeOnlineSources)
            )
            for await plan in stream {
                guard let self, !Task.isCancelled else { return }
                if plan != self.segments { self.segments = plan }
            }
        }
    }

    /// Auto-skips a segment playback just crossed, and keeps the pill on the
    /// segment under the playhead.
    private func updateSkipPrompt(engine: any PlayerEngine, now: Double) {
        let time = effectiveTime
        let actions = preferences.actions
        if !scrubbing, let crossed = skipState.autoSkip(advancingTo: time, segments: segments, actions: actions) {
            if nextEpisode != nil, SkipSegmentPlan.creditsReachEnd(crossed, duration: engine.duration) {
                // Skipping credits that run to the end is moving on. With
                // autoplay off, the Up Next card offers it instead.
                requestAutomaticAdvance()
                return
            }
            engineSeek(to: crossed.end)
            PlayerHaptics.selection()
            undoUntil = now + PlayerContinuationMath.undoWindow
            showPrompt(SkipPrompt(segment: crossed, undo: true), now: now)
            AccessibilityNotification.Announcement(crossed.kind.skippedAnnouncement).post()
            return
        }

        if let until = undoUntil, skipPrompt?.undo == true {
            if now < until { return }
            undoUntil = nil
        }

        if let active = skipState.active(at: time, segments: pillSegments, actions: actions) {
            if let current = skipPrompt, !current.undo, current.segment.kind == active.kind,
               current.segment.start < active.end, active.start < current.segment.end {
                // The same segment, perhaps with new edges from a re-merge.
                if current.segment != active { skipPrompt = SkipPrompt(segment: active, undo: false) }
                if !skipPromptActive { skipPromptActive = true }
            } else {
                showPrompt(SkipPrompt(segment: active, undo: false), now: now)
                if !upNextVisible {
                    AccessibilityNotification.Announcement("\(active.kind.skipLabel) available").post()
                }
            }
        } else if skipPromptActive {
            skipPromptActive = false
        }

        let holding = skipPromptActive && (PlayerAccessibility.voiceOverRunning || now - skipShownAt < PlayerContinuationMath.skipPillHold)
        if skipPromptHolding != holding { skipPromptHolding = holding }
    }

    private func showPrompt(_ prompt: SkipPrompt, now: Double) {
        skipShownAt = now
        skipPrompt = prompt
        skipPromptActive = true
        skipPromptHolding = true
    }

    /// The pill's action: skip the segment, or take an auto-skip back.
    func activateSkipPrompt() {
        guard let prompt = skipPrompt, skipPromptActive else { return }
        bumpAutoHide()
        if prompt.undo {
            // The segment is offered again and only asks from now on.
            skipState.undoSkip(prompt.segment)
            undoUntil = nil
            engineSeek(to: prompt.segment.start)
            skipShownAt = ProcessInfo.processInfo.systemUptime
            skipPrompt = SkipPrompt(segment: prompt.segment, undo: false)
        } else if nextEpisode != nil, SkipSegmentPlan.creditsReachEnd(prompt.segment, duration: duration) {
            playNext()
        } else {
            // Marked before the seek: late position updates can land a few
            // frames before the segment's end.
            skipState.markSkipped(prompt.segment)
            engineSeek(to: prompt.segment.end)
            skipPromptActive = false
        }
    }

    // MARK: Next episode

    /// Looks up the next episode and the server's autoplay setting.
    private func startContinuation() {
        guard item.kind == .episode else { return }
        if let title = nuvio?.title {
            autoplay = run.autoplay ?? true
            continuationTask = Task { [weak self, metadata = appModel.metadataSettings.client] in
                guard let next = await NuvioCatalog.next(after: title, metadata: metadata), !Task.isCancelled,
                      let self, !self.closed else { return }
                self.nuvioNext = next.title
                self.nextStill = next.still
                self.nextEpisode = next.item
            }
            return
        }
        guard let service = appModel.service else { return }
        let item = item
        let run = run
        continuationTask = Task { [weak self] in
            async let nextRequest = service.nextEpisode(after: item)
            if run.autoplay == nil {
                run.autoplay = (try? await service.nextEpisodeAutoplay()) ?? true
            }
            let next = try? await nextRequest
            guard let self, !self.closed, !Task.isCancelled else { return }
            self.autoplay = run.autoplay ?? true
            self.nextEpisode = next
        }
    }

    /// The Up Next card: when it shows, its countdown, and the end of the file.
    private func updateUpNext(engine: any PlayerEngine) {
        guard let next = nextEpisode else { return }
        let duration = engine.duration
        guard duration > 0 else { return }
        let position = effectiveTime
        let cardTime = SkipSegmentPlan.upNextTime(segments: segments, duration: duration)

        if preloadTask == nil, let cardTime,
           PlayerContinuationMath.shouldPreloadNext(position: position, duration: duration, cardTime: cardTime) {
            preload(next)
        }

        if engine.ended {
            switch upNext {
            case .offered where countdown != nil:
                // The countdown ran into the end of the file.
                requestAutomaticAdvance()
                return
            case .hidden, .dismissed, .offered:
                // At the real end a 5 s countdown runs once more.
                if !endCountdownUsed {
                    endCountdownUsed = true
                    showCard(.ended, countdown: autoplay ? SkipSegmentPlan.endCountdown : nil)
                }
            case .ended, .stillWatching, .advancing:
                break
            }
        } else if let cardTime {
            switch upNext {
            case .hidden:
                if SkipSegmentPlan.offersUpNext(at: position, segments: segments, duration: duration) {
                    showCard(.offered, countdown: autoplay ? SkipSegmentPlan.countdownLength(remaining: duration - position) : nil)
                }
            case .offered, .dismissed, .ended:
                // Seeking back before the card hides it. It can come back.
                if position < cardTime - 1 {
                    upNext = .hidden
                    countdown = nil
                    endCountdownUsed = false
                }
            case .stillWatching, .advancing:
                break
            }
        }

        guard let countdown else { return }
        let date = Date.now
        let counting = upNext == .ended || (upNext == .offered && engine.isPlaying)
        let running = autoplay && counting && drawer == nil && !scrubbing && !PlayerAccessibility.voiceOverRunning
        let current = countdown.running == running ? countdown : countdown.setting(running: running, at: date)
        if current != countdown { self.countdown = current }
        if current.running, current.remaining(at: date) <= 0 {
            self.countdown = nil
            requestAutomaticAdvance()
        }
    }

    private func showCard(_ phase: UpNextPhase, countdown seconds: Double?) {
        upNext = phase
        countdown = seconds.map { PlayerCountdown(total: $0, remaining: $0, anchor: .now, running: false) }
        if let nextEpisode, drawer == nil {
            AccessibilityNotification.Announcement("Up next: \(nextEpisode.upNextLine)").post()
        }
    }

    /// Moves on without input: asks "Still watching?" first when the check
    /// is due. Never with autoplay off or while VoiceOver runs.
    private func requestAutomaticAdvance() {
        guard nextEpisode != nil, !closed, autoplay, !PlayerAccessibility.voiceOverRunning else { return }
        switch upNext {
        case .advancing, .stillWatching: return
        default: break
        }
        if run.stillWatching.shouldPrompt() {
            upNext = .stillWatching
            countdown = nil
            AccessibilityNotification.Announcement("Still watching?").post()
            return
        }
        run.stillWatching.recordAutoAdvance()
        advance()
    }

    /// The Next episode button, the card's play button, and Continue.
    func playNext() {
        recordInput()
        advance()
    }

    /// "Watch credits", "Cancel", or Menu on the Siri Remote.
    func dismissUpNext() {
        recordInput()
        bumpAutoHide()
        upNext = .dismissed
        countdown = nil
    }

    /// "Stop" at "Still watching?" closes the player.
    func stopWatching() {
        recordInput()
        onStop?()
    }

    private func advance() {
        guard let next = nextEpisode, !closed, upNext != .advancing else { return }
        upNext = .advancing
        countdown = nil
        var episode = preparedNext ?? PreparedEpisode(item: next, nuvio: nuvioNext.map { NuvioPlayback(title: $0) })
        if !episode.versionResolved { episode.match = currentVersion }
        onAdvance?(self, episode)
    }

    /// Loads the next episode's session, segments and artwork ahead of the
    /// card, and warms its opening bytes.
    private func preload(_ next: MediaItem) {
        if let title = nuvioNext {
            // the sources are looked up now, so the next episode opens at once.
            preloadTask = Task { [weak self] in
                let found = Array(await NuvioStore.shared.bestSources(for: title, grace: 6).prefix(3))
                guard !Task.isCancelled, !found.isEmpty else { return }
                self?.preparedNext = PreparedEpisode(item: next, nuvio: NuvioPlayback(title: title, stream: found[0], others: Array(found.dropFirst())))
            }
            return
        }
        guard let service = appModel.service else { return }
        let match = currentVersion
        let values = preferences
        let artwork = Self.preloadArtwork(for: next, service: service)
        let playback = appModel.playbackPreferences
        preloadTask = Task { [weak self] in
            var episode = PreparedEpisode(item: next, match: match)
            if let match, let versions = try? await service.mediaVersions(for: next) {
                episode.mediaSourceID = PlayerContinuationMath.matchingVersion(current: match, in: versions.map(Self.version))
            }
            episode.versionResolved = true
            if let session = try? await service.playbackSession(for: next, client: .aether, mediaSourceID: episode.mediaSourceID, streamingQuality: values.streamingQuality) {
                episode.session = session
                // the debrid link's first byte takes 2 to 3 s; spend it now
                PlaybackPrefetch.shared.warmNext(session, name: next.name, preferences: playback)
                var plan: [SkipSegment]?
                let stream = SkipSegmentLoader.segments(
                    service: service, item: next, session: session, preferences: values,
                    providers: SkipTimingProviders.lookups(enabled: values.activeOnlineSources)
                )
                for await value in stream { plan = value }
                episode.segments = plan
            }
            for url in artwork {
                _ = await ImagePipeline.shared.image(for: url)
            }
            guard !Task.isCancelled else { return }
            self?.preparedNext = episode
        }
    }

    /// The images the next episode shows first: the loading backdrop and
    /// wordmark, and the card's still.
    private static func preloadArtwork(for item: MediaItem, service: JellyfinService) -> [URL] {
        var urls = stillSources(for: item, service: service).prefix(1).map { $0 }
        if let backdrop = (item.backdrop ?? item.poster).flatMap({ service.imageURL($0, maxWidth: 1920) }) { urls.append(backdrop) }
        if let logo = item.logo.flatMap({ service.imageURL($0, maxWidth: 1200) }) { urls.append(logo) }
        return urls
    }

    /// The episode's own still, then the show's backdrop. Episode items
    /// carry the show's images, so the still is asked for by ID; Jellyfin
    /// serves it without a tag.
    static func stillSources(for item: MediaItem, service: JellyfinService?) -> [URL] {
        guard let service else { return [] }
        var urls: [URL] = []
        if item.kind == .episode, let still = service.imageURL(ImageRef(itemID: item.id, kind: .primary, tag: ""), maxWidth: 480) {
            urls.append(still)
        }
        if let backdrop = (item.backdrop ?? item.poster).flatMap({ service.imageURL($0, maxWidth: 480) }) {
            urls.append(backdrop)
        }
        return urls
    }
}

extension PlayerModel {
    /// "Direct play · 4K HEVC …", for the quality drawer.
    var streamDescription: String? {
        guard let session else { return nil }
        let method = switch session.method {
        case .directPlay: "Direct play"
        case .directStream: "Direct stream"
        case .transcode: "Converting on the server"
        }
        return [method, session.technicalLine].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: Watch party (Jellyfin SyncPlay)

extension PlayerModel: BunoSyncPlayer {
    var syncItemID: String { item.id }
    var syncPosition: Double { effectiveTime }
    var syncIsPlaying: Bool { engine?.isPlaying ?? false }
    var syncIsReady: Bool { (engine?.hasFirstFrame ?? false) && !(engine?.isBuffering ?? true) }
    func syncPlay() { engine?.play() }
    func syncPause() { engine?.pause() }
    func syncSeek(_ seconds: Double) {
        engineSeek(to: seconds)
        skipState.rearm(afterSeekTo: seconds)
    }
    func syncOpen(_ item: MediaItem, at seconds: Double) {
        // the party moved on: open its title here, as Up Next would.
        onAdvance?(self, PreparedEpisode(item: item))
    }
    func syncRate(_ rate: Double) {
        guard !speedBoost else { return }
        engine?.setRate(rate)
    }
}

// MARK: - Addons and plugins

extension PlayerModel {
    /// Finds and opens a source. One picked from the list is the only one
    /// tried; otherwise the best three take turns.
    private func openNuvio(_ playback: NuvioPlayback) async {
        let store = NuvioStore.shared
        let client = appModel.metadataSettings.client
        var title = playback.title
        if title.tmdbID == nil {
            title.tmdbID = await NuvioCatalog.tmdbID(title.contentID, isMovie: title.isMovie, metadata: client)
            guard !closed, !Task.isCancelled else { return }
            nuvio?.title = title
        }
        let lookup = title
        let subtitles = Task { await store.subtitles(for: lookup) }
        var queue: [AddonStream] = playback.stream.map { [$0] + playback.others } ?? []
        if queue.isEmpty { queue = Array(await store.bestSources(for: title).prefix(3)) }
        guard !closed, !Task.isCancelled else { return }
        guard !queue.isEmpty else {
            failNuvio(store.canFindSources ? "No addon had a source this app can play." : "Add an addon that offers streams first.")
            return
        }

        let start: Double
        if let resume = qualityResume { start = resume.position } else {
            let saved = store.progress(for: title).map { $0.isFinished ? 0 : Double($0.position) / 1000 } ?? 0
            let from = saved > 0 ? saved : playback.startSeconds ?? 0
            start = from > 30 ? max(0, from - BunoPlayerPrefs.resumeRewind) : 0
        }
        // the video doesn't wait long for them.
        let found = await TaskDeadline.value(of: subtitles, within: .seconds(2)) ?? []
        for stream in queue {
            guard !closed, !Task.isCancelled else { return }
            if await openNuvio(stream, for: title, at: start, subtitles: found) { return }
            if !closed, !Task.isCancelled { store.failed(stream) }
        }
        guard !closed, !Task.isCancelled else { return }
        failNuvio(queue.count > 1 ? "The best sources didn't play. Pick another." : "That source didn't play. Pick another.")
    }

    private func failNuvio(_ reason: String) {
        loadFailed = true
        onSourcesFailed?(self, reason)
    }

    /// True once the stream plays, or when the player closed meanwhile.
    private func openNuvio(_ stream: AddonStream, for title: NuvioTitle, at start: Double, subtitles: [AddonSubtitle]) async -> Bool {
        guard let url = stream.url else { return false }
        var seen = Set<URL>(), perLanguage: [String: Int] = [:]
        let external = (stream.subtitles + subtitles).filter { subtitle in
            guard seen.insert(subtitle.url).inserted, perLanguage[subtitle.language, default: 0] < 4 else { return false }
            perLanguage[subtitle.language, default: 0] += 1
            return true
        }.prefix(60).enumerated().map { index, subtitle in
            ExternalSubtitle(streamIndex: 1000 + index, url: subtitle.url, language: subtitle.language, title: subtitle.name)
        }
        let session = PlaybackSession(itemID: item.id, mediaSourceID: stream.id, playSessionID: nil, url: url, httpHeaders: stream.headers,
                                      method: .directPlay, startSeconds: start, externalSubtitles: external,
                                      technicalLine: stream.facts.line, hasSegments: false)
        // Aether reads nearly everything; AVPlayer is the second way in for what it also knows.
        let kind = url.pathExtension.lowercased()
        var engines: [any PlayerEngine] = []
        if let aether = try? AetherPlayerEngine() { engines.append(aether) }
        if engines.isEmpty || ["m3u8", "mp4", "m4v", "mov"].contains(kind) { engines.append(AVPlayerEngine()) }
        for engine in engines {
            trackSelection.reset(account: appModel.service?.session ?? Self.nuvioAccount, seriesID: item.seriesID ?? title.contentID,
                                 fresh: appModel.service == nil ? Self.nuvioTracks : nil, carry: qualityResume?.tracks)
            self.session = session
            schedule = PlaybackReportSchedule(resumePosition: start)
            skipState = SkipSegmentState(position: start)
            self.engine = engine
            progressed = false
            progressStart = nil
            scrubPreviews.attach(engine)
            engine.videoFit = qualityResume?.fit ?? BunoPlayerPrefs.defaultFit
            if let resume = qualityResume { engine.setRate(resume.rate) }
            else if BunoPlayerPrefs.rememberSpeed, BunoPlayerPrefs.lastSpeed != 1 { engine.setRate(BunoPlayerPrefs.lastSpeed) }
            // a dead link can hang, so it gets half a minute.
            nuvioTimedOut = false
            nuvioOpenedAt = ProcessInfo.processInfo.systemUptime
            let limit = Task { [weak self] in
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self, self.engine === engine, !engine.hasFirstFrame else { return }
                self.nuvioTimedOut = true
                engine.stop()
            }
            defer { limit.cancel() }
            do {
                try await engine.load(PlayerLoadRequest(session: session, nowPlaying: PlayerNowPlaying(
                    title: metadata.title, subtitle: metadata.metadataLine, artwork: metadata.artwork), autoplay: qualityResume?.autoplay ?? true))
                guard !closed, !Task.isCancelled, self.engine === engine else { return true }
                if !nuvioTimedOut, !engine.failed {
                    qualityResume = nil
                    trackSelection.ready = true
                    trackSelection.apply(engine: engine, session: session)
                    nuvio?.stream = stream
                    nuvio?.others = []
                    return true
                }
            } catch {
                guard !closed, !Task.isCancelled else { return true }
            }
            engine.stop()
            self.engine = nil
            self.session = nil
            if nuvioTimedOut { return false }
        }
        return false
    }

    /// Once a source really plays: it counts for its addon, and the online
    /// skip timings are looked up for its length. One that breaks before
    /// that goes back to the list.
    private func watchNuvio(_ engine: any PlayerEngine) {
        guard let playback = nuvio, startTask == nil else { return }
        let stalled = !engine.hasFirstFrame && ProcessInfo.processInfo.systemUptime - nuvioOpenedAt > 40
        if engine.failed || stalled, !progressed, !loadFailed {
            if let stream = playback.stream { NuvioStore.shared.failed(stream) }
            failNuvio("That source didn't play. Pick another.")
            return
        }
        guard progressed, segmentTask == nil, engine.duration > 0 else { return }
        if let stream = playback.stream { NuvioStore.shared.played(stream, for: playback.title) }
        let title = playback.title, values = preferences
        let query = SkipTimingQuery(kind: title.isMovie ? .movie : .episode, imdbID: AddonTitles.isIMDb(title.contentID) ? title.contentID : nil,
                                    tmdbID: title.tmdbID, season: title.season, episode: title.episode, durationSeconds: engine.duration)
        segmentTask = Task { [weak self] in
            guard query.imdbID != nil || query.tmdbID != nil else { return }
            for await plan in SkipSegmentLoader.segments(query: query, preferences: values,
                                                         providers: SkipTimingProviders.lookups(enabled: values.activeOnlineSources)) {
                guard let self, !Task.isCancelled else { return }
                if plan != self.segments { self.segments = plan }
            }
        }
    }

    /// Saves the position, and tells Trakt when playing starts, pauses and stops.
    private func recordNuvio(_ title: NuvioTitle, _ sample: PlaybackReportSchedule.Sample, final: Bool) {
        let done = sample.ended || SkipSegmentPlan.completesItem(position: sample.position, duration: sample.duration, creditsStart: creditsStart)
        // the account hears about it on a pause or the end, and once a minute in between.
        let now = ProcessInfo.processInfo.systemUptime
        let sends = final || (!sample.paused && now - nuvioSaved > 60)
        if sends { nuvioSaved = now }
        NuvioStore.shared.record(title, position: sample.position, duration: sample.duration, ended: done, final: sends)
        let action: TraktScrobbler.Action = closed || sample.ended || engine == nil || (final && !sample.paused) ? .stop : sample.paused ? .pause : .start
        guard action != scrobbled, scrobbled != nil || action == .start else { return }
        scrobbled = action == .stop ? nil : action
        TraktScrobbler.shared.send(action, title, progress: done ? max(0.9, sample.position / sample.duration) : sample.position / sample.duration)
    }

    /// Remembers track choices for Nuvio when there is no Jellyfin account.
    private static var nuvioAccount: StoredSession {
        StoredSession(server: URL(string: "nuvio://tracks")!, serverName: nil, userID: NuvioCatalog.profileKey, userName: "", accessToken: "", deviceID: "")
    }

    private static var nuvioTracks: TrackPreferences {
        let language = NuvioStore.shared.language
        return TrackPreferences(audioLanguage: language.isEmpty ? nil : language, playDefaultAudio: language.isEmpty)
    }
}
