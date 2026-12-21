import Foundation
import JellyfinAPI
@testable import NavigatorKit
import Testing

struct PlaybackMappingTests {
    let server = URL(string: "https://demo.jellyfin.org/stable")!

    func source(id: String = "source", name: String? = nil, path: String? = nil, streams: [MediaStream]) -> MediaSourceInfo {
        MediaSourceInfo(id: id, mediaStreams: streams, name: name, path: path)
    }

    var hdrStreams: [MediaStream] {
        [
            MediaStream(bitDepth: 10, codec: "hevc", height: 2160, index: 0, type: .video, videoRangeType: .doviWithHDR10, width: 3840),
            MediaStream(channels: 8, codec: "truehd", index: 1, isDefault: true, language: "eng", profile: "TrueHD + Dolby Atmos", type: .audio),
            MediaStream(channels: 6, codec: "ac3", index: 2, language: "fre", type: .audio),
            MediaStream(codec: "subrip", index: 3, isExternal: true, isTextSubtitleStream: true, language: "eng", title: "English SDH", type: .subtitle),
            MediaStream(codec: "pgssub", index: 4, isTextSubtitleStream: false, language: "jpn", type: .subtitle),
            MediaStream(index: 5, type: .embeddedImage),
        ]
    }

    @Test func technicalLineReadsLikeARelease() {
        let streams = JellyfinService.streams(source(streams: hdrStreams))
        #expect(JellyfinService.technicalLine(streams) == "2160p DV HDR10 HEVC 10bit TrueHD Atmos 7.1")
    }

    @Test func technicalLineForAPlainFile() {
        let streams = JellyfinService.streams(source(streams: [
            MediaStream(bitDepth: 8, codec: "h264", height: 360, index: 0, type: .video, videoRangeType: .sdr, width: 640),
            MediaStream(channels: 2, codec: "aac", index: 1, type: .audio),
        ]))
        #expect(JellyfinService.technicalLine(streams) == "480p H.264 AAC 2.0")
    }

    @Test(arguments: [
        ("DTS-HD MA", "DTS-HD 5.1"),
        ("DTS:X", "DTS:X 5.1"),
        ("", "DTS 5.1"),
    ])
    func dtsProfiles(profile: String, label: String) {
        let audio = PlaybackStream(index: 1, kind: .audio, codec: "dts", profile: profile, channels: 6)
        #expect(JellyfinService.audioLabel(audio) == label)
    }

    @Test func streamsKeepOnlyAudioVideoAndSubtitles() {
        let streams = JellyfinService.streams(source(streams: hdrStreams))
        #expect(streams.map(\.index) == [0, 1, 2, 3, 4])
        #expect(streams.filter { $0.kind == .subtitle }.map(\.isTextSubtitle) == [true, false])
        #expect(streams[0].videoRange == "DOVIWithHDR10")
    }

    @Test func externalTextSubtitlesBecomeVTTURLsWithTheKey() throws {
        let streams = JellyfinService.streams(source(streams: hdrStreams))
        let subtitles = JellyfinService.externalSubtitles(streams, server: server, itemID: "item", sourceID: "src", apiKey: "token")
        let subtitle = try #require(subtitles.first)
        #expect(subtitles.count == 1)
        #expect(subtitle.url.absoluteString == "https://demo.jellyfin.org/stable/Videos/item/src/Subtitles/3/Stream.vtt?ApiKey=token")
        #expect(subtitle.language == "eng")
        #expect(subtitle.title == "English SDH")
    }

    @Test func staticStreamURLMatchesTheMobileApp() throws {
        let url = try JellyfinService.staticStreamURL(server: server, itemID: "item", sourceID: "src", playSessionID: "play", apiKey: nil)
        #expect(url.absoluteString == "https://demo.jellyfin.org/stable/Videos/item/stream?static=true&mediaSourceId=src&playSessionId=play")
    }

    @Test func chaptersAreSortedWithImagesWhenTagged() {
        let chapters = JellyfinService.chapters([
            ChapterInfo(imageTag: "tag1", name: "Two", startPositionTicks: 600_000_000),
            ChapterInfo(name: "One", startPositionTicks: 0),
            ChapterInfo(name: "No start"),
        ], server: server, itemID: "item")
        #expect(chapters.map(\.name) == ["One", "Two"])
        #expect(chapters.map(\.startSeconds) == [0, 60])
        #expect(chapters[0].imageURL == nil)
        #expect(chapters[1].imageURL?.absoluteString == "https://demo.jellyfin.org/stable/Items/item/Images/Chapter/0?tag=tag1&maxWidth=480&quality=85")
    }

    @Test func versionsAreNamedOnlyWhenThereIsMoreThanOne() {
        let single = JellyfinService.versions([source(name: "Dracula", path: "/media/Movies/Dracula (1931).mp4", streams: [])], itemName: "Dracula")
        #expect(single.map(\.title) == [nil])
        #expect(single.first?.filename == "Dracula (1931).mp4")

        let several = JellyfinService.versions([
            source(id: "a", name: "[B&W]", streams: []),
            source(id: "b", name: nil, streams: []),
        ], itemName: "Dracula")
        #expect(several.map(\.title) == ["[B&W]", "Dracula"])
    }

    @Test func manyVersionsKeepServerOrderAndTrimNames() {
        // Shaped like a Stremio-backed server's movie: dozens of releases
        // with multi-line names, one of them without an ID.
        var sources = (0..<50).map { index in
            source(id: "s\(index)", name: "4K DV\n▫ BluRay Remux · \(60 + index) GB \n", streams: hdrStreams)
        }
        sources.insert(MediaSourceInfo(name: "broken"), at: 3)
        let versions = JellyfinService.versions(sources, itemName: "F1")
        #expect(versions.count == 50)
        #expect(versions.map(\.id) == (0..<50).map { "s\($0)" })
        #expect(versions[0].title == "4K DV\n▫ BluRay Remux · 60 GB")
        #expect(versions[0].technicalLine != nil)
    }

    @Test func sourceChoiceFallsBackToTheFirstPlayable() {
        let sources = [MediaSourceInfo(name: "no id"), source(id: "a", streams: []), source(id: "b", streams: [])]
        #expect(JellyfinService.source(in: sources, id: "b")?.id == "b")
        #expect(JellyfinService.source(in: sources, id: nil)?.id == "a")
        #expect(JellyfinService.source(in: sources, id: "gone")?.id == "a")
        #expect(JellyfinService.source(in: [], id: "a") == nil)
    }

    @Test func authorizationHeaderQuotesEveryField() {
        let header = JellyfinService.authorization(client: "Navigator", device: "iPad \"Pro\"", deviceID: "abc", version: "0.1.0", token: "tok")
        #expect(header == #"MediaBrowser Client="Navigator", Device="iPad Pro", DeviceId="abc", Version="0.1.0", Token="tok""#)
    }

    @Test func ticksRoundTrip() {
        #expect(PlaybackTicks.ticks(12.5) == 125_000_000)
        #expect(PlaybackTicks.seconds(125_000_000) == 12.5)
        #expect(PlaybackTicks.ticks(-3) == 0)
        #expect(PlaybackTicks.ticks(.nan) == 0)
        #expect(PlaybackTicks.seconds(nil) == 0)
    }

    @Test func aetherProfileDirectPlaysMatroskaAndHDRCodecs() throws {
        let profile = try #require(DeviceProfiles.aether.directPlayProfiles?.first)
        let containers = Set(profile.container?.split(separator: ",").map(String.init) ?? [])
        let codecs = Set(profile.videoCodec?.split(separator: ",").map(String.init) ?? [])
        #expect(containers.isSuperset(of: ["mkv", "mp4", "webm", "ts"]))
        #expect(codecs.isSuperset(of: ["hevc", "av1", "h264", "vp9"]))
        #expect(DeviceProfiles.aether.subtitleProfiles?.contains { $0.format == "pgssub" && $0.method == .embed } == true)
    }
}

struct PlaybackReportScheduleTests {
    @Test func eventsMatchTheMobileApp() {
        #expect(PlaybackReportSchedule.events(started: false, ended: false, closed: false) == [.start, .progress])
        #expect(PlaybackReportSchedule.events(started: true, ended: false, closed: false) == [.progress])
        #expect(PlaybackReportSchedule.events(started: true, ended: true, closed: false) == [.stop])
        #expect(PlaybackReportSchedule.events(started: true, ended: false, closed: true) == [.stop])
        #expect(PlaybackReportSchedule.events(started: false, ended: false, closed: true) == [])
    }

    @Test func firstTickStartsThenProgressEveryFifteenSeconds() {
        var schedule = PlaybackReportSchedule()
        #expect(schedule.update(position: 1, duration: 100, ended: false, paused: false, firstFrame: true, now: 0) == [.start, .progress])
        #expect(schedule.update(position: 5, duration: 100, ended: false, paused: false, firstFrame: true, now: 14.9) == [])
        #expect(schedule.update(position: 16, duration: 100, ended: false, paused: false, firstFrame: true, now: 15) == [.progress])
    }

    @Test func nothingBeforeTheFirstFrame() {
        var schedule = PlaybackReportSchedule()
        #expect(schedule.update(position: 3, duration: 100, ended: false, paused: false, firstFrame: false, now: 0) == [])
        #expect(schedule.update(position: 0, duration: 100, ended: false, paused: false, firstFrame: true, now: 0) == [])
        #expect(schedule.lastSample == nil)
    }

    @Test func waitsForThePendingResumeSeek() {
        var schedule = PlaybackReportSchedule(resumePosition: 600)
        #expect(schedule.update(position: 0.4, duration: 3600, ended: false, paused: false, firstFrame: true, now: 0) == [])
        #expect(schedule.update(position: 600.2, duration: 3600, ended: false, paused: false, firstFrame: true, now: 1) == [.start, .progress])
    }

    @Test func pauseAndResumeReportAtOnce() {
        var schedule = PlaybackReportSchedule()
        _ = schedule.update(position: 1, duration: 100, ended: false, paused: false, firstFrame: true, now: 0)
        #expect(schedule.update(position: 2, duration: 100, ended: false, paused: true, firstFrame: true, now: 2) == [.progress])
        #expect(schedule.update(position: 2, duration: 100, ended: false, paused: true, firstFrame: true, now: 3) == [])
        #expect(schedule.update(position: 2.5, duration: 100, ended: false, paused: false, firstFrame: true, now: 4) == [.progress])
    }

    @Test func theEndStopsOnceAndClosingAfterItSendsNothing() throws {
        var schedule = PlaybackReportSchedule()
        _ = schedule.update(position: 1, duration: 100, ended: false, paused: false, firstFrame: true, now: 0)
        #expect(schedule.update(position: 100, duration: 100, ended: true, paused: true, firstFrame: true, now: 3) == [.stop])
        #expect(schedule.update(position: 100, duration: 100, ended: true, paused: true, firstFrame: true, now: 4) == [])
        let closed = schedule.close()
        let closing = try #require(closed)
        #expect(closing.events == [])
    }

    @Test func closingStopsAtTheLastPosition() throws {
        var schedule = PlaybackReportSchedule()
        _ = schedule.update(position: 42, duration: 100, ended: false, paused: false, firstFrame: true, now: 0)
        _ = schedule.update(position: 47, duration: 100, ended: false, paused: false, firstFrame: true, now: 5)
        let closed = schedule.close()
        let closing = try #require(closed)
        #expect(closing.events == [.stop])
        #expect(closing.sample.position == 47)
    }

    @Test func closingBeforeAnySampleSendsNothing() {
        var schedule = PlaybackReportSchedule()
        let closed = schedule.close()
        #expect(closed == nil)
    }
}
