import Foundation
import JellyfinAPI
@testable import NavigatorKit
import Testing

struct StreamingQualityTests {
    @Test func ladder() {
        #expect(StreamingQuality.allCases.first == .original)
        #expect(StreamingQuality.original.maxBitrate == nil)
        #expect(StreamingQuality.original.title == "Original")
        #expect(StreamingQuality.mbps8.title == "8 Mbps")
        let caps = StreamingQuality.allCases.compactMap(\.maxBitrate)
        #expect(caps == [
            40_000_000, 20_000_000, 15_000_000, 10_000_000, 8_000_000,
            6_000_000, 4_000_000, 3_000_000, 2_000_000, 1_500_000,
            1_000_000, 720_000, 420_000,
        ])
    }

    @Test @MainActor func preferenceDefaultsAndPersistence() {
        let name = "navigator.tests.streaming.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = PlaybackPreferences(defaults: defaults)

        #expect(PlaybackPreferenceValues().streamingQuality == .original)
        #expect(preferences.streamingQuality == .original)
        preferences.streamingQuality = .mbps0_42
        #expect(preferences.values.streamingQuality == .mbps0_42)
        #expect(defaults.integer(forKey: PlaybackPreferences.Key.streamingQuality) == 420_000)
        #expect(PlaybackPreferences(defaults: defaults).streamingQuality == .mbps0_42)
        preferences.streamingQuality = .original
        #expect(PlaybackPreferences(defaults: defaults).streamingQuality == .original)

        defaults.set(123, forKey: PlaybackPreferences.Key.streamingQuality)
        #expect(PlaybackPreferences(defaults: defaults).streamingQuality == .original)
    }

    @Test(arguments: [PlaybackClient.aether, .avPlayer])
    func playbackInfoRequest(client: PlaybackClient) {
        let original = JellyfinService.playbackInfoRequest(client: client, userID: "user", streamingQuality: .original)
        #expect(original == PlaybackInfoDto(
            deviceProfile: DeviceProfiles.profile(for: client),
            enableDirectPlay: true,
            enableDirectStream: true,
            enableTranscoding: true,
            maxStreamingBitrate: 200_000_000,
            userID: "user"
        ))
        for quality in StreamingQuality.allCases {
            let cap = quality.maxBitrate ?? 200_000_000
            let request = JellyfinService.playbackInfoRequest(client: client, userID: "user", streamingQuality: quality)
            #expect(request.maxStreamingBitrate == cap)
            #expect(request.deviceProfile?.maxStreamingBitrate == cap)
            #expect(request.deviceProfile?.maxStaticBitrate == 200_000_000)
        }
    }

    @Test func cappedSessionUsesServerHLSOnlyWhenNeeded() throws {
        let direct = MediaSourceInfo(bitrate: 800_000, isSupportsDirectPlay: true, isSupportsDirectStream: true)
        let converted = MediaSourceInfo(bitrate: 800_000, isSupportsDirectPlay: false, isSupportsDirectStream: false, transcodingURL: "/Videos/movie/master.m3u8")
        let remux = MediaSourceInfo(bitrate: 800_000, isSupportsDirectPlay: false, isSupportsDirectStream: true, transcodingURL: "/Videos/movie/master.m3u8")
        #expect(try JellyfinService.playbackMethod(for: converted, client: .aether, streamingQuality: .original) == .directPlay)
        #expect(try JellyfinService.playbackMethod(for: converted, client: .avPlayer, streamingQuality: .original) == .transcode)
        for client in [PlaybackClient.aether, .avPlayer] {
            #expect(try JellyfinService.playbackMethod(for: direct, client: client, streamingQuality: .mbps1) == .directPlay)
            #expect(try JellyfinService.playbackMethod(for: converted, client: client, streamingQuality: .mbps0_42) == .transcode)
            #expect(try JellyfinService.playbackMethod(for: remux, client: client, streamingQuality: .mbps1) == .directStream)
            #expect(try JellyfinService.playbackMethod(for: remux, client: client, streamingQuality: .mbps0_42) == .transcode)
            #expect(throws: JellyfinService.ServiceError.noPlayableSource) {
                try JellyfinService.playbackMethod(for: direct, client: client, streamingQuality: .mbps0_42)
            }
        }
    }
}
