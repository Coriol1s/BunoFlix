import Foundation
import JellyfinAPI
@testable import NavigatorKit
import Testing

struct TrackPreferenceServiceTests {
    private var service: JellyfinService {
        let base = URL(string: "https://tracks.example.test")!
        let session = StoredSession(server: base, serverName: nil, userID: "user", userName: "Fixture",
                                    accessToken: "token", deviceID: "test")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TrackPreferenceFixture.self]
        let client = JellyfinClient(configuration: .init(url: base, accessToken: session.accessToken, client: "Navigator",
                                                         deviceName: "Tests", deviceID: session.deviceID, version: "1"),
                                    sessionConfiguration: config)
        return JellyfinService(session: session, client: client)
    }

    @Test func readsPreferencesAndPostsOnlyTheChangedFields() async throws {
        let service = service
        let preferences = try await service.trackPreferences()
        #expect(preferences == TrackPreferences(audioLanguage: "jpn", playDefaultAudio: false, subtitleLanguage: "fre",
                                                subtitleMode: .always, rememberAudio: false, rememberSubtitles: true))
        // the mock rejects a post that would reset unrelated user config.
        try await service.setTrackPreference(.audioLanguage("de"))
        try await service.setTrackPreference(.audioLanguage(nil))
        try await service.setTrackPreference(.subtitleLanguage("en"))
        try await service.setTrackPreference(.subtitleMode(.onlyForced))
        try await service.setTrackPreference(.remember(false))
    }

    @Test func playbackInfoDefaultsAndSelectedIndicesSurviveOnTheWire() async throws {
        let service = service
        let playback = try await service.playbackSession(for: MediaItem(id: "episode", kind: .episode, name: "Episode"), client: .aether)
        #expect(playback.trackDefaults == ServerTrackDefaults(audioIndex: 8, subtitleIndex: 0))
        #expect(playback.externalSubtitles.first?.streamIndex == 0)
        try await service.reportPlayback(.start, session: playback, positionSeconds: 1,
                                         isPaused: false, audioStreamIndex: 8, subtitleStreamIndex: 0)
        try await service.reportPlayback(.progress, session: playback, positionSeconds: 2,
                                         isPaused: false, audioStreamIndex: 4, subtitleStreamIndex: -1)
    }

    @Test func playbackDetailReadsTrickplayChaptersAndResume() async throws {
        let item = MediaItem(id: "trickplay-episode", kind: .episode, name: "Episode")
        let playback = try await service.playbackSession(for: item, client: .aether, mediaSourceID: "alternate")
        #expect(playback.mediaSourceID == "alternate")
        #expect(playback.trickplay?.closestVariant(toPixelWidth: { _ in 320 })?.width == 320)
        #expect(playback.chapters.first?.name == "Chapter 1")
        #expect(playback.startSeconds == 12)
    }
}

private final class TrackPreferenceFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let (status, payload) = response()
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                                   headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func response() -> (Int, String) {
        guard let url = request.url, url.host == "tracks.example.test" else { return (422, "{}") }
        let body = (try? JSONSerialization.jsonObject(with: requestBody())) as? [String: Any]
        switch (request.httpMethod ?? "GET", url.path) {
        case ("GET", "/Users/Me"):
            return (200, #"{"Id":"user","Configuration":{"EnableNextEpisodeAutoPlay":false,"AudioLanguagePreference":"jpn","PlayDefaultAudioTrack":false,"SubtitleLanguagePreference":"fre","SubtitleMode":"Always","RememberAudioSelections":false,"RememberSubtitleSelections":true,"DisplayMissingEpisodes":true}}"#)
        case ("POST", "/Users/Configuration"):
            guard let body, body["EnableNextEpisodeAutoPlay"] as? Bool == false,
                  body["DisplayMissingEpisodes"] as? Bool == true,
                  body["RememberAudioSelections"] as? Bool == false,
                  let audio = body["AudioLanguagePreference"] as? String,
                  let playDefault = body["PlayDefaultAudioTrack"] as? Bool,
                  let subtitle = body["SubtitleLanguagePreference"] as? String,
                  let mode = body["SubtitleMode"] as? String,
                  let rememberSubtitle = body["RememberSubtitleSelections"] as? Bool else { return (422, "{}") }
            // Every write begins with the same fixture values, so exactly one
            // row must change while all other fields stay intact.
            let baseline = audio == "jpn" && !playDefault && subtitle == "fre" && mode == "Always"
            let audioChanged = (audio == "deu" && !playDefault || audio == "" && playDefault)
                && subtitle == "fre" && mode == "Always" && rememberSubtitle
            let subtitleChanged = audio == "jpn" && !playDefault && subtitle == "eng" && mode == "Always" && rememberSubtitle
            let modeChanged = audio == "jpn" && !playDefault && subtitle == "fre" && mode == "OnlyForced" && rememberSubtitle
            let rememberChanged = baseline && !rememberSubtitle
            return audioChanged || subtitleChanged || modeChanged || rememberChanged ? (204, "") : (422, "{}")
        case ("POST", "/Items/episode/PlaybackInfo"):
            return (200, #"{"PlaySessionId":"play","MediaSources":[{"Id":"source","DefaultAudioStreamIndex":8,"DefaultSubtitleStreamIndex":0,"MediaStreams":[{"Index":4,"Type":"Audio","Language":"jpn"},{"Index":8,"Type":"Audio","Language":"eng"},{"Index":0,"Type":"Subtitle","Language":"eng","IsExternal":true,"IsTextSubtitleStream":true}]}]}"#)
        case ("GET", "/Items/episode"):
            return (200, #"{"Id":"episode","RunTimeTicks":1000000000}"#)
        case ("POST", "/Items/trickplay-episode/PlaybackInfo"):
            return (200, #"{"MediaSources":[{"Id":"original"},{"Id":"alternate"}]}"#)
        case ("GET", "/Items/trickplay-episode"):
            // the single item response carries trickplay with chapters and user data.
            return (200, """
                {"Id":"trickplay-episode","UserData":{"Key":"episode","PlaybackPositionTicks":120000000},
                  "Chapters":[{"Name":"Chapter 1","StartPositionTicks":0}],
                  "Trickplay":{"alternate":{"320":{"Width":320,"Height":180,"TileWidth":10,"TileHeight":10,
                    "ThumbnailCount":190,"Interval":10000}}}}
                """)
        case ("POST", "/Sessions/Playing"):
            return body?["AudioStreamIndex"] as? Int == 8 && body?["SubtitleStreamIndex"] as? Int == 0 && body?["MediaSourceId"] as? String == "source" ? (204, "") : (422, "{}")
        case ("POST", "/Sessions/Playing/Progress"):
            return body?["AudioStreamIndex"] as? Int == 4 && body?["SubtitleStreamIndex"] as? Int == -1 && body?["MediaSourceId"] as? String == "source" ? (204, "") : (422, "{}")
        default: return (404, "{}")
        }
    }

    private func requestBody() -> Data {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        return body
    }
}
