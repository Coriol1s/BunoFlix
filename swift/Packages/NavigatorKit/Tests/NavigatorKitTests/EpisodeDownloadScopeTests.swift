import JellyfinAPI
@testable import NavigatorKit
import Testing

struct EpisodeDownloadScopeTests {
    private func episode(_ id: String, season: Int, number: Int, played: Bool = false,
                         position: Int = 0, location: LocationType = .fileSystem) throws -> SeriesEpisode {
        try #require(SeriesEpisode(BaseItemDto(
            id: id, indexNumber: number, locationType: location, name: "Episode \(number)",
            parentIndexNumber: season, seriesID: "show", type: .episode,
            userData: UserItemDataDto(isPlayed: played, key: id, playbackPositionTicks: position)
        )))
    }

    @Test func seasonDownloadsOnlyPlayableEpisodesInThatSeasonInOrder() throws {
        let first = try episode("first", season: 1, number: 1, played: true)
        let second = try episode("second", season: 1, number: 2)
        let virtual = try episode("virtual", season: 1, number: 3, location: .virtual)
        let later = try episode("later", season: 2, number: 1)
        let special = try episode("special", season: 0, number: 1)
        let episodes = [later, second, virtual, first, second, special]
        #expect(EpisodeDownloadScope.season(1).select(from: episodes).map(\.id) == ["first", "second"])
        #expect(EpisodeDownloadScope.season(0).select(from: episodes).map(\.id) == ["special"])
        #expect(EpisodeDownloadScope.season(3).select(from: episodes).isEmpty)
        #expect(EpisodeDownloadScope.season(1).seasonNumber == 1)
        #expect(EpisodeDownloadScope.all.seasonNumber == nil)
    }

    @Test func unwatchedIncludesPartiallyWatchedButNotPlayedOrExistingEpisodes() throws {
        let played = try episode("played", season: 1, number: 1, played: true)
        let partial = try episode("partial", season: 1, number: 2, position: 60_000_000)
        let existing = try episode("existing", season: 1, number: 3)
        let later = try episode("later", season: 2, number: 1)
        let virtual = try episode("virtual", season: 2, number: 2, location: .virtual)
        let episodes = [later, played, existing, partial, virtual]
        #expect(EpisodeDownloadScope.unwatched.select(from: episodes, excluding: ["existing"]).map(\.id) == ["partial", "later"])
        #expect(EpisodeDownloadScope.all.select(from: episodes, excluding: ["existing"]).map(\.id) == ["played", "partial", "later"])
        #expect(EpisodeDownloadScope.unwatched.select(from: [played, virtual, existing], excluding: ["existing"]).isEmpty)
    }
}
