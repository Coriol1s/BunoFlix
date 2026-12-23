import Foundation
@testable import NavigatorKit
import Testing

struct LiveSportsTests {
    @Test func aSourceWithOneChannelForEachMatch() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let block = now.addingTimeInterval(-7000), end = now.addingTimeInterval(14_000)
        func row(_ number: Int, _ channel: String, _ name: String, _ detail: String?) -> LiveListing {
            LiveListing(channelID: "c\(number)", channelName: channel, channelNumber: "\(number)", programID: "p\(number)", name: name,
                        detail: detail, start: block, end: end, isSports: true)
        }
        let channels = [
            row(900, "[LIVE] Abu Dhabi Knight Riders Vs Gulf Giants", "LIVE: Abu Dhabi Knight Riders vs Gulf Giants", "Final"),
            row(902, "[LIVE] Australia Vs New Zealand", "LIVE: Australia vs New Zealand", "3rd Test"),
            row(903, "[LIVE] India Vs Sri Lanka", "LIVE: India vs Sri Lanka", "2nd T20I"),
            row(912, "Adelaide Strikers Vs Sydney Thunder", "Adelaide Strikers vs Sydney Thunder", "13th Match"),
            LiveListing(channelID: "news", channelName: "City News", channelNumber: "1"),
        ]
        // the guide's next block repeats a match that is on, and one real later match.
        var repeated = channels[2]
        repeated.programID = "p903b"; repeated.start = end; repeated.end = end.addingTimeInterval(21_600)
        var later = channels[3]
        later.programID = "p912b"; later.name = "England vs Pakistan"; later.detail = "1st ODI"; later.start = now.addingTimeInterval(90_000)
        let board = LiveSportsBoard.build(channels: channels, programs: channels.dropLast() + [repeated, later], now: now)

        #expect(board.live.map(\.title) == ["Abu Dhabi Knight Riders vs Gulf Giants", "Australia vs New Zealand", "India vs Sri Lanka"])
        #expect(board.live[2].detail == "2nd T20I")
        #expect(board.live[2].sport == "Cricket")
        // four channels share these hours, so they say nothing.
        #expect(board.live[0].start == nil)
        #expect(board.channels.map(\.title) == ["Adelaide Strikers vs Sydney Thunder"])
        #expect(board.upcoming.map(\.title) == ["England vs Pakistan"])
        #expect(LiveSportsBoard.build(channels: channels, programs: [], now: now, everyChannel: true).channels.count == 2)
    }

    @Test func anOrdinaryChannelList() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let channels = [
            LiveListing(channelID: "a", channelName: "Star Sports 1", name: "Premier League", start: now.addingTimeInterval(-600),
                        end: now.addingTimeInterval(600), genres: ["Football"], isSports: true),
            LiveListing(channelID: "b", channelName: "Sony Sports 2"),
            LiveListing(channelID: "c", channelName: "News 24", name: "Live at Nine", start: now.addingTimeInterval(-60), end: now.addingTimeInterval(60)),
        ]
        let board = LiveSportsBoard.build(channels: channels, programs: [], now: now)
        #expect(board.live.map(\.title) == ["Premier League"])
        #expect(board.live[0].progress(at: now) == 0.5)
        #expect(board.channels.map(\.channel) == ["Sony Sports 2"])
        #expect(LiveSportsBoard.clean("Liverpool V. Arsenal", number: nil) == "Liverpool vs Arsenal")
        #expect(!LiveSportsBoard.isTagged("Liverpool vs Arsenal"))
        #expect(LiveSportsBoard.isTagged("903 [LIVE] India"))
    }

    @Test func theConverterLogIsShortAndHasNoAddresses() {
        let log = """
        Input options
        [hls @ 0x55d0c8] Opening 'https://a.example/live/seg1.php?token=abc' for reading
        [hls @ 0x55d0c8] URL https://a.example/live/seg1.php?token=abc is not in allowed_segment_extensions
        [in#0 @ 0x55d1] Error opening input: Invalid data found when processing input
        """
        let text = JellyfinService.converterProblem(in: log)
        #expect(text?.contains("not in allowed_segment_extensions") == true)
        #expect(text?.contains("token") == false)
    }

    @Test func channelsAreSortedIntoTheirGroups() {
        func listing(_ id: String, _ number: String, _ name: String) -> LiveListing { LiveListing(channelID: id, channelName: name, channelNumber: number) }
        let listings = [listing("a", "900", "[LIVE] India Vs Sri Lanka"), listing("b", "901", "Star Sports 1"), listing("c", "12", "City News"),
                        listing("d", "950", "Renamed Channel")]
        let matches = listings.map { LiveMatch(id: $0.channelID, channelID: $0.channelID, channel: $0.channelName, title: $0.channelName, isLive: false) }
        let sources = [
            LiveGroupSource(name: "Football", channels: [.init(number: "901.0", name: "Star Sports 1"), .init(number: "950.0", name: "Old Name")]),
            // the number now belongs to another channel, so the name decides.
            LiveGroupSource(name: "Cricket", channels: [.init(number: "905.0", name: "India vs Sri Lanka")]),
            LiveGroupSource(name: "Empty", channels: [.init(number: "7", name: "Gone")]),
        ]
        let groups = LiveGroup.build(channels: matches, listings: listings, sources: sources)
        #expect(groups.map(\.name) == ["Football", "Cricket", "Other channels"])
        #expect(groups[0].channels.map(\.id) == ["b", "d"])
        #expect(groups[1].channels.map(\.id) == ["a"])
        #expect(groups[2].channels.map(\.id) == ["c"])
        #expect(LiveGroup.build(channels: matches, listings: listings, sources: []).isEmpty)
        #expect(LiveGroup.build(channels: matches, listings: listings, sources: [sources[2]]).isEmpty)
        #expect(LiveSportsBoard.sport(named: "IPL 2026") == "Cricket")
        #expect(JellyfinService.isSourceDown("HTTP error 502 BAD GATEWAY / Error opening input"))
        #expect(JellyfinService.isSourceDown("HTTP error 404 Not Found"))
        #expect(!JellyfinService.isSourceDown("Invalid data found when processing input"))
    }
}
