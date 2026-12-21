#if canImport(UIKit)
import AVFoundation
import AVKit
import MediaPlayer
import NavigatorKit
import Observation
import UIKit

/// The fallback player on AVPlayer. It asks the server for an HLS
/// transcode when the file is not MP4 or MOV with codecs Apple decodes.
/// Embedded subtitles draw through AVPlayer; external WebVTT files draw in
/// the host's style.
@MainActor
@Observable
public final class AVPlayerEngine: PlayerEngine {
    public let client = PlaybackClient.avPlayer

    public private(set) var status = PlayerStatus.idle
    public private(set) var position = 0.0
    public private(set) var duration = 0.0
    public private(set) var buffered = 0.0
    public private(set) var hasFirstFrame = false
    public private(set) var isBuffering = false
    public private(set) var canSeek = false
    public private(set) var rate = 1.0
    public let maxRate = 2.0
    public private(set) var audioTracks: [PlayerTrack] = []
    public private(set) var subtitleTracks: [PlayerTrack] = []
    public private(set) var selectedAudioTrackID: Int?
    public private(set) var selectedSubtitleTrackID: Int?
    public private(set) var subtitleText = ""
    public let subtitleBitmaps: [PlayerSubtitleBitmap] = []
    public private(set) var chapters: [PlayerChapter] = []
    public private(set) var pictureInPictureSourceID = 0
    public private(set) var codedVideoSize = CGSize.zero
    public private(set) var subtitleDelay = 0.0
    // avplayer offers no audio delay control, see AetherEngine+AudioDelay
    public let audioDelay = 0.0
    public let supportsAudioDelay = false

    /// Only external WebVTT files draw in the host, so only they can be
    /// retimed. AVPlayer draws the file's own subtitles itself.
    public var supportsSubtitleDelay: Bool {
        selectedSubtitleTrackID.map { externalCues[$0] != nil } ?? false
    }

    public var videoFit = PlayerVideoFit.fit {
        didSet { layerView?.playerLayer.videoGravity = videoFit.gravity }
    }

    // parity: player.background-audio
    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var layerView: PlayerLayerView?
    @ObservationIgnored private var request: PlayerLoadRequest?
    @ObservationIgnored private var asset: AVURLAsset?
    @ObservationIgnored private var audioGroup: AVMediaSelectionGroup?
    @ObservationIgnored private var legibleGroup: AVMediaSelectionGroup?
    @ObservationIgnored private var externalCues: [Int: [PlayerTextCue]] = [:]
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var wantsPlayback = true
    @ObservationIgnored private var ended = false
    @ObservationIgnored private var failure: String?
    @ObservationIgnored private var nowPlayingSession: MPNowPlayingSession?

    /// External subtitle ids start here, after the file's own options.
    static let externalIDBase = 10_000

    public init() {
        player.appliesMediaSelectionCriteriaAutomatically = false
    }

    // MARK: Loading

    public func load(_ request: PlayerLoadRequest) async throws {
        self.request = request
        // timing belongs to one file, so a new load starts from the original
        subtitleDelay = 0
        wantsPlayback = request.autoplay
        ended = false
        failure = nil
        hasFirstFrame = false
        status = .loading
        configureAudioSession()

        let options: [String: Any]? = request.headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": request.headers]
        let asset = AVURLAsset(url: request.url, options: options)
        self.asset = asset
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 30
        observe(item)
        player.replaceCurrentItem(with: item)
        startClock()
        publishNowPlaying(request.nowPlaying)

        do {
            let (playable, loadedDuration) = try await asset.load(.isPlayable, .duration)
            guard self.asset === asset else { throw CancellationError() }
            guard playable else { throw JellyfinService.ServiceError.noPlayableSource }
            if loadedDuration.isNumeric { duration = loadedDuration.seconds }
            audioGroup = try? await asset.loadMediaSelectionGroup(for: .audible)
            legibleGroup = try? await asset.loadMediaSelectionGroup(for: .legible)
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let size = try? await track.load(.naturalSize) {
                codedVideoSize = size
            }
            chapters = await Self.loadChapters(asset)
            await loadExternalSubtitles(request.externalSubtitles)
            guard self.asset === asset else { throw CancellationError() }
            publishTracks()
            if request.startSeconds > 1 {
                await player.currentItem?.seek(to: CMTime(seconds: request.startSeconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            }
            if wantsPlayback { player.playImmediately(atRate: Float(rate)) }
            tick()
        } catch {
            if error is CancellationError { throw error }
            failure = "avplayer"
            tick()
            throw error
        }
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
    }

    private func observe(_ item: AVPlayerItem) {
        observations = [
            item.observe(\.status, options: [.new]) { [weak self] _, change in
                let failed = change.newValue == .failed
                MainActor.assumeIsolated {
                    if failed { self?.failure = "avplayer" }
                    self?.tick()
                }
            },
        ]
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.ended = true
                self?.tick()
            }
        }
    }

    private func startClock() {
        guard timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    // MARK: Transport

    public func play() {
        wantsPlayback = true
        if ended {
            ended = false
            player.seek(to: .zero)
        }
        player.playImmediately(atRate: Float(rate))
        tick()
    }

    public func pause() {
        wantsPlayback = false
        player.pause()
        tick()
    }

    public func seek(to seconds: Double) async {
        guard seconds.isFinite, let item = player.currentItem else { return }
        ended = false
        position = max(0, seconds)
        await item.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        tick()
    }

    public func setRate(_ rate: Double) {
        self.rate = min(rate, maxRate)
        player.defaultRate = Float(self.rate)
        if player.rate != 0 { player.rate = Float(self.rate) }
    }

    public func selectAudioTrack(_ id: Int) {
        guard let audioGroup, audioGroup.options.indices.contains(id) else { return }
        player.currentItem?.select(audioGroup.options[id], in: audioGroup)
        publishTracks()
    }

    public func selectSubtitleTrack(_ id: Int?) {
        if let legibleGroup {
            if let id, legibleGroup.options.indices.contains(id) {
                player.currentItem?.select(legibleGroup.options[id], in: legibleGroup)
            } else {
                player.currentItem?.select(nil, in: legibleGroup)
            }
        }
        selectedSubtitleTrackID = id
        publishTracks()
        tick()
    }

    public func setSubtitleDelay(_ seconds: Double) {
        subtitleDelay = PlayerSyncMath.normalize(seconds)
        tick()
    }

    public func setAudioDelay(_ seconds: Double) {}

    public func stop() {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        observations = []
        player.pause()
        player.replaceCurrentItem(with: nil)
        asset = nil
        request = nil
        nowPlayingSession = nil
        status = .idle
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: Stills

    public func thumbnail(at seconds: Double, maxWidth: Int) async -> CGImage? {
        guard let asset, seconds.isFinite, seconds >= 0 else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxWidth, height: maxWidth)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
        return try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }

    /// `AVAssetImageGenerator` reads through the asset the player already
    /// opened, so there is nothing to warm.
    public func prewarmThumbnails() {}

    // MARK: Video surface

    public func makeVideoView() -> UIView {
        if let layerView { return layerView }
        let view = PlayerLayerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = videoFit.gravity
        observations.append(view.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] _, change in
            let ready = change.newValue == true
            MainActor.assumeIsolated {
                if ready { self?.hasFirstFrame = true }
            }
        })
        layerView = view
        pictureInPictureSourceID += 1
        return view
    }

    public func pictureRect(in bounds: CGRect) -> CGRect {
        if let rect = layerView?.playerLayer.videoRect, !rect.isEmpty { return rect }
        if videoFit == .stretch { return bounds }
        return SubtitleBitmapLayout.pictureRect(bounds: bounds, displaySize: codedVideoSize, fill: videoFit == .fill)
    }

    public func makePictureInPictureController() -> AVPictureInPictureController? {
        guard AVPictureInPictureController.isPictureInPictureSupported(), let layerView else { return nil }
        return AVPictureInPictureController(playerLayer: layerView.playerLayer)
    }

    public func setPictureInPictureActive(_ active: Bool) {}

    // MARK: Status

    private func tick() {
        let item = player.currentItem
        let next: PlayerStatus
        if let failure {
            next = .failed(failure)
        } else if ended {
            next = .ended
        } else if item == nil || item?.status == .unknown {
            next = request == nil ? .idle : .loading
        } else if player.timeControlStatus == .paused {
            next = wantsPlayback ? .loading : .paused
        } else {
            next = .playing
        }
        if status != next { status = next }

        let time = player.currentTime().seconds
        let clock = time.isFinite ? max(0, time) : 0
        if position != clock { position = clock }
        if let item, item.duration.isNumeric, item.duration.seconds > 0, duration != item.duration.seconds {
            duration = item.duration.seconds
        }
        let loaded = item?.loadedTimeRanges.map(\.timeRangeValue).first { $0.containsTime(player.currentTime()) }
        let end = loaded.map { ($0.end.seconds * 2).rounded(.down) / 2 } ?? 0
        if buffered != end { buffered = end }
        let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if isBuffering != waiting { isBuffering = waiting }
        let seekable = item?.seekableTimeRanges.isEmpty == false
        if canSeek != seekable { canSeek = seekable }

        publishCurrentSelection()
        let text: String
        if let id = selectedSubtitleTrackID, let cues = externalCues[id] {
            // a later offset shows each line after its time, so look up an earlier clock
            text = WebVTT.activeText(cues, at: clock - subtitleDelay)
        } else {
            text = ""
        }
        if subtitleText != text { subtitleText = text }
    }

    private func publishTracks() {
        let audio = audioGroup?.options.enumerated().map { index, option in
            PlayerTrack(id: index, name: option.displayName, language: option.extendedLanguageTag ?? option.locale?.identifier, codec: nil, isDefault: option == audioGroup?.defaultOption)
        } ?? []
        let legible = legibleGroup?.options.enumerated().map { index, option in
            PlayerTrack(id: index, name: option.displayName, language: option.extendedLanguageTag ?? option.locale?.identifier, codec: nil, isDefault: option == legibleGroup?.defaultOption, isForced: option.hasMediaCharacteristic(.containsOnlyForcedSubtitles))
        } ?? []
        let external = request?.externalSubtitles.map { subtitle in
            PlayerTrack(id: Self.externalIDBase + subtitle.streamIndex, name: subtitle.title, language: subtitle.language, codec: subtitle.codec, isDefault: subtitle.isDefault, isForced: subtitle.isForced, isExternal: true, serverStreamIndex: subtitle.streamIndex)
        } ?? []
        if audioTracks != audio { audioTracks = audio }
        let subtitles = legible + external.filter { externalCues[$0.id] != nil }
        if subtitleTracks != subtitles { subtitleTracks = subtitles }
        publishCurrentSelection()
    }

    private func publishCurrentSelection() {
        let item = player.currentItem
        if let audioGroup, let option = item?.currentMediaSelection.selectedMediaOption(in: audioGroup) {
            let selected = audioGroup.options.firstIndex(of: option)
            if selectedAudioTrackID != selected { selectedAudioTrackID = selected }
        } else if !audioTracks.isEmpty, selectedAudioTrackID == nil {
            selectedAudioTrackID = 0
        }
        if selectedSubtitleTrackID.map({ externalCues[$0] != nil }) != true {
            let selected = legibleGroup.flatMap { group in
                item?.currentMediaSelection.selectedMediaOption(in: group).flatMap { group.options.firstIndex(of: $0) }
            }
            if selectedSubtitleTrackID != selected { selectedSubtitleTrackID = selected }
        }
    }

    private func loadExternalSubtitles(_ subtitles: [ExternalSubtitle]) async {
        externalCues = [:]
        for subtitle in subtitles {
            guard let data = await PlayerResourceData.load(subtitle.url),
                  let text = String(data: data, encoding: .utf8)
            else { continue }
            let cues = WebVTT.parse(text)
            if !cues.isEmpty { externalCues[Self.externalIDBase + subtitle.streamIndex] = cues }
        }
    }

    private static func loadChapters(_ asset: AVURLAsset) async -> [PlayerChapter] {
        guard let locales = try? await asset.load(.availableChapterLocales), let locale = locales.first,
              let groups = try? await asset.loadChapterMetadataGroups(withTitleLocale: locale, containingItemsWithCommonKeys: [.commonKeyTitle])
        else { return [] }
        var chapters: [PlayerChapter] = []
        for (index, group) in groups.enumerated() {
            let title = try? await group.items.first?.load(.stringValue)
            chapters.append(PlayerChapter(title: title ?? "Chapter \(index + 1)", time: group.timeRange.start.seconds))
        }
        return chapters
    }

    // MARK: Now Playing

    private func publishNowPlaying(_ item: PlayerNowPlaying) {
        let session = MPNowPlayingSession(players: [player])
        session.automaticallyPublishesNowPlayingInfo = true
        session.nowPlayingInfoCenter.nowPlayingInfo = AetherPlayerEngine.nowPlayingInfo(item, artwork: nil)
        let commands = session.remoteCommandCenter
        commands.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.play() }
            return .success
        }
        commands.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.pause() }
            return .success
        }
        commands.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.status == .playing { self.pause() } else { self.play() }
            }
            return .success
        }
        let step = NSNumber(value: PlayerTimelineMath.seekStep)
        commands.skipForwardCommand.preferredIntervals = [step]
        commands.skipBackwardCommand.preferredIntervals = [NSNumber(value: PlayerTimelineMath.seekBackStep)]
        commands.skipForwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.seek(to: self.position + PlayerTimelineMath.seekStep) }
            }
            return .success
        }
        commands.skipBackwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.seek(to: max(0, self.position - PlayerTimelineMath.seekBackStep)) }
            }
            return .success
        }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let target = event.positionTime
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.seek(to: target) }
            }
            return .success
        }
        session.becomeActiveIfPossible()
        nowPlayingSession = session

        guard let url = item.artwork else { return }
        Task { [weak self] in
            guard let artwork = await NowPlayingArtwork.load(url), let self, self.nowPlayingSession === session else { return }
            session.nowPlayingInfoCenter.nowPlayingInfo = AetherPlayerEngine.nowPlayingInfo(item, artwork: artwork)
        }
    }
}

/// A view backed by an `AVPlayerLayer`, so the layer follows the view's size.
final class PlayerLayerView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
#endif
