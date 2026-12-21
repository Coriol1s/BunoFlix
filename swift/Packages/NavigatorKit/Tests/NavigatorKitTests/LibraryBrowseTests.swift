import Foundation
import JellyfinAPI
@testable import NavigatorKit
import Testing

struct LibraryViewTests {
    @Test func keepsMovieShowAndMixedLibrariesInServerOrder() {
        let views = LibraryView.browsable([
            (id: "m", name: "Movies", collectionType: "movies"),
            (id: "music", name: "Music", collectionType: "music"),
            (id: "t", name: "Shows", collectionType: "tvshows"),
            (id: "mixed", name: "Everything", collectionType: nil),
            (id: "mixed2", name: "Mixed", collectionType: "mixed"),
            (id: "books", name: "Books", collectionType: "books"),
            (id: "photos", name: "Photos", collectionType: "photos"),
            (id: "live", name: "Live TV", collectionType: "livetv"),
            (id: "lists", name: "Playlists", collectionType: "playlists"),
            (id: "sets", name: "Collections", collectionType: "boxsets"),
            (id: "home", name: "Home videos", collectionType: "homevideos"),
        ])
        #expect(views.map(\.id) == ["m", "t", "mixed", "mixed2"])
        #expect(views.map(\.kind) == [.movies, .tvshows, .mixed, .mixed])
    }

    @Test func dropsViewsWithoutAnIDOrNameAndRepeats() {
        let views = LibraryView.browsable([
            (id: nil, name: "Movies", collectionType: "movies"),
            (id: "a", name: "  ", collectionType: "movies"),
            (id: "b", name: "Films", collectionType: "MOVIES"),
            (id: "b", name: "Films again", collectionType: "movies"),
        ])
        #expect(views == [LibraryView(id: "b", name: "Films", kind: .movies)])
    }
}

struct LibraryChipTests {
    typealias Row = (id: String?, name: String?, collectionType: String?)

    @Test func theMoviesChipShowsWithTwoMovieLibrariesAndNotWithOne() {
        let two = LibraryView.chips([("a", "Films", "movies"), ("b", "Kids", "movies"), ("c", "Shows", "tvshows")] as [Row])
        #expect(two.map(\.id) == ["all-movies", "a", "b", "c"])
        #expect(two.first?.name == "Movies")
        #expect(two.first?.kind == .movies)
        let one = LibraryView.chips([("a", "Films", "movies"), ("c", "Shows", "tvshows")] as [Row])
        #expect(one.map(\.id) == ["a", "c"])
    }

    @Test func theTVShowsChipShowsWithTwoShowLibrariesAndNotWithOne() {
        let two = LibraryView.chips([("t1", "Series", "tvshows"), ("t2", "Anime", "tvshows"), ("m", "Films", "movies")] as [Row])
        #expect(two.map(\.id) == ["all-shows", "t1", "t2", "m"])
        #expect(two.first?.name == "TV shows")
        // both merged chips come first, movies before shows.
        let both = LibraryView.chips([("t1", "Series", "tvshows"), ("m1", "Films", "movies"),
                                      ("t2", "Anime", "tvshows"), ("m2", "Kids", "movies")] as [Row])
        #expect(both.map(\.id) == ["all-movies", "all-shows", "t1", "m1", "t2", "m2"])
    }

    @Test func mixedLibrariesDoNotCountTowardAMergedChip() {
        let views = LibraryView.chips([("a", "Films", "movies"), ("b", "Everything", nil), ("c", "Mixed", "mixed")] as [Row])
        #expect(views.map(\.id) == ["a", "b", "c"])
    }

    @Test func boxSetLibrariesBecomeChipsAfterTheLibrariesUnderTheServerNames() {
        let views = LibraryView.chips([
            ("sets1", "Streaming Services", "boxsets"),
            ("m", "Films", "movies"),
            ("music", "Music", "music"),
            ("sets2", "Movie Collections", "boxsets"),
            ("t", "Shows", "tvshows"),
            ("sets1", "Again", "boxsets"),
            (" ", "No id", "boxsets"),
        ] as [Row])
        #expect(views.map(\.id) == ["m", "t", "sets1", "sets2"])
        #expect(views.map(\.name) == ["Films", "Shows", "Streaming Services", "Movie Collections"])
        #expect(views.suffix(2).map(\.kind) == [.boxsets, .boxsets])
        // box set libraries stay out of the plain library list, so Search and others are unchanged.
        let plain = LibraryView.browsable([("sets1", "Streaming Services", "boxsets"), ("m", "Films", "movies"),
                                           ("t", "Shows", "tvshows")] as [Row])
        #expect(plain.map(\.id) == ["m", "t"])
    }

    @Test func theMergedChipsHaveStableSyntheticIds() {
        #expect(LibraryView.allMoviesID == "all-movies")
        #expect(LibraryView.allShowsID == "all-shows")
        #expect(LibraryView.isMergedID("all-movies"))
        #expect(LibraryView.isMergedID("all-shows"))
        #expect(!LibraryView.isMergedID("a-real-library-id"))
        let views = LibraryView.chips([("a", "Films", "movies"), ("b", "Kids", "movies"),
                                       ("c", "A", "tvshows"), ("d", "B", "tvshows")] as [Row])
        #expect(views.map(\.isMerged) == [true, true, false, false, false, false])
        // each chip saves its own choices under its id.
        let name = "library-chips-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = LibraryPreferencesStore(defaults: defaults)
        store.save(LibraryPreferences(sort: .dateAdded), userID: "u", libraryID: LibraryView.allMoviesID)
        #expect(store.preferences(userID: "u", libraryID: LibraryView.allMoviesID).sort == .dateAdded)
        #expect(store.preferences(userID: "u", libraryID: LibraryView.allShowsID) == .defaults)
        #expect(LibraryPreferencesStore.key(userID: "u", libraryID: LibraryView.allMoviesID) == "library.prefs.v1.u.all-movies")
    }

    @Test func eachChipListsItsOwnContent() {
        let views = LibraryView.chips([("a", "Films", "movies"), ("b", "Kids", "movies"),
                                       ("c", "Shows", "tvshows"), ("s", "Sets", "boxsets")] as [Row])
        #expect(views.map(\.content) == [.movies, .titles, .titles, .titles, .boxSets])
        #expect(LibraryView(id: LibraryView.allShowsID, name: "TV shows", kind: .tvshows).content == .shows)
    }
}

struct LibraryQueryTests {
    func value(_ items: [URLQueryItem], _ name: String) -> String? {
        items.first { $0.name == name }?.value
    }

    @Test func aMergedChipAsksForEveryMovieOrShowWithNoParent() {
        let movies = LibraryQuery(view: LibraryView(id: LibraryView.allMoviesID, name: "Movies", kind: .movies),
                                  preferences: LibraryPreferences(sort: .dateAdded, filters: LibraryFilters(favoritesOnly: true)))
        let items = movies.pageQuery(userID: "u", startIndex: 60)
        #expect(value(items, "parentId") == nil)
        #expect(value(items, "recursive") == "true")
        #expect(value(items, "includeItemTypes") == "Movie")
        #expect(value(items, "sortBy") == "DateCreated,SortName")
        #expect(value(items, "filters") == "IsFavorite")
        #expect(value(items, "startIndex") == "60")
        let shows = LibraryQuery(view: LibraryView(id: LibraryView.allShowsID, name: "TV shows", kind: .tvshows), preferences: .defaults)
        #expect(value(shows.pageQuery(userID: "u", startIndex: 0), "includeItemTypes") == "Series")
        #expect(value(shows.pageQuery(userID: "u", startIndex: 0), "parentId") == nil)
        // the letter counts use the same scope.
        let count = movies.countQuery(userID: "u", nameLessThan: "m")
        #expect(value(count, "parentId") == nil)
        #expect(value(count, "includeItemTypes") == "Movie")
        #expect(value(count, "nameLessThan") == "m")
        // the id alone is enough to know the scope, as for a saved selection.
        #expect(LibraryQuery(libraryID: LibraryView.allMoviesID).content == .movies)
    }

    @Test func aBoxSetLibraryAsksForItsBoxSetsAndIgnoresFilters() {
        let view = LibraryView(id: "sets", name: "Collections", kind: .boxsets)
        let filters = LibraryFilters(watch: .watched, favoritesOnly: true, genres: ["Drama"], decades: [1990], officialRatings: ["R"])
        let items = LibraryQuery(view: view, preferences: LibraryPreferences(sort: .dateAdded, filters: filters))
            .pageQuery(userID: "u", startIndex: 0)
        #expect(value(items, "parentId") == "sets")
        #expect(value(items, "includeItemTypes") == "BoxSet")
        #expect(value(items, "recursive") == "true")
        #expect(value(items, "sortBy") == "DateCreated,SortName")
        // box sets ask for their title count; movies and shows do not, as the server counts row by row.
        #expect(value(items, "fields") == "SortName,PrimaryImageAspectRatio,ProviderIds,ChildCount")
        #expect(value(LibraryQuery(libraryID: "lib").pageQuery(userID: "u", startIndex: 0), "fields") == LibraryQuery.fields)
        // a saved filter cannot reach the server, so it cannot empty the grid.
        #expect(value(items, "filters") == nil)
        #expect(value(items, "genres") == nil)
        #expect(value(items, "years") == nil)
        #expect(value(items, "officialRatings") == nil)
    }

    @Test func aBoxSetPageAsksForTheMoviesAndShowsUnderIt() {
        let filters = LibraryFilters(watch: .unwatched, genres: ["Drama"])
        let query = LibraryQuery(libraryID: "box", sort: .releaseDate, order: .ascending, filters: filters)
        let items = query.pageQuery(userID: "u", startIndex: 0)
        #expect(value(items, "parentId") == "box")
        #expect(value(items, "includeItemTypes") == "Movie,Series")
        #expect(value(items, "recursive") == "true")
        #expect(value(items, "sortBy") == "PremiereDate,ProductionYear,SortName")
        #expect(value(items, "filters") == "IsUnplayed")
        #expect(value(items, "genres") == "Drama")
        #expect(query.parentID == "box")
    }

    @Test func boxSetsSortByTitleAndDateAddedOnly() {
        #expect(LibraryContent.boxSets.sorts == [.title, .dateAdded])
        #expect(LibraryContent.titles.sorts == LibrarySort.allCases)
        #expect(LibraryContent.movies.sorts == LibrarySort.allCases)
        #expect(!LibraryContent.boxSets.offersFilters)
        #expect(LibraryContent.shows.offersFilters)
    }

    @Test func pageQueryAsksForOnePageOfMoviesAndShowsWithTheLayoutsArt() {
        let query = LibraryQuery(libraryID: "lib", sort: .title, order: .ascending, layout: .landscape)
        let items = query.pageQuery(userID: "user", startIndex: 120)
        #expect(value(items, "userId") == "user")
        #expect(value(items, "parentId") == "lib")
        #expect(value(items, "recursive") == "true")
        #expect(value(items, "includeItemTypes") == "Movie,Series")
        #expect(value(items, "sortBy") == "SortName")
        #expect(value(items, "sortOrder") == "Ascending")
        #expect(value(items, "startIndex") == "120")
        #expect(value(items, "limit") == "60")
        #expect(value(items, "enableTotalRecordCount") == "true")
        #expect(value(items, "enableUserData") == "true")
        #expect(value(items, "imageTypeLimit") == "1")
        #expect(value(items, "enableImageTypes") == "Thumb,Backdrop,Primary")
        #expect(value(items, "fields") == "SortName,PrimaryImageAspectRatio,ProviderIds")
        #expect(value(items, "filters") == nil)
        #expect(value(items, "genres") == nil)
        #expect(LibraryQuery(libraryID: "lib", layout: .posters).pageQuery(userID: "u", startIndex: 0)
            .first { $0.name == "enableImageTypes" }?.value == "Primary")
    }

    @Test func eachSortMapsToServerValuesWithATitleTiebreak() {
        #expect(LibrarySort.title.serverValues == ["SortName"])
        #expect(LibrarySort.dateAdded.serverValues == ["DateCreated", "SortName"])
        #expect(LibrarySort.releaseDate.serverValues == ["PremiereDate", "ProductionYear", "SortName"])
        #expect(LibrarySort.rating.serverValues == ["CommunityRating", "SortName"])
        #expect(LibrarySort.runtime.serverValues == ["Runtime", "SortName"])
        #expect(LibrarySort.lastPlayed.serverValues == ["DatePlayed", "SortName"])
        let items = LibraryQuery(libraryID: "lib", sort: .releaseDate, order: .descending).pageQuery(userID: "u", startIndex: 0)
        #expect(value(items, "sortBy") == "PremiereDate,ProductionYear,SortName")
        #expect(value(items, "sortOrder") == "Descending")
    }

    @Test func filtersMapToServerParameters() {
        let filters = LibraryFilters(watch: .inProgress, favoritesOnly: true, genres: ["Drama", "Action, Adventure"],
                                     decades: [1995, 1980], officialRatings: ["R", "PG-13"])
        let items = LibraryQuery(libraryID: "lib", filters: filters).pageQuery(userID: "u", startIndex: 0)
        #expect(value(items, "filters") == "IsResumable,IsFavorite")
        #expect(value(items, "genres") == "Action, Adventure|Drama")
        #expect(value(items, "years") == "1980,1981,1982,1983,1984,1985,1986,1987,1988,1989,1990,1991,1992,1993,1994,1995,1996,1997,1998,1999")
        #expect(value(items, "officialRatings") == "PG-13|R")
        #expect(value(LibraryQuery(libraryID: "l", filters: LibraryFilters(watch: .watched)).pageQuery(userID: "u", startIndex: 0), "filters") == "IsPlayed")
        #expect(value(LibraryQuery(libraryID: "l", filters: LibraryFilters(watch: .unwatched)).pageQuery(userID: "u", startIndex: 0), "filters") == "IsUnplayed")
    }

    @Test func countQueryAsksForNoItemsAndAddsTheNameBound() {
        let query = LibraryQuery(libraryID: "lib", filters: LibraryFilters(watch: .unwatched))
        let items = query.countQuery(userID: "u", nameLessThan: "m")
        #expect(value(items, "limit") == "0")
        #expect(value(items, "enableTotalRecordCount") == "true")
        #expect(value(items, "nameLessThan") == "m")
        #expect(value(items, "filters") == "IsUnplayed")
        #expect(value(items, "sortBy") == "SortName")
        #expect(value(query.countQuery(userID: "u"), "nameLessThan") == nil)
    }

    @Test func changingOnlyTheLayoutKeepsTheResultKey() {
        let posters = LibraryQuery(libraryID: "lib", layout: .posters)
        let list = LibraryQuery(libraryID: "lib", layout: .list)
        #expect(posters != list)
        #expect(posters.resultKey == list.resultKey)
        #expect(posters.resultKey != LibraryQuery(libraryID: "lib", sort: .rating).resultKey)
    }
}

struct LibraryFilterTests {
    @Test func filtersStaySortedAndCountWhatIsOn() {
        var filters = LibraryFilters.none
        #expect(!filters.isActive)
        filters.toggleGenre("Drama")
        filters.toggleGenre("Comedy")
        filters.toggleDecade(1994)
        filters.toggleOfficialRating("R")
        filters.favoritesOnly = true
        #expect(filters.genres == ["Comedy", "Drama"])
        #expect(filters.decades == [1990])
        #expect(filters.isActive)
        #expect(filters.activeCount == 5)
        filters.toggleGenre("Drama")
        filters.toggleDecade(1990)
        #expect(filters.genres == ["Comedy"])
        #expect(filters.decades.isEmpty)
    }

    @Test func filterOptionsGroupYearsIntoDecadesNewestFirst() {
        let options = LibraryFilterOptions(genres: ["Drama", " ", "Action", "Drama"], years: [1999, 2003, 1991, 0, 2010],
                                           officialRatings: ["R", "PG-13", "PG"])
        #expect(options.genres == ["Action", "Drama"])
        #expect(options.decades == [2010, 2000, 1990])
        #expect(LibraryFilterOptions.decadeLabel(1990) == "1990s")
        #expect(options.officialRatings == ["PG", "PG-13", "R"])
    }

    @Test func savedFiltersDropChoicesTheLibraryNoLongerOffers() {
        let filters = LibraryFilters(watch: .watched, genres: ["Drama", "Western"], decades: [1950, 1990], officialRatings: ["R", "X"])
        let options = LibraryFilterOptions(genres: ["Drama"], years: [1994], officialRatings: ["R"])
        #expect(filters.keeping(options) == LibraryFilters(watch: .watched, genres: ["Drama"], decades: [1990], officialRatings: ["R"]))
    }

    @Test func orderLabelsFitTheSort() {
        #expect(LibrarySort.title.orderLabel(.ascending) == "A to Z")
        #expect(LibrarySort.title.orderLabel(.descending) == "Z to A")
        #expect(LibrarySort.dateAdded.orderLabel(.descending) == "Newest first")
        #expect(LibrarySort.releaseDate.orderLabel(.ascending) == "Oldest first")
        #expect(LibrarySort.rating.orderLabel(.descending) == "Highest first")
        #expect(LibrarySort.runtime.orderLabel(.ascending) == "Shortest first")
        #expect(LibrarySort.lastPlayed.orders == [.descending, .ascending])
        #expect(LibrarySort.title.orders == [.ascending, .descending])
    }
}

struct LibraryPreferencesTests {
    func store() -> (LibraryPreferencesStore, UserDefaults) {
        let name = "library-prefs-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return (LibraryPreferencesStore(defaults: defaults), defaults)
    }

    @Test func preferencesRoundTripPerUserAndLibrary() {
        let (store, _) = store()
        var preferences = LibraryPreferences(sort: .rating, filters: LibraryFilters(genres: ["Drama"]), layout: .list)
        preferences.order = .ascending
        store.save(preferences, userID: "u1", libraryID: "movies")
        #expect(store.preferences(userID: "u1", libraryID: "movies") == preferences)
        #expect(store.preferences(userID: "u2", libraryID: "movies") == .defaults)
        #expect(store.preferences(userID: "u1", libraryID: "shows") == .defaults)
        #expect(LibraryPreferencesStore.key(userID: "u1", libraryID: "movies") == "library.prefs.v1.u1.movies")
        store.setSelectedLibraryID("shows", userID: "u1")
        #expect(store.selectedLibraryID(userID: "u1") == "shows")
        #expect(store.selectedLibraryID(userID: "u2") == nil)
    }

    @Test func unreadablePreferencesFallBackToTheDefaults() {
        let (store, defaults) = store()
        defaults.set(Data("not json".utf8), forKey: LibraryPreferencesStore.key(userID: "u", libraryID: "l"))
        #expect(store.preferences(userID: "u", libraryID: "l") == .defaults)
        defaults.set(Data(#"{"sort":"shuffle","order":"ascending"}"#.utf8), forKey: LibraryPreferencesStore.key(userID: "u", libraryID: "l"))
        #expect(store.preferences(userID: "u", libraryID: "l") == .defaults)
        defaults.set("a string", forKey: LibraryPreferencesStore.key(userID: "u", libraryID: "l"))
        #expect(store.preferences(userID: "u", libraryID: "l") == .defaults)
    }

    @Test func choosingASortStartsInItsDefaultOrder() {
        var preferences = LibraryPreferences.defaults
        #expect(preferences.order == .ascending)
        preferences.select(.dateAdded)
        #expect(preferences.order == .descending)
        preferences.order = .ascending
        preferences.select(.dateAdded)
        #expect(preferences.order == .ascending)
        preferences.select(.title)
        #expect(preferences.order == .ascending)
    }
}

struct LibraryLetterIndexTests {
    // 3 titles under #, 2 under A, none under B, 5 under C, the rest (90) from D on.
    let index = LibraryLetterIndex(total: 100, before: [3, 5, 5] + Array(repeating: 10, count: 23))

    @Test func ascendingOffsetsCountTheTitlesBeforeEachLetter() {
        #expect(index.offset(of: "#", order: .ascending) == 0)
        #expect(index.offset(of: "A", order: .ascending) == 3)
        #expect(index.offset(of: "B", order: .ascending) == 5)
        #expect(index.offset(of: "C", order: .ascending) == 5)
        #expect(index.offset(of: "D", order: .ascending) == 10)
    }

    @Test func descendingOffsetsCountFromTheEnd() {
        #expect(index.offset(of: "Z", order: .descending) == 0)
        // C's five titles end 10 from the start, so they start 90 from the end.
        #expect(index.offset(of: "C", order: .descending) == 90)
        #expect(index.offset(of: "A", order: .descending) == 95)
        #expect(index.offset(of: "#", order: .descending) == 97)
    }

    @Test func lettersWithNoTitlesAreMarked() {
        #expect(index.hasTitles("#"))
        #expect(index.hasTitles("A"))
        #expect(!index.hasTitles("B"))
        #expect(index.hasTitles("C"))
        #expect(!index.hasTitles("D"))
        #expect(index.hasTitles("Z"))
    }

    @Test func theLetterAtAnIndexFollowsTheOrder() {
        #expect(index.letter(at: 0, order: .ascending) == "#")
        #expect(index.letter(at: 4, order: .ascending) == "A")
        #expect(index.letter(at: 7, order: .ascending) == "C")
        #expect(index.letter(at: 50, order: .ascending) == "Z")
        #expect(index.letter(at: 0, order: .descending) == "Z")
        #expect(index.letter(at: 92, order: .descending) == "C")
        #expect(index.letter(at: 99, order: .descending) == "#")
    }

    @Test func countsAreClampedAndNeverGoBackwards() {
        let index = LibraryLetterIndex(total: 10, before: [4, 2, 50])
        #expect(index.before.prefix(3) == [4, 4, 10])
        #expect(index.before.count == 26)
        #expect(index.offset(of: "Z", order: .ascending) == 9)
        #expect(LibraryLetterIndex(total: 0, before: []).offset(of: "M", order: .descending) == 0)
        #expect(LibraryLetterIndex.bounds.first == "a")
        #expect(LibraryLetterIndex.bounds.count == 26)
        #expect(LibraryLetterIndex.letters.count == 27)
    }

    @Test func nameBoundsAreOffOnJellyfin10110To10112() {
        #expect(!LibraryLetterIndex.supportsNameBounds(serverVersion: "10.11.0"))
        #expect(!LibraryLetterIndex.supportsNameBounds(serverVersion: "10.11.1"))
        #expect(!LibraryLetterIndex.supportsNameBounds(serverVersion: "10.11.2.0"))
        #expect(LibraryLetterIndex.supportsNameBounds(serverVersion: "10.11.3"))
        #expect(LibraryLetterIndex.supportsNameBounds(serverVersion: "10.10.7"))
        #expect(LibraryLetterIndex.supportsNameBounds(serverVersion: "10.12.0"))
        #expect(LibraryLetterIndex.supportsNameBounds(serverVersion: nil))
        #expect(LibraryLetterIndex.supportsNameBounds(serverVersion: "unstable"))
    }

    @Test func aServerThatIgnoresNameBoundsIsNotTrusted() {
        // AIOMetadata answers every bound with the whole library.
        #expect(!LibraryLetterIndex(total: 94, before: Array(repeating: 94, count: 26)).honorsNameBounds)
        // or with nothing at all.
        #expect(!LibraryLetterIndex(total: 94, before: Array(repeating: 0, count: 26)).honorsNameBounds)
        // a real library splits somewhere.
        #expect(LibraryLetterIndex(total: 94, before: [3, 9] + Array(repeating: 60, count: 24)).honorsNameBounds)
        // one title, or none, says nothing about the server.
        #expect(LibraryLetterIndex(total: 1, before: Array(repeating: 1, count: 26)).honorsNameBounds)
        #expect(LibraryLetterIndex(total: 0, before: []).honorsNameBounds)
        // one count for every letter that is neither 0 nor the total still splits the titles.
        #expect(LibraryLetterIndex(total: 5, before: Array(repeating: 3, count: 26)).honorsNameBounds)
    }

    private var alphabetPage: [String] { (0..<24).map { String(UnicodeScalar(UInt8(97 + $0))) + " title" } }

    @Test func aPageInTitleOrderPassesTheSortCheck() {
        #expect(LibraryLetterIndex.sortsByName(alphabetPage))
        #expect(LibraryLetterIndex.sortsByName(alphabetPage.reversed(), order: .descending))
        // capitals and small letters compare as one.
        #expect(LibraryLetterIndex.sortsByName(["Alpha", "beta", "Charlie", "delta", "Echo", "foxtrot", "Golf", "hotel"]))
    }

    @Test func aPageOutOfTitleOrderFailsTheSortCheck() {
        // a server that ignores the sort returns its own order, as Duck's server does.
        #expect(!LibraryLetterIndex.sortsByName(["you can see everything", "blue film", "bad day", "dune: part two",
                                                  "clayface", "the man with the bag", "breeder", "odyssey", "dune", "la bola negra"]))
        #expect(!LibraryLetterIndex.sortsByName(alphabetPage.reversed()))
        #expect(!LibraryLetterIndex.sortsByName(alphabetPage, order: .descending))
    }

    @Test func aPageWithACoupleOfSwappedNeighborsStillPassesTheSortCheck() {
        var names = alphabetPage
        names.swapAt(3, 4)
        names.swapAt(12, 13)
        #expect(LibraryLetterIndex.sortsByName(names))
        // a short page is not judged.
        #expect(LibraryLetterIndex.sortsByName(["b", "a", "c"]))
    }

    @Test func theLetterCheckIsSavedPerServerAddress() {
        let defaults = UserDefaults(suiteName: "letters-\(UUID().uuidString)")!
        let store = LibraryPreferencesStore(defaults: defaults)
        #expect(store.honorsLetters(server: "https://jf.example") == nil)
        store.setHonorsLetters(false, server: "https://jf.example/")
        #expect(store.honorsLetters(server: "https://JF.example") == false)
        #expect(store.honorsLetters(server: "https://other.example") == nil)
        store.setHonorsLetters(true, server: "https://jf.example")
        #expect(store.honorsLetters(server: "https://jf.example/") == true)
    }
}

struct LibraryGridItemTests {
    @Test func pageRowsMapToSmallGridItems() throws {
        let data = Data("""
        {"Items":[
          {"Id":"m1","Type":"Movie","Name":"The Matrix","SortName":"matrix","ProductionYear":1999,"RunTimeTicks":81600000000,
           "OfficialRating":"R","CommunityRating":8.2,"ProviderIds":{"Imdb":"tt0133093"},"ImageTags":{"Primary":"p1","Thumb":"t1"},
           "BackdropImageTags":["b1"],"UserData":{"Key":"k1","ItemId":"m1","Played":false,"PlaybackPositionTicks":4080000000,"PlayedPercentage":50}},
          {"Id":"s1","Type":"Series","Name":"Show","BackdropImageTags":["b2"],"UserData":{"Key":"k2","ItemId":"s1","Played":true,"PlayedPercentage":40}},
          {"Id":"e1","Type":"Episode","Name":"Episode"},
          {"Id":"x","Type":"Movie","Name":"  "},
          {"Id":"b1","Type":"BoxSet","Name":"Netflix","ChildCount":24,"ImageTags":{"Primary":"p2"}}
        ],"TotalRecordCount":5}
        """.utf8)
        let result = try JSONDecoder().decode(BaseItemDtoQueryResult.self, from: data)
        let rows = result.items ?? []
        let posters = rows.compactMap { JellyfinService.gridItem($0, layout: .posters) }
        #expect(posters.map(\.id) == ["m1", "s1", "b1"])
        // a box set becomes a collection cell with the movie kind; nothing else is one.
        #expect(posters.map(\.isBoxSet) == [false, false, true])
        // only the box set carries a title count.
        #expect(posters.map(\.titleCount) == [nil, nil, 24])
        #expect(posters[2].kind == .movie)
        let movie = try #require(posters.first)
        #expect(movie.sortName == "matrix")
        #expect(movie.year == 1999)
        #expect(movie.runtimeMinutes == 136)
        #expect(movie.imdbID == "tt0133093")
        #expect(movie.image == ImageRef(itemID: "m1", kind: .primary, tag: "p1"))
        #expect(movie.progress == 0.5)
        #expect(movie.timeLeft?.label == "2h 10m left")
        #expect(!movie.isPlayed)
        #expect(movie.listDetail == "1999 · 2h 16m")
        let show = posters[1]
        #expect(show.sortName == "Show")
        #expect(show.image == nil)
        #expect(show.isPlayed)
        #expect(show.progress == nil)
        let landscape = rows.compactMap { JellyfinService.gridItem($0, layout: .landscape) }
        #expect(landscape.map(\.image) == [ImageRef(itemID: "m1", kind: .thumb, tag: "t1"), ImageRef(itemID: "s1", kind: .backdrop, tag: "b2"),
                                            ImageRef(itemID: "b1", kind: .primary, tag: "p2")])
    }

    @Test func listDetailShowsTheYearAndRuntimeOrRating() {
        #expect(LibraryGridItem(id: "a", kind: .series, name: "A", year: 2020, officialRating: "TV-MA").listDetail == "2020 · TV-MA")
        #expect(LibraryGridItem(id: "a", kind: .movie, name: "A", runtimeMinutes: 45).listDetail == "45m")
        #expect(LibraryGridItem(id: "a", kind: .movie, name: "A", year: 2001, runtimeMinutes: 120).listDetail == "2001 · 2h")
        #expect(LibraryGridItem(id: "a", kind: .movie, name: "A").listDetail == "")
        #expect(LibraryGridItem(id: "a", kind: .movie, name: "A", progress: 1).progress == nil)
    }

    @Test func aStartedTitleShowsTheTimeLeftRoundedUp() {
        let minute: Int64 = 600_000_000
        let started = LibraryGridItem(id: "a", kind: .movie, name: "A", progress: 0.5,
                                      runTimeTicks: 120 * minute, positionTicks: 86 * minute + minute / 2)
        #expect(started.timeLeft?.label == "34m left")
        #expect(started.timeLeft?.spoken == "34 minutes left")
        #expect(LibraryGridItem(id: "a", kind: .movie, name: "A", runTimeTicks: 120 * minute, positionTicks: 0).timeLeft == nil)
        #expect(LibraryGridItem(id: "a", kind: .movie, name: "A", progress: 0.5, positionTicks: minute).timeLeft == nil)
    }
}

struct AccountProfileTests {
    @Test func theInitialIsTheFirstLetterOrDigit() {
        #expect(AccountProfile.initial(of: "ayaan") == "A")
        #expect(AccountProfile.initial(of: "  _zoe") == "Z")
        #expect(AccountProfile.initial(of: "42") == "4")
        #expect(AccountProfile.initial(of: "") == "?")
    }

    @Test func theProfilePictureURLNeedsATag() throws {
        let session = StoredSession(server: URL(string: "https://jf.example/base")!, serverName: nil, userID: "u1",
                                    userName: "demo", accessToken: "token", deviceID: "d")
        let service = JellyfinService(session: session, clientInfo: .init(name: "Navigator", version: "1", deviceName: "test"))
        #expect(service.userImageURL(tag: nil, maxWidth: 120) == nil)
        #expect(service.userImageURL(tag: " ", maxWidth: 120) == nil)
        let url = try #require(service.userImageURL(tag: "abc", maxWidth: 120))
        #expect(url.absoluteString == "https://jf.example/base/Users/u1/Images/Primary?tag=abc&maxWidth=120&quality=90")
        let image = service.imageURL(ImageRef(itemID: "i", kind: .primary, tag: "t"), maxWidth: 240, quality: 75)
        #expect(image?.absoluteString == "https://jf.example/base/Items/i/Images/Primary?tag=t&maxWidth=240&quality=75")
    }
}

/// The letter source against a stub server, as Android's request tests
/// run it: one host per kind of server.
struct LibraryLetterSourceTests {
    private static let names = (0..<24).map { String(UnicodeScalar(UInt8(97 + $0))) + " title" }

    private func service(host: String) -> JellyfinService {
        let base = URL(string: "https://\(host)")!
        let session = StoredSession(server: base, serverName: "Stub", userID: "user", userName: "Stub",
                                    accessToken: "token", deviceID: "device")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LetterStubProtocol.self]
        let client = JellyfinClient(configuration: .init(url: base, accessToken: session.accessToken, client: "Navigator",
                                                         deviceName: "Tests", deviceID: session.deviceID, version: "1"),
                                    sessionConfiguration: configuration)
        return JellyfinService(session: session, client: client)
    }

    @Test func theLetterSourceRefusesAServerThatIgnoresNameBounds() async throws {
        let error = await #expect(throws: LibraryLettersUnavailable.self) {
            try await service(host: "ignores-bounds.test").libraryLetterIndex(LibraryQuery(libraryID: "lib"), first: nil)
        }
        #expect(error?.total == Self.names.count)
    }

    @Test func theLetterSourceRefusesAServerThatIgnoresTheTitleSort() async throws {
        await #expect(throws: LibraryLettersUnavailable.self) {
            try await service(host: "ignores-sort.test").libraryLetterIndex(LibraryQuery(libraryID: "lib"), first: nil)
        }
    }

    @Test func theLetterSourcePassesAServerThatSortsAndCountsNames() async throws {
        let index = try await service(host: "honors.test").libraryLetterIndex(LibraryQuery(libraryID: "lib"), first: "C")
        #expect(index.total == Self.names.count)
        #expect(index.before[2] == 2)
        // 27 counts and one page of titles to check the order.
        #expect(LetterStubProtocol.requests(host: "honors.test") == 28)
    }
}

private final class LetterStubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var counts: [String: Int] = [:]

    static func requests(host: String) -> Int {
        lock.withLock { counts[host] ?? 0 }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host, components.path == "/Items" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        Self.lock.withLock { Self.counts[host, default: 0] += 1 }
        func value(_ key: String) -> String? { components.queryItems?.first { $0.name == key }?.value }
        let names = LibraryLetterSourceTests.stubNames(shuffled: host == "ignores-sort.test")
        let bound = value("nameLessThan")
        // a server that drops nameLessThan counts the whole library for every bound.
        let count = bound == nil || host == "ignores-bounds.test" ? names.count : names.count { $0 < bound! }
        let rows = names.enumerated().map { #"{"Id":"m\#($0.offset)","Type":"Movie","Name":"\#($0.element)","SortName":"\#($0.element)"}"# }
        let items = value("limit") == "0" ? "[]" : "[" + rows.joined(separator: ",") + "]"
        let body = #"{"TotalRecordCount":\#(count),"Items":\#(items),"StartIndex":0}"#
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension LibraryLetterSourceTests {
    /// The stub library: "a title" to "x title", in order or in a fixed
    /// scramble for a server that ignores the sort.
    static func stubNames(shuffled: Bool) -> [String] {
        guard shuffled else { return names }
        // a fixed scramble, so the test never depends on a random order.
        return stride(from: 0, to: names.count, by: 2).map { names[$0] } + stride(from: 1, to: names.count, by: 2).map { names[$0] }.reversed()
    }
}
