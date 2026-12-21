import Foundation

// MARK: Libraries

/// The kind of video a library holds, from its Jellyfin collection type.
public enum LibraryKind: String, Codable, Sendable {
    case movies
    case tvshows
    /// A library of movies and shows together, or one with no collection
    /// type set.
    case mixed
    /// A library of box sets (collections), which the browser lists as
    /// posters of their own.
    case boxsets

    /// The kind for a `/UserViews` collection type, or nil for a library the
    /// browser does not show yet (music, books, photos, Live TV, playlists,
    /// home videos). A box set library is not one of these:
    /// `LibraryView.collections` lists it.
    public init?(collectionType: String?) {
        let value = collectionType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch value {
        case "movies": self = .movies
        case "tvshows": self = .tvshows
        // a mixed movies and shows library reports no collection type, or
        // "mixed" on newer servers; "folders" is the plain folder library.
        case "", "mixed", "unknown", "folders": self = .mixed
        default: return nil
        }
    }
}

/// One library the user can browse: a Jellyfin user view.
public struct LibraryView: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let kind: LibraryKind

    public init(id: String, name: String, kind: LibraryKind) {
        self.id = id
        self.name = name
        self.kind = kind
    }

    /// The saved ID of the "Movies" chip, which lists every movie on the server.
    public static let allMoviesID = "all-movies"

    /// The saved ID of the "TV shows" chip, which lists every show on the server.
    public static let allShowsID = "all-shows"

    public static func isMergedID(_ id: String) -> Bool { id == allMoviesID || id == allShowsID }

    /// True for the chips that gather every movie or show across libraries.
    /// They have no `parentId`.
    public var isMerged: Bool { Self.isMergedID(id) }

    /// What this chip lists: titles, all movies, all shows, or box sets.
    public var content: LibraryContent {
        if id == Self.allMoviesID { return .movies }
        if id == Self.allShowsID { return .shows }
        return kind == .boxsets ? .boxSets : .titles
    }

    /// The box set libraries, after `browsable`'s libraries: `/UserViews`
    /// rows with the "boxsets" collection type, in the server's order, under
    /// the names the server gives them.
    public static func collections(_ views: [(id: String?, name: String?, collectionType: String?)]) -> [LibraryView] {
        var seen = Set<String>()
        return views.compactMap { view in
            guard view.collectionType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "boxsets",
                  let id = view.id?.nonBlank, let name = view.name?.nonBlank, seen.insert(id).inserted else { return nil }
            return LibraryView(id: id, name: name, kind: .boxsets)
        }
    }

    /// Every chip the Library tab offers, in order: "Movies" and "TV shows"
    /// for all titles across libraries, each only when the server has two or
    /// more libraries of that kind (one would repeat it), then the libraries
    /// in the server's order, then the box set libraries.
    public static func chips(_ views: [(id: String?, name: String?, collectionType: String?)]) -> [LibraryView] {
        let libraries = browsable(views)
        var merged: [LibraryView] = []
        if libraries.count(where: { $0.kind == .movies }) >= 2 {
            merged.append(LibraryView(id: allMoviesID, name: "Movies", kind: .movies))
        }
        if libraries.count(where: { $0.kind == .tvshows }) >= 2 {
            merged.append(LibraryView(id: allShowsID, name: "TV shows", kind: .tvshows))
        }
        return merged + libraries + collections(views)
    }

    /// The libraries to offer, in the server's order: movie, show and mixed
    /// video libraries with an ID and a name.
    public static func browsable(_ views: [(id: String?, name: String?, collectionType: String?)]) -> [LibraryView] {
        var seen = Set<String>()
        return views.compactMap { view in
            guard let id = view.id?.nonBlank, let name = view.name?.nonBlank,
                  let kind = LibraryKind(collectionType: view.collectionType), seen.insert(id).inserted else { return nil }
            return LibraryView(id: id, name: name, kind: kind)
        }
    }
}

// MARK: Content

/// What a query lists, which decides its item types and the choices that
/// make sense for it.
public enum LibraryContent: String, CaseIterable, Codable, Sendable {
    /// Movies and shows, in one library or in a box set.
    case titles
    /// Every movie on the server: the "Movies" chip.
    case movies
    /// Every show on the server: the "TV shows" chip.
    case shows
    /// The box sets of a box set library.
    case boxSets

    public var itemTypes: String {
        switch self {
        case .titles: "Movie,Series"
        case .movies: "Movie"
        case .shows: "Series"
        case .boxSets: "BoxSet"
        }
    }

    /// The sorts that fit: box sets have a name and a date added, nothing else.
    public var sorts: [LibrarySort] {
        self == .boxSets ? [.title, .dateAdded] : LibrarySort.allCases
    }

    /// False for box sets, where watched state, genre, decade and rating
    /// filters say nothing.
    public var offersFilters: Bool { self != .boxSets }

    /// The content a saved library ID lists when nothing says otherwise: the
    /// merged chips list one kind.
    public static func of(_ libraryID: String) -> LibraryContent {
        switch libraryID {
        case LibraryView.allMoviesID: .movies
        case LibraryView.allShowsID: .shows
        default: .titles
        }
    }
}

// MARK: Sort and filters

/// What the grid sorts by.
public enum LibrarySort: String, CaseIterable, Codable, Sendable {
    case title
    case dateAdded
    case releaseDate
    case rating
    case runtime
    case lastPlayed

    public var label: String {
        switch self {
        case .title: "Title"
        case .dateAdded: "Date added"
        case .releaseDate: "Release date"
        case .rating: "Rating"
        case .runtime: "Runtime"
        case .lastPlayed: "Last played"
        }
    }

    /// The server's `sortBy` values. Ties fall back to the sort name, so a
    /// page boundary never splits or repeats titles with equal values.
    public var serverValues: [String] {
        switch self {
        case .title: ["SortName"]
        case .dateAdded: ["DateCreated", "SortName"]
        // a title with no premiere date still sorts by its year.
        case .releaseDate: ["PremiereDate", "ProductionYear", "SortName"]
        case .rating: ["CommunityRating", "SortName"]
        case .runtime: ["Runtime", "SortName"]
        case .lastPlayed: ["DatePlayed", "SortName"]
        }
    }

    /// The order a sort starts in: A to Z for titles, the newest, highest
    /// or longest first for the rest.
    public var defaultOrder: LibrarySortOrder {
        self == .title ? .ascending : .descending
    }

    /// The menu label for an order under this sort.
    public func orderLabel(_ order: LibrarySortOrder) -> String {
        let ascending = order == .ascending
        switch self {
        case .title: return ascending ? "A to Z" : "Z to A"
        case .dateAdded, .releaseDate, .lastPlayed: return ascending ? "Oldest first" : "Newest first"
        case .rating: return ascending ? "Lowest first" : "Highest first"
        case .runtime: return ascending ? "Shortest first" : "Longest first"
        }
    }

    /// The orders in menu order: the sort's default first.
    public var orders: [LibrarySortOrder] {
        defaultOrder == .ascending ? [.ascending, .descending] : [.descending, .ascending]
    }
}

public enum LibrarySortOrder: String, CaseIterable, Codable, Sendable {
    case ascending
    case descending

    public var serverValue: String { self == .ascending ? "Ascending" : "Descending" }
}

/// The watched state filter.
public enum LibraryWatchFilter: String, CaseIterable, Codable, Sendable {
    case all
    case unwatched
    case watched
    case inProgress

    public var label: String {
        switch self {
        case .all: "All"
        case .unwatched: "Unwatched"
        case .watched: "Watched"
        case .inProgress: "In progress"
        }
    }

    /// The server's `filters` value, or nil for all titles.
    public var serverValue: String? {
        switch self {
        case .all: nil
        case .unwatched: "IsUnplayed"
        case .watched: "IsPlayed"
        case .inProgress: "IsResumable"
        }
    }
}

/// The filters on one library. Lists are kept sorted, so two equal
/// selections compare and save the same.
public struct LibraryFilters: Hashable, Codable, Sendable {
    public var watch: LibraryWatchFilter
    public var favoritesOnly: Bool
    public var genres: [String]
    /// Decade starts, such as 1990. A decade asks for its ten years.
    public var decades: [Int]
    public var officialRatings: [String]

    public init(watch: LibraryWatchFilter = .all, favoritesOnly: Bool = false, genres: [String] = [],
                decades: [Int] = [], officialRatings: [String] = []) {
        self.watch = watch
        self.favoritesOnly = favoritesOnly
        self.genres = Array(Set(genres)).sorted()
        self.decades = Array(Set(decades.map(Self.decade(of:)))).sorted()
        self.officialRatings = Array(Set(officialRatings)).sorted()
    }

    public static let none = LibraryFilters()

    /// True when any filter narrows the library.
    public var isActive: Bool { self != .none }

    /// How many filters are on, for the button's label.
    public var activeCount: Int {
        (watch == .all ? 0 : 1) + (favoritesOnly ? 1 : 0) + genres.count + decades.count + officialRatings.count
    }

    /// The years the selected decades cover, in order.
    public var years: [Int] {
        decades.flatMap { Array($0...($0 + 9)) }
    }

    public static func decade(of year: Int) -> Int {
        year - ((year % 10) + 10) % 10
    }

    /// Adds or removes one value, keeping the lists sorted.
    public mutating func toggleGenre(_ genre: String) {
        self = LibraryFilters(watch: watch, favoritesOnly: favoritesOnly, genres: genres.toggling(genre),
                              decades: decades, officialRatings: officialRatings)
    }

    public mutating func toggleDecade(_ decade: Int) {
        self = LibraryFilters(watch: watch, favoritesOnly: favoritesOnly, genres: genres,
                              decades: decades.toggling(Self.decade(of: decade)), officialRatings: officialRatings)
    }

    public mutating func toggleOfficialRating(_ rating: String) {
        self = LibraryFilters(watch: watch, favoritesOnly: favoritesOnly, genres: genres,
                              decades: decades, officialRatings: officialRatings.toggling(rating))
    }

    /// Drops selections the library no longer offers, so a saved filter
    /// for a removed genre cannot hide every title.
    public func keeping(_ options: LibraryFilterOptions) -> LibraryFilters {
        let decadeOptions = Set(options.decades)
        return LibraryFilters(watch: watch, favoritesOnly: favoritesOnly,
                              genres: genres.filter(options.genres.contains),
                              decades: decades.filter(decadeOptions.contains),
                              officialRatings: officialRatings.filter(options.officialRatings.contains))
    }
}

private extension Array where Element: Equatable {
    func toggling(_ value: Element) -> [Element] {
        contains(value) ? filter { $0 != value } : self + [value]
    }
}

/// The filter choices one library offers, from the server.
public struct LibraryFilterOptions: Hashable, Codable, Sendable {
    public let genres: [String]
    public let years: [Int]
    public let officialRatings: [String]

    public init(genres: [String], years: [Int], officialRatings: [String]) {
        self.genres = Array(Set(genres.compactMap(\.nonBlank))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        self.years = Array(Set(years.filter { $0 > 0 })).sorted()
        self.officialRatings = Array(Set(officialRatings.compactMap(\.nonBlank))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public static let empty = LibraryFilterOptions(genres: [], years: [], officialRatings: [])

    /// The decades the years fall in, newest first.
    public var decades: [Int] {
        Array(Set(years.map(LibraryFilters.decade(of:)))).sorted(by: >)
    }

    /// "1990s".
    public static func decadeLabel(_ decade: Int) -> String { "\(decade)s" }
}

// MARK: Layout

/// How the grid draws each title.
public enum LibraryLayout: String, CaseIterable, Codable, Sendable {
    /// 2:3 posters with the title and year.
    case posters
    /// 16:9 art with the title under it.
    case landscape
    /// One row per title with a small poster.
    case list

    public var label: String {
        switch self {
        case .posters: "Posters"
        case .landscape: "Landscape"
        case .list: "List"
        }
    }

    /// The image types a page asks for: only what this layout draws.
    public var imageTypes: [String] {
        switch self {
        case .posters, .list: ["Primary"]
        // landscape art prefers a thumb, then a backdrop, then the poster.
        case .landscape: ["Thumb", "Backdrop", "Primary"]
        }
    }
}

// MARK: Query

/// One library's sort, order and filters, and the view that decides which
/// images a page carries.
public struct LibraryQuery: Hashable, Sendable {
    public var libraryID: String
    public var sort: LibrarySort
    public var order: LibrarySortOrder
    public var filters: LibraryFilters
    public var layout: LibraryLayout
    public var content: LibraryContent

    public init(libraryID: String, sort: LibrarySort = .title, order: LibrarySortOrder = .ascending,
                filters: LibraryFilters = .none, layout: LibraryLayout = .posters, content: LibraryContent? = nil) {
        self.libraryID = libraryID
        self.sort = sort
        self.order = order
        self.filters = filters
        self.layout = layout
        self.content = content ?? LibraryContent.of(libraryID)
    }

    public init(libraryID: String, preferences: LibraryPreferences, content: LibraryContent? = nil) {
        self.init(libraryID: libraryID, sort: preferences.sort, order: preferences.order,
                  filters: preferences.filters, layout: preferences.layout, content: content)
    }

    public init(view: LibraryView, preferences: LibraryPreferences) {
        self.init(libraryID: view.id, preferences: preferences, content: view.content)
    }

    /// The parent the server lists under: the library, or the box set whose
    /// titles this is. The merged chips have none, so the server lists every
    /// library at once.
    public var parentID: String? { LibraryView.isMergedID(libraryID) ? nil : libraryID }

    /// The part of the query that decides which titles match and in what
    /// order. Changing only the layout keeps the count and letter offsets.
    public var resultKey: LibraryQuery {
        var key = self
        key.layout = .posters
        return key
    }

    /// The page size: about three screens of posters on a phone.
    public static let pageSize = 60
    public static let itemTypes = "Movie,Series"
    public static let fields = "SortName,PrimaryImageAspectRatio,ProviderIds"

    /// The `/Items` query for one page.
    public func pageQuery(userID: String, startIndex: Int, limit: Int = LibraryQuery.pageSize) -> [URLQueryItem] {
        common(userID: userID) + [
            URLQueryItem(name: "startIndex", value: String(max(0, startIndex))),
            URLQueryItem(name: "limit", value: String(max(0, limit))),
            URLQueryItem(name: "enableTotalRecordCount", value: "true"),
            URLQueryItem(name: "enableUserData", value: "true"),
            URLQueryItem(name: "enableImages", value: "true"),
            URLQueryItem(name: "imageTypeLimit", value: "1"),
            URLQueryItem(name: "enableImageTypes", value: layout.imageTypes.joined(separator: ",")),
            // only box sets ask for a count: the server counts each row's titles, too slow for a page of movies or shows.
            URLQueryItem(name: "fields", value: content == .boxSets ? Self.fields + ",ChildCount" : Self.fields),
        ]
    }

    /// The `/Items` query that counts matches, optionally only those whose
    /// sort name sorts before `nameLessThan`.
    public func countQuery(userID: String, nameLessThan: String? = nil) -> [URLQueryItem] {
        var items = common(userID: userID) + [
            URLQueryItem(name: "limit", value: "0"),
            URLQueryItem(name: "enableTotalRecordCount", value: "true"),
            URLQueryItem(name: "enableUserData", value: "false"),
            URLQueryItem(name: "enableImages", value: "false"),
        ]
        if let nameLessThan { items.append(URLQueryItem(name: "nameLessThan", value: nameLessThan)) }
        return items
    }

    private func common(userID: String) -> [URLQueryItem] {
        var items = [URLQueryItem(name: "userId", value: userID)]
        if let parentID { items.append(URLQueryItem(name: "parentId", value: parentID)) }
        items += [
            URLQueryItem(name: "recursive", value: "true"),
            URLQueryItem(name: "includeItemTypes", value: content.itemTypes),
            // a movie library can group films into their collections; the
            // grid lists every film.
            URLQueryItem(name: "collapseBoxSetItems", value: "false"),
            URLQueryItem(name: "sortBy", value: sort.serverValues.joined(separator: ",")),
            URLQueryItem(name: "sortOrder", value: order.serverValue),
        ]
        // box sets have no watched state, genres, years or ratings of their
        // own, so no saved filter reaches the server.
        guard content.offersFilters else { return items }
        var filterValues: [String] = []
        if let watch = filters.watch.serverValue { filterValues.append(watch) }
        if filters.favoritesOnly { filterValues.append("IsFavorite") }
        if !filterValues.isEmpty { items.append(URLQueryItem(name: "filters", value: filterValues.joined(separator: ","))) }
        // jellyfin splits list values on "|", so a genre with a comma stays whole.
        if !filters.genres.isEmpty { items.append(URLQueryItem(name: "genres", value: filters.genres.joined(separator: "|"))) }
        if !filters.decades.isEmpty { items.append(URLQueryItem(name: "years", value: filters.years.map(String.init).joined(separator: ","))) }
        if !filters.officialRatings.isEmpty {
            items.append(URLQueryItem(name: "officialRatings", value: filters.officialRatings.joined(separator: "|")))
        }
        return items
    }
}

// MARK: Preferences

/// What one user chose for one library. Saved per user and library.
public struct LibraryPreferences: Hashable, Codable, Sendable {
    public var sort: LibrarySort
    public var order: LibrarySortOrder
    public var filters: LibraryFilters
    public var layout: LibraryLayout

    public init(sort: LibrarySort = .title, order: LibrarySortOrder? = nil,
                filters: LibraryFilters = .none, layout: LibraryLayout = .posters) {
        self.sort = sort
        self.order = order ?? sort.defaultOrder
        self.filters = filters
        self.layout = layout
    }

    public static let defaults = LibraryPreferences()

    /// Picks a sort in its default order, as the menu does.
    public mutating func select(_ sort: LibrarySort) {
        guard sort != self.sort else { return }
        self.sort = sort
        order = sort.defaultOrder
    }
}

/// Saves `LibraryPreferences` and the selected library in `UserDefaults`.
/// A value that cannot be read falls back to the defaults.
public struct LibraryPreferencesStore: @unchecked Sendable {
    // versioned, so a later shape change can start over instead of misreading.
    public static let prefix = "library.prefs.v1"
    public static let selectedPrefix = "library.selected.v1"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public static func key(userID: String, libraryID: String) -> String {
        "\(prefix).\(userID).\(libraryID)"
    }

    public func preferences(userID: String, libraryID: String) -> LibraryPreferences {
        guard let data = defaults.data(forKey: Self.key(userID: userID, libraryID: libraryID)),
              let saved = try? JSONDecoder().decode(LibraryPreferences.self, from: data) else { return .defaults }
        return saved
    }

    public func save(_ preferences: LibraryPreferences, userID: String, libraryID: String) {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        defaults.set(data, forKey: Self.key(userID: userID, libraryID: libraryID))
    }

    public func selectedLibraryID(userID: String) -> String? {
        defaults.string(forKey: "\(Self.selectedPrefix).\(userID)")
    }

    public func setSelectedLibraryID(_ id: String, userID: String) {
        defaults.set(id, forKey: "\(Self.selectedPrefix).\(userID)")
    }

    public static let lettersPrefix = "library.letters.v1"

    /// Whether this server's counts and title sort can place a letter, from
    /// an earlier visit; nil for a server not checked yet. Kept per address,
    /// so a later visit to a server that cannot reserves no letter lane.
    public func honorsLetters(server: String) -> Bool? {
        defaults.object(forKey: Self.lettersKey(server: server)) as? Bool
    }

    public func setHonorsLetters(_ honors: Bool, server: String) {
        defaults.set(honors, forKey: Self.lettersKey(server: server))
    }

    private static func lettersKey(server: String) -> String {
        var address = server.lowercased()
        while address.hasSuffix("/") { address.removeLast() }
        return "\(lettersPrefix).\(address)"
    }
}

// MARK: Grid items

/// A title as one grid cell draws it. Kept small, so a 10,000-title
/// library stays a few megabytes in memory.
public struct LibraryGridItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let kind: CatalogKind
    public let name: String
    public let sortName: String
    public var year: Int?
    public var runtimeMinutes: Int?
    public var communityRating: Double?
    public var officialRating: String?
    public var imdbID: String?
    /// The art the current layout asked for: the poster, or for landscape
    /// the thumb, else the backdrop, else the poster.
    public var image: ImageRef?
    public var isPlayed: Bool
    /// How far a started title is, from 0 to 1, or nil when not started.
    public var progress: Double?
    /// The server's run time and resume point, in 100 ns ticks, for the
    /// time left beside the progress capsule.
    public var runTimeTicks: Int64?
    public var positionTicks: Int64?
    /// True for a box set: the cell opens a page of its titles, not a title page.
    public var isBoxSet: Bool
    /// How many titles a box set holds, for its list row, or nil when the server did not say.
    public var titleCount: Int?

    public init(id: String, kind: CatalogKind, name: String, sortName: String? = nil, year: Int? = nil,
                runtimeMinutes: Int? = nil, communityRating: Double? = nil, officialRating: String? = nil,
                imdbID: String? = nil, image: ImageRef? = nil, isPlayed: Bool = false, progress: Double? = nil,
                runTimeTicks: Int64? = nil, positionTicks: Int64? = nil, isBoxSet: Bool = false,
                titleCount: Int? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.sortName = sortName?.nonBlank ?? name
        self.year = year
        self.runtimeMinutes = runtimeMinutes
        self.communityRating = communityRating
        self.officialRating = officialRating?.nonBlank
        self.imdbID = imdbID
        self.image = image
        self.isPlayed = isPlayed
        self.progress = progress.flatMap { $0 > 0 && $0 < 1 ? $0 : nil }
        self.runTimeTicks = runTimeTicks
        self.positionTicks = positionTicks
        self.isBoxSet = isBoxSet
        self.titleCount = titleCount
    }

    /// "33m left" and "33 minutes left" for a started title, rounded up to
    /// the minute as Continue Watching does, or nil when it is not started
    /// or its length is unknown.
    public var timeLeft: (label: String, spoken: String)? {
        guard progress != nil, let runTimeTicks, let positionTicks, runTimeTicks > positionTicks else { return nil }
        let seconds = Double(runTimeTicks - positionTicks) / 10_000_000
        return TimeLeft.format(minutes: max(1, Int((seconds / 60).rounded(.up))))
    }

    /// The list row's second line: the year, then the runtime for a movie
    /// or the age rating for a show (or a movie with no runtime).
    public var listDetail: String {
        var parts: [String] = []
        if let year { parts.append(String(year)) }
        if kind == .movie, let minutes = runtimeMinutes, minutes > 0 {
            parts.append(Self.runtime(minutes))
        } else if let rating = officialRating {
            parts.append(rating)
        }
        return parts.joined(separator: " · ")
    }

    /// "2h 39m", "45m".
    public static func runtime(_ minutes: Int) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return "\(rest)m" }
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }
}

/// One page of a library query.
public struct LibraryPage: Hashable, Sendable {
    public let items: [LibraryGridItem]
    public let total: Int

    public init(items: [LibraryGridItem], total: Int) {
        self.items = items
        self.total = total
    }
}

// MARK: Letter index

/// Where each letter starts in a title-sorted library, from one count per
/// letter (`nameLessThan`). The server compares lowercased sort names, so
/// "The Matrix" counts under M.
/// The server answered, but its answers cannot place a letter: it ignores
/// name bounds or the title sort. The screen leaves the A to Z rail out
/// rather than show one that jumps to the wrong place.
public struct LibraryLettersUnavailable: Error, Sendable {
    public let message: String
    public let total: Int

    public init(_ message: String, total: Int) {
        self.message = message
        self.total = total
    }
}

public struct LibraryLetterIndex: Hashable, Sendable {
    /// "#" then A to Z.
    public static let letters: [String] = ["#"] + (0..<26).map { String(UnicodeScalar(UInt8(65 + $0))) }

    public let total: Int
    /// How many titles sort before each of A to Z, in order.
    public let before: [Int]

    /// `before` holds the 26 counts for A to Z. Counts are clamped to the
    /// total and made non-decreasing, so a count that changed between two
    /// requests cannot produce a jump backwards.
    public init(total: Int, before: [Int]) {
        let total = max(0, total)
        var running = 0
        var clamped: [Int] = []
        for index in 0..<26 {
            let value = index < before.count ? before[index] : running
            running = max(running, min(total, max(0, value)))
            clamped.append(running)
        }
        self.total = total
        self.before = clamped
    }

    /// The `nameLessThan` value for each count: "a" to "z".
    public static var bounds: [String] { letters.dropFirst().map { $0.lowercased() } }

    /// Titles that sort before `letter`: 0 for "#".
    private func start(_ letter: String) -> Int {
        guard let position = Self.letters.firstIndex(of: letter), position > 0 else { return 0 }
        return before[position - 1]
    }

    /// Titles that sort before the letter after `letter`: the total for Z.
    private func end(_ letter: String) -> Int {
        guard let position = Self.letters.firstIndex(of: letter) else { return total }
        return position < 26 ? before[position] : total
    }

    /// The index of the first title under `letter` in this order. Ascending,
    /// "#" is 0; descending, Z is 0.
    public func offset(of letter: String, order: LibrarySortOrder) -> Int {
        let value = order == .ascending ? start(letter) : total - end(letter)
        return max(0, min(max(0, total - 1), value))
    }

    /// True when some title sorts under `letter`.
    public func hasTitles(_ letter: String) -> Bool {
        end(letter) > start(letter)
    }

    /// The letter the title at `index` sorts under, in this order.
    public func letter(at index: Int, order: LibrarySortOrder) -> String {
        let position = order == .ascending ? index : total - 1 - index
        for letter in Self.letters.reversed() where hasTitles(letter) && start(letter) <= position {
            return letter
        }
        return Self.letters[0]
    }

    /// Jellyfin 10.11.0 to 10.11.2 compare only the first character of a
    /// name bound, so their counts land on the wrong titles. Other versions,
    /// and an unknown one, are fine.
    public static func supportsNameBounds(serverVersion: String?) -> Bool {
        guard let parts = serverVersion?.split(separator: ".").compactMap({ Int($0) }), parts.count >= 3 else { return true }
        return !(parts[0] == 10 && parts[1] == 11 && (0...2).contains(parts[2]))
    }

    /// False when the counts look like a server that ignores
    /// `nameLessThan`, as services that imitate Jellyfin do: with more than
    /// one title, every bound returns the same number, and that number is 0
    /// or the whole library. A real library has letters that split its
    /// titles, so the counts differ somewhere.
    public var honorsNameBounds: Bool {
        guard total > 1, let first = before.first else { return true }
        return !(before.allSatisfy { $0 == first } && (first == 0 || first == total))
    }

    /// The positions in `bounds` whose counts place `letter`: the bound
    /// before it and its own. "#" needs only its own.
    static func boundPositions(for letter: String) -> [Int] {
        guard let position = letters.firstIndex(of: letter) else { return [] }
        return [position - 1, position].filter { (0..<26).contains($0) }
    }

    /// A page this short says too little about the order, so it passes.
    public static let sortSampleMinimum = 8

    /// Whether a page asked for in title order came back in title order.
    /// `names` are the sort names of a page read from the top. Pairs the
    /// wrong way round may be up to a tenth of all pairs: a few neighbours
    /// can swap on culture-aware ordering, and a server that ignores the
    /// sort swaps most of them.
    public static func sortsByName(_ names: [String], order: LibrarySortOrder = .ascending) -> Bool {
        guard names.count >= sortSampleMinimum else { return true }
        let lowered = names.map { $0.lowercased() }
        let pairs = lowered.count - 1
        let reversed = zip(lowered, lowered.dropFirst()).count { order == .ascending ? $0 > $1 : $0 < $1 }
        return Double(reversed) <= Double(pairs) * 0.1
    }
}

// MARK: Source

/// Where the library browser reads from: the Jellyfin server, or a
/// synthetic library in Debug builds.
public protocol LibraryBrowseSource: Sendable {
    /// The libraries the user can browse.
    func libraryViews() async throws -> [LibraryView]
    /// One page, with the total match count.
    func libraryPage(_ query: LibraryQuery, startIndex: Int, limit: Int) async throws -> LibraryPage
    /// How many titles sort before each of A to Z under `query`.
    func libraryLetterIndex(_ query: LibraryQuery) async throws -> LibraryLetterIndex
    /// The same counts, asking for `first`'s two counts before the rest, so
    /// a jump to that letter waits on as few requests as it can. A source
    /// with no order to change ignores `first`.
    func libraryLetterIndex(_ query: LibraryQuery, first: String?) async throws -> LibraryLetterIndex
    /// The genres, years and ratings one library offers. A merged chip has no
    /// library: it asks for its `content` everywhere.
    func libraryFilterOptions(libraryID: String, content: LibraryContent) async throws -> LibraryFilterOptions
    /// The server's version, such as "10.11.3".
    func libraryServerVersion() async throws -> String?
    /// A sized image URL for a grid cell.
    func libraryImageURL(_ image: ImageRef, maxWidth: Int, quality: Int) -> URL?
    /// The title page entry a cell opens, as Search builds one for a
    /// library match.
    func catalogEntry(for item: LibraryGridItem, libraryArtwork: Bool) -> CatalogEntry
}

public extension LibraryBrowseSource {
    func libraryLetterIndex(_ query: LibraryQuery, first: String?) async throws -> LibraryLetterIndex {
        try await libraryLetterIndex(query)
    }

    func libraryFilterOptions(libraryID: String) async throws -> LibraryFilterOptions {
        try await libraryFilterOptions(libraryID: libraryID, content: .of(libraryID))
    }
}
