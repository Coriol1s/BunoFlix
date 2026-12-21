import Foundation
@testable import NavigatorKit
import Testing

struct AskNavigatorTests {
    private static let poster = URL(string: "https://example.com/p.jpg")!

    private static func entry(_ id: String, _ name: String, _ kind: CatalogKind = .movie, year: Int?,
                              art: Bool = true, library: String? = nil, rating: Double? = nil) -> CatalogEntry {
        var title = CatalogTitle(id: id, kind: kind, name: name)
        title.year = year
        title.imdbRating = rating
        title.poster = art ? poster : nil
        return CatalogEntry(title: title, libraryItemID: library)
    }

    private static let december2026 = Date(timeIntervalSince1970: 1_796_000_000)

    @Test func trailingReleaseYearBecomesTheYear() {
        #expect(AskTitleQuery.parse("The Batman 2022", now: Self.december2026) == AskTitleQuery(name: "The Batman", year: 2022))
        #expect(AskTitleQuery.parse("Dune (1984)", now: Self.december2026) == AskTitleQuery(name: "Dune", year: 1984))
        #expect(AskTitleQuery.parse("Blade Runner 2049", now: Self.december2026) == AskTitleQuery(name: "Blade Runner 2049"))
        // a year the model already passed wins over the name's number
        #expect(AskTitleQuery.parse("1917", year: 2019, now: Self.december2026) == AskTitleQuery(name: "1917", year: 2019))
        #expect(AskTitleQuery.parse("2012", now: Self.december2026) == AskTitleQuery(name: "2012"))
    }

    @Test func exactNameBeatsTheEnginesFirstResult() {
        let results = [Self.entry("tt15239678", "Dune: Part Two", year: 2024), Self.entry("tt1160419", "Dune", year: 2021)]
        #expect(AskTitleMatcher.match(.init(name: "dune"), in: results) == results[1])
    }

    @Test func sharedNamesPickTheBestRatedRealRelease() {
        let results = [Self.entry("tt1", "Severance", year: 2006, rating: 6.4), Self.entry("tt11280740", "Severance", .series, year: 2022, rating: 8.7),
                       Self.entry("tt2", "Severance", year: 1988, rating: 5.1), Self.entry("tt3", "Severance", year: 2013, art: false, rating: 9.9)]
        // the stub with no art never wins, however it is rated
        #expect(AskTitleMatcher.match(.init(name: "severance"), in: results) == results[1])
        #expect(AskTitleMatcher.match(.init(name: "Severance", year: 1988), in: results) == results[2])
    }

    @Test func equalRatingsKeepTheEnginesOrder() {
        let results = [Self.entry("tt1160419", "Dune", year: 2021), Self.entry("tt0087182", "Dune", year: 1984)]
        #expect(AskTitleMatcher.match(.init(name: "Dune"), in: results) == results[0])
    }

    @Test func playPrefersACopyInTheLibrary() {
        let results = [Self.entry("tt0386676", "The Office", .series, year: 2005, rating: 9.0),
                       Self.entry("tt0290978", "The Office", .series, year: 2001, library: "abc", rating: 8.5)]
        #expect(AskTitleMatcher.match(.init(name: "the office"), in: results, preferLibrary: true) == results[1])
        #expect(AskTitleMatcher.match(.init(name: "the office"), in: results) == results[0])
    }

    @Test func typosFallBackToTheEnginesRanking() {
        let results = [Self.entry("tt0816692", "Interstellar", year: 2014), Self.entry("tt1", "Interstella 5555", year: 2003)]
        #expect(AskTitleMatcher.match(.init(name: "intersteller"), in: results) == results[0])
        #expect(AskTitleMatcher.match(.init(name: "anything"), in: []) == nil)
    }

    @Test func yearsMayBeOneOffBetweenProviders() {
        let results = [Self.entry("tt1", "Nosferatu", year: 2025), Self.entry("tt2", "Nosferatu", year: 1922)]
        #expect(AskTitleMatcher.match(.init(name: "Nosferatu", year: 2024), in: results) == results[0])
    }

    @Test func namesCompareLikeSpeech() {
        #expect(AskTitleMatcher.normalized("The Office") == AskTitleMatcher.normalized("office"))
        #expect(AskTitleMatcher.normalized("Shōgun") == AskTitleMatcher.normalized("shogun"))
        #expect(AskTitleMatcher.normalized("Law & Order") == AskTitleMatcher.normalized("law and order"))
        #expect(AskTitleMatcher.normalized("The") == "the")
    }

    @Test func episodesMatchByNameContainsOrSpelling() {
        let episodes = ["Pilot", "Fly", "Ozymandias", "Felina"]
        #expect(AskEpisodeMatcher.match("ozymandias", in: episodes) { $0 } == "Ozymandias")
        #expect(AskEpisodeMatcher.match("ozymandius", in: episodes) { $0 } == "Ozymandias")
        #expect(AskEpisodeMatcher.match("the we we are", in: ["Good News About Hell", "The We We Are"]) { $0 } == "The We We Are")
        #expect(AskEpisodeMatcher.match("dinner", in: ["Dinner Party", "Stress Relief"]) { $0 } == "Dinner Party")
        #expect(AskEpisodeMatcher.match("finale", in: episodes) { $0 } == nil)
    }

    @Test func pickUsesTheNameThenTheNumbers() {
        let episodes = [(1, 1, "Pilot"), (3, 10, "Fly"), (5, 14, "Ozymandias"), (6, 1, "Honeymoon")]
        func pick(_ season: Int?, _ episode: Int?, _ name: String?) -> String? {
            AskEpisodeMatcher.pick(in: episodes, season: season, episode: episode, name: name, title: \.2,
                                   at: { EpisodeCoordinates(season: $0.0, episode: $0.1)! }, last: \.1)?.2
        }
        #expect(pick(nil, nil, "the fly") == "Fly")
        #expect(pick(nil, 10, "Third") == nil)
        #expect(pick(3, 10, "tenth") == "Fly")
        // a season alone starts it; an episode alone is the first season's
        #expect(pick(6, nil, nil) == "Honeymoon")
        #expect(pick(nil, 1, nil) == "Pilot")
        // a code in the name field is the episode's id
        #expect(pick(6, nil, "s06e01") == "Honeymoon")
        #expect(pick(nil, nil, "3x10") == "Fly")
        // an unknown name does not fall back to episode 1
        #expect(pick(6, nil, "the wedding") == nil)
        #expect(pick(6, nil, "s06e02") == nil)
        #expect(pick(nil, nil, nil) == nil)
    }

    @Test func toolRepliesStatePlainFacts() {
        #expect(AskToolReply.episodeNotFound("Severance", season: nil, episode: nil, name: "Finale")
            == "episodeNotFound: Severance has no episode called \"Finale\".")
        #expect(AskToolReply.episodeNotFound("Severance", season: 3, episode: 2, name: nil)
            == "episodeNotFound: Severance has no season 3 episode 2.")
    }

    @Test func factSheetFormatsRuntimeAndCredits() {
        var title = CatalogTitle(id: "tt15398776", kind: .movie, name: "Oppenheimer")
        title.year = 2023
        title.runtimeLabel = "180 min"
        title.certification = "R"
        title.people = [TitlePerson(id: "1", name: "Christopher Nolan", credit: "Director"),
                        TitlePerson(id: "2", name: "Cillian Murphy", role: "J. Robert Oppenheimer", credit: "Actor")]
        let sheet = AskTitleFacts.sheet(title)
        #expect(sheet.contains("Runtime: 3h"))
        #expect(sheet.contains("Directors: Christopher Nolan"))
        #expect(sheet.contains("Cast: Cillian Murphy as J. Robert Oppenheimer"))
        #expect(AskTitleFacts.choiceLabel(title) == "Oppenheimer (2023 movie)")
    }

    @Test func showFactSheetSaysNoDirectorIsListedForTheWholeShow() {
        var show = CatalogTitle(id: "tt11280740", kind: .series, name: "Severance")
        show.people = [TitlePerson(id: "1", name: "Dan Erickson", credit: "Creator")]
        let sheet = AskTitleFacts.sheet(show)
        #expect(sheet.contains("Creators: Dan Erickson"))
        #expect(sheet.contains("Directors: none for the whole show"))
        let movie = CatalogTitle(id: "tt0816692", kind: .movie, name: "Interstellar")
        #expect(!AskTitleFacts.sheet(movie).contains("Directors:"))
    }

    @Test func episodeSheetNamesTheEpisode() {
        let show = CatalogTitle(id: "tt2467372", kind: .series, name: "Brooklyn Nine-Nine")
        let episode = CatalogEpisode(id: "tt2467372:6:1", coordinates: EpisodeCoordinates(season: 6, episode: 1)!,
                                     name: "Honeymoon", overview: "Jake and Amy go on their honeymoon.", thumbnail: nil,
                                     releaseDate: "2019-01-10T00:00:00.000Z", runtimeLabel: "22 min", imdbRating: 8.1,
                                     rating: nil, ratingSource: nil)
        let sheet = AskTitleFacts.episodeSheet(show: show, episode: episode)
        #expect(sheet.contains("Episode title: Honeymoon"))
        #expect(sheet.contains("season 6, episode 1"))
        #expect(sheet.contains("First aired: 2019-01-10"))
    }
}
