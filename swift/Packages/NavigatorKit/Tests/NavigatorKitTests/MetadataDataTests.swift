import Foundation
@testable import NavigatorKit
import Testing

struct MetadataDataTests {
    @Test func cinemetaCatalogValidatesArtworkAndKeepsProviderOrder() throws {
        let data = try provider("""
        {"metas":[
          {"id":"tt123","type":"movie","name":" Example ","year":"2024–2025","contentRating":{"value":"PG"},"imdbRating":"8.34","released":"2024-02-29","background":"https://images.metahub.space/background/medium/tt123/img","poster":"https://user:password@example.test/poster.jpg","genres":[" One ","Two","Three","Four","Five"]},
          {"id":"tt123","type":"movie","name":"Duplicate"},
          {"id":"bad","type":"movie","name":"Invalid"},
          {"id":"tt124","type":"series","name":"Wrong type"},
          {"id":"tt125","type":"movie","name":"Next","imdbRating":11}
        ]}
        """)
        let parsed = try CinemetaClient.parseCatalog(data, kind: .movie, limit: 20)
        #expect(parsed.map(\.id) == ["tt123", "tt125"])
        let first = try #require(parsed.first)
        #expect(first.name == "Example")
        #expect(first.year == 2024)
        #expect(first.certification == "PG")
        #expect(first.imdbRatingLabel == "8.3")
        #expect(first.genres == ["One", "Two", "Three", "Four"])
        #expect(first.poster == nil)
        #expect(parsed.last?.imdbRating == nil)
        let section = CatalogSection(id: "cinemeta-movie", name: "Popular movies", items: parsed.map { CatalogEntry(title: $0) })
        let featured = MetadataClient.cinemetaFeatured([section], today: "2024-03-01")
        #expect(featured.map(\.title.id) == ["tt123"])
        #expect(featured.first?.title.logo?.absoluteString == "https://images.metahub.space/logo/medium/tt123/img")
        #expect(!hasPremiered("2023-02-29", today: "2024-03-01"))
        #expect(!hasPremiered("2024", today: "2024-03-01"))
        #expect(!hasPremiered("2024-03-02", today: "2024-03-01"))
    }

    @Test func cinemetaSeriesGroupsSpecialsAndDeduplicatesEpisodesAndNetworks() throws {
        let data = try provider("""
        {"id":"tt200","type":"series","name":"Show","networks":[{"id":10,"name":"HBO","logo":"https://image.tmdb.org/t/p/w300/logo.png"},"hbo"," BBC One "],"videos":[{"season":2,"episode":3,"name":"Third"},{"season":0,"episode":1,"runtime":55,"rating":"7.5","thumbnail":"https://episodes.metahub.space/tt200/0/1/w500.jpg"},{"season":2,"episode":3,"name":"Duplicate"},{"season":2,"episode":0}]}
        """)
        let title = try #require(CinemetaClient.parseTitle(data, kind: .series))
        #expect(title.seasons?.map(\.name) == ["Specials", "Season 2"])
        #expect(title.seasons?.map(\.episodeCount) == [1, 1])
        #expect(title.episodes?.map(\.name) == ["Episode 1", "Third"])
        #expect(title.episodes?.first?.runtimeLabel == "55 min")
        let enriched = title.episodes?.first?.applying(EpisodeMetadata(runtimeMinutes: 53, rating: 8.1))
        #expect(enriched?.runtimeLabel == "53 min")
        #expect(enriched?.rating == 8.1)
        #expect(enriched?.ratingSource == .tmdb)
        #expect(title.episodes?.first?.rating == 7.5)
        #expect(title.networks?.map(\.name) == ["HBO", "BBC One"])
        #expect(title.networks?.first?.logo?.lastPathComponent == "logo.png")
    }

    @Test func tmdbEnrichmentRetainsCinemetaRatingAndMissingFields() throws {
        let cinemeta = try provider("""
        {"id":"tt123","type":"movie","name":"Cinemeta title","description":"Public synopsis","imdbRating":"8.1","poster":"https://images.metahub.space/poster/small/tt123/img"}
        """)
        let details = try provider("""
        {"id":7,"title":"TMDB title","runtime":98,"release_date":"2024-01-01","images":{"logos":[{"iso_639_1":null,"file_path":"/neutral.png"},{"iso_639_1":"en","file_path":"/english.svg"}],"backdrops":[{"iso_639_1":null,"file_path":"/textless.jpg"}]},"release_dates":{"results":[{"iso_3166_1":"US","release_dates":[{"type":4,"certification":"PG"},{"type":3,"certification":"PG-13"}]}]},"credits":{"cast":[{"id":3,"name":"Actor","character":"Lead","profile_path":"/face.jpg"},{"id":3,"name":"Duplicate"}],"crew":[{"id":5,"name":"Director","job":"Director"}]},"vote_average":9.7}
        """)
        let merged = try #require(CatalogTitle.merge(CinemetaClient.parseTitle(cinemeta, kind: .movie),
                                                      TMDBClient.parseTitle(details, kind: .movie, imdbID: "tt123")))
        #expect(merged.name == "TMDB title")
        #expect(merged.imdbRating == 8.1)
        #expect(merged.overview == "Public synopsis")
        #expect(merged.poster?.host() == "images.metahub.space")
        #expect(merged.certification == "PG-13")
        #expect(merged.runtimeLabel == "98 min")
        #expect(merged.logo?.lastPathComponent == "neutral.png")
        #expect(merged.textlessBackdrop?.lastPathComponent == "textless.jpg")
        #expect(merged.people?.map(\.name) == ["Actor", "Director"])
        #expect(merged.people?.first?.publicImage?.lastPathComponent == "face.jpg")
    }

    @Test func aggregateCastKeepsRolesImagesAndNameFallbacks() {
        let aggregate = TitlePerson(id: "1", name: "Alex", role: "First / Second")
        let regular = TitlePerson(id: "1", name: "Alex", role: "Third", publicImage: URL(string: "https://example.test/alex.png"))
        let cast = TitlePerson.mergeCast(aggregate: [aggregate], regular: [regular], names: [" alex ", "Jamie", "Jamie"])
        #expect(cast.map(\.name) == ["Alex", "Jamie"])
        #expect(cast[0].role == "First / Second")
        #expect(cast[0].publicImage == regular.publicImage)
    }

    @Test func seasonFactsSkipWrongSeasonAndUnratedEpisodes() throws {
        let facts = try TMDBClient.parseSeasonFacts(provider("""
        {"season_number":0,"episodes":[{"season_number":0,"episode_number":1,"runtime":44,"vote_count":0,"vote_average":6},{"season_number":0,"episode_number":2,"vote_count":8,"vote_average":7.8},{"season_number":1,"episode_number":3,"runtime":40}]}
        """), season: 0)
        #expect(facts[1]?.runtimeLabel == "44 min")
        #expect(facts[1]?.rating == nil)
        #expect(facts[2]?.rating == 7.8)
        #expect(facts[3] == nil)
    }

    @Test func searchListsLibraryTitlesFirstAndSortsExactCompatibilityNormalizedTitlesFirst() {
        let index = JellyfinLibraryIndex(movies: ["tt1": "movie"], series: ["tt3": "show"])
        let movies = [CatalogTitle(id: "tt1", kind: .movie, name: "Zulu"), CatalogTitle(id: "tt2", kind: .movie, name: "Ｆ１")]
        let series = [CatalogTitle(id: "tt3", kind: .series, name: "F1"), CatalogTitle(id: "tt4", kind: .series, name: "Later")]
        let result = SearchResults(term: " f1 ", movies: movies.map(index.entry), series: series.map(index.entry))
        #expect(result.all.map(\.title.id) == ["tt3", "tt1", "tt2", "tt4"])
        #expect(result.all.map(\.libraryItemID) == ["show", "movie", nil, nil])
        #expect(result.items(for: .movie).map(\.title.id) == ["tt1", "tt2"])
        #expect(result.movieCount == 2 && result.seriesCount == 2)
    }

    @Test func settingsNormalizeSecretsAndDefaultToCinemetaWithoutTMDBToken() {
        #expect(MetadataPreferences(provider: .tmdb, tmdbToken: " \n ").provider == .cinemeta)
        let settings = MetadataPreferences(provider: .cinemeta, tmdbToken: " token ", mdbListKey: " key\n")
        #expect(settings.provider == .cinemeta)
        #expect(settings.tmdbToken == "token")
        #expect(settings.mdbListKey == "key")
        #expect(throws: CatalogError.invalidCredential) { try validateCredential("invalid token") }
    }

    @Test func jellyfinIsTheDefaultSourceAndKeepsWithoutATMDBToken() {
        #expect(MetadataPreferences().provider == .jellyfin)
        #expect(MetadataPreferences().usesLibraryMetadata)
        #expect(MetadataPreferences(provider: .jellyfin, tmdbToken: nil).provider == .jellyfin)
        #expect(!MetadataPreferences(provider: .tmdb, tmdbToken: "token").usesLibraryMetadata)
        #expect(MetadataClient(preferences: .init(provider: .jellyfin)).usesLibraryMetadata)
        #expect(!MetadataClient(preferences: .init(provider: .cinemeta)).usesLibraryMetadata)
    }

    @Test func credentialErrorsNameTheProviderAsMobileDoes() {
        typealias Failure = MetadataSettings.CredentialError
        #expect(Failure(.tmdb, CatalogError.rejectedCredential).errorDescription == "TMDB did not accept this read access token.")
        #expect(Failure(.mdbList, CatalogError.rejectedCredential).errorDescription == "MDBList did not accept this API key.")
        #expect(Failure(.tmdb, CatalogError.invalidCredential).errorDescription == "Enter your TMDB read access token.")
        #expect(Failure(.mdbList, URLError(.notConnectedToInternet)).errorDescription == "Could not reach MDBList. Check your connection and try again.")
        #expect(Failure(.tmdb, URLError(.timedOut)).errorDescription == "TMDB request timed out. Try again.")
        #expect(Failure(.tmdb, CatalogError.httpStatus(500)).errorDescription == "TMDB could not complete this request. Try again.")
    }


    @Test func catalogTitleFillsTheLibraryTitlePageShapes() throws {
        func episode(_ season: Int, _ number: Int) throws -> CatalogEpisode {
            CatalogEpisode(id: "tt1:\(season):\(number)", coordinates: try #require(EpisodeCoordinates(season: season, episode: number)),
                           name: "E\(number)", overview: nil, thumbnail: nil, releaseDate: "2025-11-08",
                           runtimeLabel: nil, imdbRating: nil, rating: nil, ratingSource: nil)
        }
        var title = CatalogTitle(id: "tt1234567", kind: .series, name: "Show")
        title.imdbRating = 8.1
        title.certification = "TV-MA"
        title.episodes = [try episode(2, 1), try episode(1, 2), try episode(1, 1), try episode(1, 1)]
        let details = TitleDetails(catalog: title, item: MediaItem(id: title.id, kind: .series, name: title.name))
        #expect(details.imdbID == "tt1234567")
        #expect(details.communityRating == 8.1)
        #expect(details.certification == "TV-MA")
        #expect(!details.isPlayable)
        let seasons = SeriesEpisode.catalogSeasons(title)
        #expect(seasons[1]?.map(\.coordinates.episode) == [1, 2])
        #expect(seasons[2]?.map(\.coordinates.episode) == [1])
        #expect(seasons[1]?.first?.item.seriesID == "tt1234567")
        #expect(seasons[1]?.first?.userData.positionSeconds == 0)
    }
    @Test func tmdbLogosRankEnglishFirstThenByVotes() throws {
        let data = try provider("""
        {"logos":[
          {"file_path":"/neutral.png","iso_639_1":null,"vote_average":9,"vote_count":3},
          {"file_path":"/low.png","iso_639_1":"en","vote_average":5.1,"vote_count":1},
          {"file_path":"/high.png","iso_639_1":"en","vote_average":5.4,"vote_count":2},
          {"file_path":"/tie-more.png","iso_639_1":"en","vote_average":5.1,"vote_count":4},
          {"file_path":"/vector.svg","iso_639_1":"en","vote_average":10,"vote_count":9},
          {"file_path":"/french.png","iso_639_1":"fr","vote_average":10,"vote_count":9},
          {"file_path":"no-slash.png","iso_639_1":"en","vote_average":10,"vote_count":9}
        ]}
        """)
        #expect(TMDBClient.rankedLogoPaths(data["logos"]?.rows ?? []) == ["/high.png", "/tie-more.png", "/low.png", "/neutral.png"])
        #expect(TMDBClient.imageURL(path: "/a.png", size: "w185")?.absoluteString == "https://image.tmdb.org/t/p/w185/a.png")
        #expect(TMDBClient.imageURL(path: "a.png", size: "w185") == nil)
    }

    private func provider(_ json: String) throws -> ProviderJSON {
        try ProviderJSON.decode(Data(json.utf8))
    }
}
