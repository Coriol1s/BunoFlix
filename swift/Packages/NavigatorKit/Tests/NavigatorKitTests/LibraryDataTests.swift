import Foundation
import JellyfinAPI
@testable import NavigatorKit
import Testing

struct LibraryDataTests {
    @Test func recentRowsKeepOneCardPerTitleAndTheIndexRequiresIMDbIdentity() throws {
        let rows = try decodeItems("""
        [
          {"Id":"first","Type":"Movie","Name":" Example ","ProviderIds":{"iMdB":"tt10"},"ProductionYear":2025,"Overview":" Synopsis ","Genres":[" Drama ","  "]},
          {"Id":"second","Type":"Movie","Name":"Duplicate","ProviderIds":{"IMDb":"tt10"}},
          {"Id":"wrong-kind","Type":"Series","Name":"Show","ProviderIds":{"IMDb":"tt10"}},
          {"Id":"missing","Type":"Movie","Name":"No match","ProviderIds":{"IMDb":"  tt11"}},
          {"Id":"later","Type":"Movie","Name":"Next","ProviderIds":{"IMDb":"tt12"}}
        ]
        """)
        let index = JellyfinLibraryIndex(rows)
        #expect(index.movies == ["tt10": "first", "tt12": "later"])
        #expect(index.series == ["tt10": "wrong-kind"])
        let recent = JellyfinService.recentEntries(rows, kind: .movie)
        // A row with no valid IMDb ID still shows, under its item ID.
        #expect(recent.map(\.libraryItemID) == ["first", "missing", "later"])
        #expect(recent.map(\.title.id) == ["tt10", "missing", "tt12"])
        let first = try #require(recent.first?.title)
        #expect(first.name == "Example")
        #expect(first.overview == "Synopsis")
        #expect(first.genres == ["Drama"])
        #expect(first.releaseInfo == "2025")
        #expect(first.poster?.absoluteString == "https://images.metahub.space/poster/small/tt10/img")
        #expect(JellyfinService.exactLibraryMatch([rows[0]], kind: .movie, imdbID: "tt10") == "first")
        #expect(JellyfinService.exactLibraryMatch(Array(rows.prefix(2)), kind: .movie, imdbID: "tt10") == nil)
        #expect(JellyfinService.exactLibraryMatch([rows[2]], kind: .movie, imdbID: "tt10") == nil)
    }

    @Test func jellyfinSourceGivesLibraryCardsTheServersArtwork() throws {
        let rows = try decodeItems("""
        [{"Id":"first","Type":"Movie","Name":"Example","ProviderIds":{"Imdb":"tt10"}}]
        """)
        let server = JellyfinService.LibraryArtwork(poster: URL(string: "https://jf.example/Items/first/Images/Primary?tag=p"),
                                                    backdrop: URL(string: "https://jf.example/Items/first/Images/Backdrop?tag=b"),
                                                    logo: URL(string: "https://jf.example/Items/first/Images/Logo?tag=l"))
        let title = try #require(JellyfinService.recentEntries(rows, kind: .movie, libraryArtwork: true) { _ in server }.first?.title)
        #expect(title.poster == server.poster)
        #expect(title.backdrop == server.backdrop)
        #expect(title.logo == server.logo)
        // A row with no server artwork does not fall back to another source.
        let bare = try #require(JellyfinService.recentEntries(rows, kind: .movie, libraryArtwork: true) { _ in nil }.first?.title)
        #expect(bare.backdrop == nil && bare.logo == nil)

        let resume = try decodeItems("""
        [{"Id":"first","Type":"Movie","Name":"Example","UserData":{"Key":"k","PlaybackPositionTicks":10}}]
        """)
        let entry = try #require(JellyfinService.continueWatching(resume: resume, nextUp: [], index: JellyfinLibraryIndex(movies: ["tt10": "first"]),
                                                                  libraryArtwork: true) { _ in server }.first)
        #expect(entry.entry.title.backdrop == server.backdrop)
        #expect(entry.entry.title.logo == server.logo)
    }

    @Test func libraryTitlesWithoutAnIMDbIDKeepTheirItemIDAndServerArtwork() throws {
        let rows = try decodeItems("""
        [
          {"Id":"home","Type":"Movie","Name":"Home video"},
          {"Id":"film","Type":"Movie","Name":"Film","ProviderIds":{"Imdb":"tt10"}},
          {"Id":"anime","Type":"Series","Name":"Anime","ProviderIds":{"AniDB":"7"}}
        ]
        """)
        let server = JellyfinService.LibraryArtwork(poster: URL(string: "https://jf.example/p"),
                                                    backdrop: URL(string: "https://jf.example/b"), logo: nil)
        let recent = JellyfinService.recentEntries(rows, kind: .movie) { _ in server }
        #expect(recent.map(\.title.id) == ["home", "tt10"])
        #expect(recent.map(\.libraryItemID) == ["home", "film"])
        // The catalog art services look titles up by IMDb ID, so only the
        // title without one uses the server's art.
        #expect(recent.first?.title.poster == server.poster)
        #expect(recent.last?.title.poster?.absoluteString == "https://images.metahub.space/poster/small/tt10/img")
        #expect(JellyfinService.searchEntries(rows) { _ in server }.map(\.id) == ["movie:home", "movie:tt10", "series:anime"])

        let resume = try decodeItems("""
        [
          {"Id":"home","Type":"Movie","Name":"Home video","UserData":{"Key":"home","PlaybackPositionTicks":10}},
          {"Id":"pilot","Type":"Episode","Name":"Pilot","SeriesId":"anime","SeriesName":"Anime","ParentIndexNumber":1,"IndexNumber":1,"UserData":{"Key":"pilot","PlaybackPositionTicks":10}}
        ]
        """)
        let entries = JellyfinService.continueWatching(resume: resume, nextUp: [], index: JellyfinLibraryIndex()) { _ in server }
        #expect(entries.map(\.id) == ["movie:home", "series:anime"])
        #expect(entries.map(\.entry.libraryItemID) == ["home", "anime"])
        #expect(entries.first?.entry.title.backdrop == server.backdrop)
    }

    @Test func heroSkipsTitlesWithoutABackdrop() {
        func entry(_ id: String, kind: CatalogKind, backdrop: Bool) -> CatalogEntry {
            var title = CatalogTitle(id: id, kind: kind, name: id)
            title.backdrop = backdrop ? URL(string: "https://jf.example/\(id)") : nil
            return CatalogEntry(title: title, libraryItemID: id)
        }
        let movies = [entry("home", kind: .movie, backdrop: false), entry("tt1", kind: .movie, backdrop: true)]
        let shows = [entry("tt2", kind: .series, backdrop: true), entry("tt3", kind: .series, backdrop: true)]
        #expect(JellyfinService.featuredEntries(movies: movies, shows: shows).map(\.title.id) == ["tt2", "tt1", "tt3"])
    }

    @Test func searchMergeKeepsLibraryItemsAndTheCardOfTheMetadataSource() {
        func entry(_ id: String, _ name: String, item: String? = nil) -> CatalogEntry {
            CatalogEntry(title: CatalogTitle(id: id, kind: .movie, name: name), libraryItemID: item)
        }
        let library = [entry("tt2", "Library", item: "2"), entry("home", "Home video", item: "home")]
        let catalog = [entry("tt1", "One"), entry("tt2", "Catalog"), entry("tt1", "Duplicate")]
        let catalogCards = SearchResults.merged(library: library, catalog: catalog, preferLibrary: false)
        #expect(catalogCards.map(\.title.name) == ["Catalog", "Home video", "One"])
        #expect(catalogCards.map(\.libraryItemID) == ["2", "home", nil])
        let libraryCards = SearchResults.merged(library: library, catalog: catalog, preferLibrary: true)
        #expect(libraryCards.map(\.title.name) == ["Library", "Home video", "One"])
        // The library index holds IMDb IDs only, so it keeps a title without one.
        #expect(mapToLibrary([entry("home", "Home video", item: "home")], index: JellyfinLibraryIndex()).first?.libraryItemID == "home")
    }

    @Test func discoveryPreservesRankAndSuppressesShortAndAlreadyShownRows() {
        func movie(_ id: String) -> CatalogEntry { CatalogEntry(title: .init(id: id, kind: .movie, name: id)) }
        let index = JellyfinLibraryIndex(movies: ["tt1": "1", "tt2": "2", "tt3": "3", "tt4": "4"])
        let catalog = CatalogSection(id: "popular", name: "Popular movies", items: ["tt3", "tt1", "tt5", "tt2", "tt4"].map(movie))
        let short = CatalogSection(id: "short", name: "Short", items: ["tt1", "tt2", "tt5"].map(movie))
        let shown = CatalogSection(id: "recent", name: "Recent", items: [movie("tt1")])
        let rows = JellyfinService.libraryDiscoverySections([short, catalog, catalog], index: index, shown: [shown])
        #expect(rows.map(\.id) == ["library:popular", "library:popular"])
        #expect(rows.first?.items.map(\.libraryItemID) == ["3", "2", "4"])
    }

    @Test func resumeWinsOverNextUpAndSkipsMissingOrInvalidTitles() throws {
        let rows = try decodeItems("""
        [
          {"Id":"paused","Type":"Episode","Name":"Second","SeriesId":"s","SeriesName":"Show","ParentIndexNumber":1,"IndexNumber":2,"RunTimeTicks":37200000000,"UserData":{"Key":"paused","PlaybackPositionTicks":590000000}},
          {"Id":"duplicate","Type":"Episode","Name":"Pilot","SeriesId":"s","SeriesName":"Show","ParentIndexNumber":1,"IndexNumber":1,"UserData":{"Key":"pilot","PlaybackPositionTicks":1}},
          {"Id":"movie","Type":"Movie","Name":"Movie","UserData":{"Key":"movie","PlaybackPositionTicks":1}},
          {"Id":"missing","Type":"Episode","Name":"Missing ID","ParentIndexNumber":1,"IndexNumber":3,"UserData":{"Key":"x","PlaybackPositionTicks":1}},
          {"Id":"unstarted","Type":"Movie","Name":"Unstarted","ProviderIds":{"IMDb":"tt12"}}
        ]
        """)
        let next = try decodeItems("""
        [
          {"Id":"third","Type":"Episode","Name":"Third","SeriesId":"s","SeriesName":"Show","ParentIndexNumber":1,"IndexNumber":3},
          {"Id":"special","Type":"Episode","Name":"Special","SeriesId":"s2","SeriesName":"Other Show","ParentIndexNumber":0,"IndexNumber":1},
          {"Id":"invalid","Type":"Episode","Name":"Invalid","SeriesId":"s3","SeriesName":"Invalid Show","ParentIndexNumber":1,"IndexNumber":0}
        ]
        """)
        let index = JellyfinLibraryIndex(movies: ["tt1": "movie"], series: ["tt1": "s", "tt2": "s2", "tt3": "s3"])
        let entries = JellyfinService.continueWatching(resume: rows, nextUp: next, index: index)
        #expect(entries.map(\.id) == ["series:tt1", "movie:tt1", "series:tt2"])
        #expect(entries.map(\.playableItem.id) == ["paused", "movie", "special"])
        #expect(entries.map(\.state) == [.resume, .resume, .nextUp])
        #expect(entries.first?.resumeMenuSubtitle == "S1 • E2 · 1h 2m left")
        #expect(entries.first?.timeLeft?.spoken == "1 hour 2 minutes left")
        #expect(entries.last?.positionSeconds == 0)
        #expect(entries.last?.timeLeft == nil)
        #expect(TimeLeftLabel(seconds: .infinity).label == "0m left")
        #expect(TimeLeftLabel(seconds: 60).spoken == "1 minute left")
    }

    @Test func seasonsAndEpisodesMapSpecialsAndMultiEpisodeFiles() throws {
        let seasons = try decodeItems("""
        [
          {"Id":"s2","Type":"Season","Name":" Second ","IndexNumber":2,"ChildCount":10,"UserData":{"Key":"s2","UnplayedItemCount":6}},
          {"Id":"specials","Type":"Season","IndexNumber":0,"ImageTags":{"Primary":"art"}},
          {"Id":"bad","Type":"Season","IndexNumber":-1}
        ]
        """)
        let episodes = try decodeItems("""
        [
          {"Id":"third","Type":"Episode","Name":"Third","ParentIndexNumber":2,"IndexNumber":3,"LocationType":"Virtual"},
          {"Id":"multi","Type":"Episode","Name":"Double-length premiere","ParentIndexNumber":2,"IndexNumber":1,"IndexNumberEnd":2,"SeriesId":"show","SeriesPrimaryImageTag":"series-art","ImageTags":{"Primary":"episode-art"},"RunTimeTicks":1200000000,"UserData":{"Key":"multi","Played":true,"IsFavorite":true,"PlaybackPositionTicks":590000000,"PlayedPercentage":50}},
          {"Id":"other","Type":"Episode","Name":"Wrong season","ParentIndexNumber":1,"IndexNumber":1}
        ]
        """)
        let mapped = JellyfinService.seasons(seasons)
        #expect(mapped.map(\.name) == ["Specials", "Second"])
        #expect(mapped.first?.poster?.tag == "art")
        #expect(mapped.last?.episodeCount == 10)
        #expect(mapped.last?.userData?.unplayedCount == 6)
        let special = EpisodeCoordinates(season: 0, episode: 1)
        #expect(JellyfinService.selectedSeason(mapped, resume: special) == 2)
        #expect(JellyfinService.selectedSeason(mapped, chosen: 0) == 0)
        #expect(JellyfinService.selectedEpisode([], season: 0, requested: special) == special)
        let selected = JellyfinService.episodes(episodes, season: 2)
        #expect(selected.map(\.id) == ["multi", "third"])
        let first = try #require(selected.first)
        #expect(first.coordinates.code == "S2 • E1")
        #expect(first.lastEpisodeNumber == 2)
        #expect(first.userData.isPlayed && first.userData.isFavorite)
        #expect(first.userData.progress == 0.5)
        #expect(first.timeLeft?.label == "2m left")
        #expect(first.image?.tag == "episode-art")
        #expect(first.item.poster?.tag == "series-art")
        #expect(selected.last?.isPlayable == false)
    }

    @Test func detailsCarryJellyfinPeopleStudiosRatingsAndIndexedChapters() throws {
        let rows = try decodeItems("""
        [
          {"Id":"movie","Type":"Movie","Name":"Movie","OfficialRating":"PG-13","CommunityRating":8.5,"CriticRating":79,"Genres":["Drama"],"ProviderIds":{"Imdb":"tt15","Tmdb":"444"},"Taglines":[" First "],"Studios":[{"Id":"studio","Name":"Apple TV+"}],"People":[{"Id":"actor","Name":"Actor","Type":"Actor","Role":"Lead","PrimaryImageTag":"face"},{"Id":"writer","Name":"Writer","Type":"Writer","PrimaryImageTag":"portrait"}],"Chapters":[{"Name":"Finale","StartPositionTicks":900000000,"ImageTag":"still"},{"StartPositionTicks":0},{"Name":"Invalid","StartPositionTicks":-1}]}
        ]
        """)
        let details = try #require(TitleDetails(rows[0]))
        #expect(details.certification == "PG-13")
        #expect(details.communityRating == 8.5)
        #expect(details.criticRating == 79)
        #expect(details.imdbID == "tt15")
        #expect(details.tmdbID == 444)
        #expect(details.studios.first?.logoMark == "appletv")
        #expect(TitleCompany.logoMark(for: "HBO Max") == "hbomaxwordmark")
        #expect(TitleCompany.logoMark(for: "Apple TV") == "appletvcurrent")
        #expect(TitleCompany.logoMark(for: "Netflix Studios") == nil)
        let networkLogo = try #require(details.studios.first?.networkLogo)
        #expect(networkLogo.aspect > 2)
        let svg = networkLogo.svg(ink: "#223344", surface: "#FFFFFF")
        #expect(svg.hasPrefix("<svg"))
        #expect(svg.contains("#223344"))
        #expect(!svg.contains("__INK__"))
        #expect(details.cast.first?.role == "Lead")
        #expect(details.cast.first?.image?.tag == "face")
        #expect(details.crew.first?.image?.tag == "portrait")
        #expect(details.chapters.map(\.name) == ["Chapter 2", "Finale"])
        #expect(details.chapters.map(\.index) == [1, 0])
        #expect(details.chapters.map(\.positionSeconds) == [0, 90])
    }

    private func decodeItems(_ json: String) throws -> [BaseItemDto] {
        try JSONDecoder().decode([BaseItemDto].self, from: Data(json.utf8))
    }
}
