@_exported import NavigatorPlayerCore
import CoreGraphics
import Foundation
import NavigatorKit
import Observation

#if canImport(UIKit)
import AVKit
import UIKit
#endif

/// Where playback is. `failed` carries a short kind for logs, never a URL.
public enum PlayerStatus: Equatable, Sendable {
    case idle
    case loading
    case playing
    case paused
    case ended
    case failed(String)

    public var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}

/// An audio or subtitle track as the engine reports it.
public struct PlayerTrack: Identifiable, Hashable, Sendable {
    public var id: Int
    public var name: String?
    public var language: String?
    public var codec: String?
    public var isDefault: Bool
    public var isForced: Bool
    // parity: player.subtitle-external
    public var isExternal: Bool
    public var serverStreamIndex: Int?

    public init(id: Int, name: String?, language: String?, codec: String?, isDefault: Bool = false, isForced: Bool = false, isExternal: Bool = false, serverStreamIndex: Int? = nil) {
        self.id = id
        self.name = name
        self.language = language
        self.codec = codec
        self.isDefault = isDefault
        self.isForced = isForced
        self.isExternal = isExternal
        self.serverStreamIndex = serverStreamIndex
    }

    public var selectionOption: TrackOption {
        TrackOption(id: id, language: language, codec: codec, title: name,
                    isDefault: isDefault, isForced: isForced, isExternal: isExternal, serverIndex: serverStreamIndex)
    }

    /// The label, detail and flag the drawer shows.
    public func display(index: Int) -> PlayerTrackDisplay {
        PlayerTrackLanguage.display(name: name, language: language, codec: codec, index: index)
    }
}

/// A picture subtitle the host draws over the video.
public struct PlayerSubtitleBitmap: Identifiable, @unchecked Sendable {
    public var id: String
    public var image: CGImage
    /// Normalized to the canvas, top-left origin.
    public var position: CGRect
    public var canvasSize: CGSize

    public init(id: String, image: CGImage, position: CGRect, canvasSize: CGSize) {
        self.id = id
        self.image = image
        self.position = position
        self.canvasSize = canvasSize
    }
}

/// What the system shows in Control Center and on the lock screen.
public struct PlayerNowPlaying: Sendable {
    public var title: String
    public var subtitle: String?
    public var artwork: URL?

    public init(title: String, subtitle: String? = nil, artwork: URL? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.artwork = artwork
    }
}

/// Everything an engine needs to open one stream.
public struct PlayerLoadRequest: Sendable {
    public var url: URL
    public var headers: [String: String]
    public var startSeconds: Double
    public var externalSubtitles: [ExternalSubtitle]
    public var nowPlaying: PlayerNowPlaying
    public var autoplay: Bool
    public var isLive = false
    /// Seconds to stay behind a live stream, for one that keeps stalling.
    public var liveCushion: Double?
    /// Hand a live HLS address to AVPlayer, as Safari does. Off: the engine
    /// reads the playlist itself, which forgives more.
    public var liveNativeHLS = false

    public init(url: URL, headers: [String: String] = [:], startSeconds: Double = 0, externalSubtitles: [ExternalSubtitle] = [], nowPlaying: PlayerNowPlaying, autoplay: Bool = true) {
        self.url = url
        self.headers = headers
        self.startSeconds = startSeconds
        self.externalSubtitles = externalSubtitles
        self.nowPlaying = nowPlaying
        self.autoplay = autoplay
    }

    public init(session: PlaybackSession, nowPlaying: PlayerNowPlaying, autoplay: Bool = true) {
        self.init(
            url: session.url,
            headers: session.httpHeaders,
            startSeconds: session.startSeconds,
            externalSubtitles: session.externalSubtitles,
            nowPlaying: nowPlaying,
            autoplay: autoplay
        )
        isLive = session.isLive
    }
}

/// The small surface the player UI drives. AetherEngine is the main
/// implementation; AVPlayer is the fallback. Implementations are
/// `@Observable`, so views re-render only for the values they read.
@MainActor
public protocol PlayerEngine: AnyObject, Observable {
    /// The device profile to ask the server for.
    var client: PlaybackClient { get }
    var status: PlayerStatus { get }
    /// The playback clock in seconds, about 10 Hz.
    var position: Double { get }
    var duration: Double { get }
    /// The end of the buffered range, in seconds.
    var buffered: Double { get }
    var hasFirstFrame: Bool { get }
    var isBuffering: Bool { get }
    var canSeek: Bool { get }
    var rate: Double { get }
    /// The highest speed this session supports.
    var maxRate: Double { get }
    var audioTracks: [PlayerTrack] { get }
    var subtitleTracks: [PlayerTrack] { get }
    var selectedAudioTrackID: Int? { get }
    var selectedSubtitleTrackID: Int? { get }
    /// Text subtitles due now, which the host draws in its own style.
    var subtitleText: String { get }
    /// Picture subtitles due now.
    var subtitleBitmaps: [PlayerSubtitleBitmap] { get }
    /// Chapters from the container.
    var chapters: [PlayerChapter] { get }
    /// Fit, fill or stretch the picture.
    var videoFit: PlayerVideoFit { get set }

    func load(_ request: PlayerLoadRequest) async throws
    func play()
    func pause()
    func seek(to seconds: Double) async
    func setRate(_ rate: Double)
    func selectAudioTrack(_ id: Int)
    /// Nil turns subtitles off.
    func selectSubtitleTrack(_ id: Int?)

    /// The viewer's subtitle timing in seconds, positive for later. See
    /// `PlayerSyncMath`. Reset to 0 by every new load.
    var subtitleDelay: Double { get }
    /// Whether the selected subtitle track can be retimed. Subtitles the
    /// system draws itself cannot.
    var supportsSubtitleDelay: Bool { get }
    func setSubtitleDelay(_ seconds: Double)
    /// The viewer's audio delay in seconds, positive for later.
    var audioDelay: Double { get }
    var supportsAudioDelay: Bool { get }
    func setAudioDelay(_ seconds: Double)

    /// A preview frame for the scrub bar and chapter list, or nil for time only.
    func thumbnail(at seconds: Double, maxWidth: Int) async -> CGImage?
    /// Opens what the next `thumbnail(at:maxWidth:)` reads from, at the start
    /// of a scrub, so the first preview does not wait for a cold open.
    func prewarmThumbnails()
    func stop()

    #if canImport(UIKit)
    /// The view that shows the picture. Created once per engine.
    func makeVideoView() -> UIView
    /// Where the picture sits inside `bounds`, for placing picture subtitles.
    func pictureRect(in bounds: CGRect) -> CGRect
    /// The coded video size, for placing picture subtitles.
    var codedVideoSize: CGSize { get }
    /// A Picture in Picture controller for the current route, or nil.
    func makePictureInPictureController() -> AVPictureInPictureController?
    /// Tell the engine Picture in Picture started or stopped.
    func setPictureInPictureActive(_ active: Bool)
    /// A token that changes whenever a new PiP controller is needed.
    var pictureInPictureSourceID: Int { get }
    /// Tell the engine whether the AirPlay receiver the viewer picked
    /// shows video (a TV), as far as the host can tell.
    func setAirPlayReceiverShowsVideo(_ shows: Bool)
    #endif
}

public extension PlayerEngine {
    var isPlaying: Bool { status == .playing }
    var ended: Bool { status == .ended }
    var failed: Bool { status.isFailed }
    /// Speeds this session can play, from the shared list.
    var supportedSpeeds: [Double] { PlayerTimelineMath.speeds.filter { $0 <= maxRate + 0.001 } }

    #if canImport(UIKit)
    // avplayer hands the receiver the stream itself, so only aether needs to know
    func setAirPlayReceiverShowsVideo(_ shows: Bool) {}
    #endif
}
