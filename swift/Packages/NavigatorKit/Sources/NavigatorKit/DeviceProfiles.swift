import Foundation
import JellyfinAPI

/// The device profiles Navigator sends with PlaybackInfo, one per player.
enum DeviceProfiles {
    static let maxBitrate = 200_000_000

    static func profile(for client: PlaybackClient, streamingQuality: StreamingQuality = .original) -> DeviceProfile {
        var profile = switch client {
        case .aether: aether
        case .avPlayer: avPlayer
        }
        // keep the static bitrate limit unchanged for original files and downloads.
        if let cap = streamingQuality.maxBitrate { profile.maxStreamingBitrate = cap }
        // BunoFlix: resolution and audio channel caps from Settings > Playback.
        var codecs: [CodecProfile] = []
        if let width = BunoPlaybackCaps.maxWidth {
            codecs.append(CodecProfile(conditions: [
                ProfileCondition(condition: .lessThanEqual, isRequired: false, property: .width, value: "\(width)"),
            ], type: .video))
        }
        if let channels = BunoPlaybackCaps.maxChannels {
            codecs.append(CodecProfile(conditions: [
                ProfileCondition(condition: .lessThanEqual, isRequired: false, property: .audioChannels, value: "\(channels)"),
            ], type: .videoAudio))
            var fallback = hlsFallback
            fallback.maxAudioChannels = "\(channels)"
            profile.transcodingProfiles = [fallback]
        }
        if !codecs.isEmpty { profile.codecProfiles = codecs }
        return profile
    }

    /// AetherEngine demuxes with FFmpeg and decodes with VideoToolbox or
    /// dav1d, so it plays the file the server already has. The mobile app
    /// direct plays every Jellyfin file for the same reason.
    static let aether = DeviceProfile(
        directPlayProfiles: [
            DirectPlayProfile(
                audioCodec: "aac,ac3,eac3,truehd,dts,dca,flac,alac,opus,vorbis,mp3,mp2,pcm_s16le,pcm_s24le,pcm_s32le,pcm_f32le,pcm_bluray",
                container: "mkv,webm,mp4,m4v,mov,ts,m2ts,mts,mpegts,avi,mpg,mpeg,vob,ogv,ogg,3gp,flv,wmv,asf",
                type: .video,
                videoCodec: "h264,hevc,av1,vp9,vp8,mpeg2video,mpeg4,vc1,msmpeg4v3,h263"
            ),
        ],
        maxStaticBitrate: maxBitrate,
        maxStreamingBitrate: maxBitrate,
        name: "Navigator AetherEngine",
        subtitleProfiles: [
            // The engine reads text and bitmap subtitles inside the file.
            "srt", "subrip", "ass", "ssa", "vtt", "webvtt", "mov_text", "tx3g", "pgs", "pgssub", "dvdsub", "dvbsub", "dvb_subtitle",
        ].map { SubtitleProfile(format: $0, method: .embed) } + [
            // Text files next to the video load as WebVTT.
            "srt", "subrip", "ass", "ssa", "vtt", "webvtt",
        ].map { SubtitleProfile(format: $0, method: .external) },
        transcodingProfiles: [hlsFallback]
    )

    /// AVPlayer direct plays MP4 and MOV with codecs Apple decodes, and takes
    /// the server's HLS transcode for everything else.
    static let avPlayer = DeviceProfile(
        directPlayProfiles: [
            DirectPlayProfile(audioCodec: "aac,ac3,eac3,mp3,alac,flac", container: "mp4,m4v,mov", type: .video, videoCodec: "h264,hevc"),
        ],
        maxStaticBitrate: maxBitrate,
        maxStreamingBitrate: maxBitrate,
        name: "Navigator AVPlayer",
        subtitleProfiles: [
            SubtitleProfile(format: "mov_text", method: .embed),
            SubtitleProfile(format: "tx3g", method: .embed),
            SubtitleProfile(format: "vtt", method: .hls),
        ] + ["srt", "subrip", "ass", "ssa", "vtt", "webvtt"].map { SubtitleProfile(format: $0, method: .external) },
        transcodingProfiles: [hlsFallback]
    )

    /// For live channels. Jellyfin only offers MPEG-TS segments for M3U and
    /// HDHomeRun tuners unless told otherwise, and drops every other format
    /// from the request. With MP4 alone nothing is left, and the address it
    /// then answers with cannot play. This is what its own website sends.
    static func live(for client: PlaybackClient, streamingQuality: StreamingQuality) -> DeviceProfile {
        var profile = profile(for: client, streamingQuality: streamingQuality)
        profile.transcodingProfiles = [liveHLS] + (profile.transcodingProfiles ?? [])
        return profile
    }

    private static var liveHLS: TranscodingProfile {
        var live = hlsFallback
        live.container = "ts"
        live.audioCodec = "aac,mp3,ac3,eac3"
        live.isBreakOnNonKeyFrames = true
        // Apple plays HEVC only from MP4 segments.
        live.videoCodec = "h264"
        if let channels = BunoPlaybackCaps.maxChannels { live.maxAudioChannels = "\(channels)" }
        return live
    }

    static let hlsFallback = TranscodingProfile(
        protocol: .hls,
        audioCodec: "aac,ac3,eac3",
        container: "mp4",
        context: .streaming,
        maxAudioChannels: "6",
        minSegments: 2,
        type: .video,
        videoCodec: "hevc,h264"
    )
}

/// BunoFlix: optional caps beyond the bitrate. With either set, the server
/// decides direct play against them instead of Aether always playing the file.
public enum BunoPlaybackCaps {
    public static let widthKey = "bunoflix.playback.maxWidth"
    public static let channelsKey = "bunoflix.playback.maxChannels"
    public static var maxWidth: Int? {
        let value = UserDefaults.standard.integer(forKey: widthKey)
        return value > 0 ? value : nil
    }
    public static var maxChannels: Int? {
        let value = UserDefaults.standard.integer(forKey: channelsKey)
        return value > 0 ? value : nil
    }
    public static var active: Bool { maxWidth != nil || maxChannels != nil }
}
