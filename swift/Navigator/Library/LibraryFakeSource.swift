#if os(iOS)
// the library tab is iphone and ipad only; apple tv browses from home and search.
#if DEBUG
import NavigatorKit
import UIKit

/// A synthetic library for testing the grid at scale without a large
/// server. Debug builds only: launch with `-NavigatorFakeLibrary 10000`.
///
/// Names, sort values, watched state, genres, years and ratings come from
/// each title's index, so every launch shows the same library. Pages and
/// art arrive after a short delay, like a server on a good connection.
struct LibraryFakeSource: LibraryBrowseSource {
    static let scheme = "navigator-fake"
    static let argument = "NavigatorFakeLibrary"

    /// The size from the launch argument, or nil when it is not set.
    static var requestedCount: Int? {
        let count = UserDefaults.standard.integer(forKey: argument)
        return count > 0 ? min(count, 200_000) : nil
    }

    private struct Title: Sendable {
        let item: LibraryGridItem
        let dateAdded: Int
        let favorite: Bool
        let genres: [String]
        let resumable: Bool
    }

    private let titles: [Title]
    private let sorted: [LibrarySort: [Int]]
    /// Box sets for the collections chip, in title order: 40 of them, each
    /// holding the titles whose index leaves its number mod 400.
    private let boxes: [LibraryGridItem]

    init(count: Int) {
        let first = ["Silent", "Crimson", "Lost", "Golden", "Hidden", "Broken", "Midnight", "Northern", "Electric", "Paper",
                     "Quiet", "Wild", "Velvet", "Iron", "Last", "Burning", "Frozen", "Hollow", "Distant", "Bright",
                     "Young", "Upper", "Kind", "Yellow", "Open", "Jade", "Xenon", "Zero"]
        let second = ["Harbor", "River", "Empire", "Garden", "Signal", "Kingdom", "Station", "Summer", "Machine", "Letters",
                      "Orbit", "Mirror", "Winter", "Valley", "Witness", "Frontier", "Island", "Lantern", "Horizon", "Echo"]
        let genres = ["Action", "Adventure", "Animation", "Comedy", "Crime", "Documentary", "Drama", "Family", "Fantasy",
                      "History", "Horror", "Mystery", "Romance", "Science Fiction", "Thriller", "Western"]
        let ratings = ["G", "PG", "PG-13", "R", "TV-14", "TV-MA", "NR"]
        var titles: [Title] = []
        titles.reserveCapacity(count)
        for index in 0..<count {
            // a cheap integer hash, so neighbors do not look alike.
            var hash = UInt64(index) &* 0x9E37_79B9_7F4A_7C15
            hash ^= hash >> 29
            func pick(_ salt: UInt64, _ range: Int) -> Int { Int((hash &+ salt &* 0xBF58_476D_1CE4_E5B9) % UInt64(range)) }
            var name = "\(first[pick(1, first.count)]) \(second[pick(2, second.count)])"
            switch pick(3, 12) {
            case 0: name = "The " + name
            case 1: name = "\(pick(4, 99) + 1) " + name
            case 2: name = name + " \(pick(5, 4) + 2)"
            default: break
            }
            let sortName = Self.sortName(name) + " \(index)"
            let kind: CatalogKind = pick(6, 3) == 0 ? .series : .movie
            let played = pick(7, 6) == 0
            let resumable = !played && pick(8, 9) == 0
            // only a movie resumes, as on a real server.
            let resumes = resumable && kind == .movie
            let minutes = kind == .movie ? 80 + pick(10, 100) : nil
            let progress = resumes ? Double(5 + pick(14, 90)) / 100 : nil
            let ticks = minutes.map { Int64($0) * 600_000_000 }
            let item = LibraryGridItem(
                id: "fake-\(index)", kind: kind, name: name, sortName: sortName,
                year: 1950 + pick(9, 76), runtimeMinutes: minutes,
                communityRating: Double(30 + pick(11, 65)) / 10, officialRating: ratings[pick(12, ratings.count)],
                image: pick(13, 40) == 0 ? nil : ImageRef(itemID: "fake-\(index)", kind: .primary, tag: "\(index)"),
                isPlayed: played, progress: progress,
                runTimeTicks: ticks, positionTicks: ticks.flatMap { ticks in progress.map { Int64(Double(ticks) * $0) } }
            )
            titles.append(Title(item: item, dateAdded: pick(15, 1_000_000), favorite: pick(16, 10) == 0,
                                genres: [genres[pick(17, genres.count)], genres[pick(18, genres.count)]], resumable: resumes))
        }
        self.titles = titles
        boxes = (0..<40).map { number in
            let name = "\(first[number % first.count]) \(second[(number * 7) % second.count]) Collection"
            return LibraryGridItem(id: "fake-box-\(number)", kind: .movie, name: name, sortName: Self.sortName(name),
                                   year: 2000 + number % 20,
                                   image: ImageRef(itemID: "fake-box-\(number)", kind: .primary, tag: "\(number)"),
                                   isBoxSet: true)
        }.sorted { $0.sortName < $1.sortName }
        func order(_ key: (Title) -> Double) -> [Int] {
            titles.indices.sorted { key(titles[$0]) == key(titles[$1]) ? titles[$0].item.sortName < titles[$1].item.sortName : key(titles[$0]) < key(titles[$1]) }
        }
        sorted = [
            .title: titles.indices.sorted { titles[$0].item.sortName < titles[$1].item.sortName },
            .dateAdded: order { Double($0.dateAdded) },
            .releaseDate: order { Double($0.item.year ?? 0) },
            .rating: order { $0.item.communityRating ?? 0 },
            .runtime: order { Double($0.item.runtimeMinutes ?? 0) },
            .lastPlayed: order { $0.item.isPlayed || $0.resumable ? Double($0.dateAdded) : -1 },
        ]
    }

    /// Lowercased, without a leading article, as Jellyfin's sort names are.
    private static func sortName(_ name: String) -> String {
        let lower = name.lowercased()
        for article in ["the ", "a ", "an "] where lower.hasPrefix(article) {
            return String(lower.dropFirst(article.count))
        }
        return lower
    }

    /// The box sets in the query's order: title, else the order they were made.
    private func boxSets(_ query: LibraryQuery) -> [LibraryGridItem] {
        let ordered = query.sort == .title ? boxes : boxes.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
        return query.order == .ascending ? ordered : ordered.reversed()
    }

    /// Whether a title is under the query's library, merged chip or box set,
    /// so each chip lists its own slice.
    private func inScope(_ index: Int, _ query: LibraryQuery) -> Bool {
        let item = titles[index].item
        switch query.libraryID {
        case "fake-movies": return item.kind == .movie
        case "fake-movies-4k": return item.kind == .movie && index % 9 == 0
        case "fake-shows": return item.kind == .series
        case let id where id.hasPrefix("fake-box-"):
            return index % 400 == (Int(id.dropFirst("fake-box-".count)) ?? 0)
        default:
            switch query.content {
            case .movies: return item.kind == .movie
            case .shows: return item.kind == .series
            case .titles, .boxSets: return true
            }
        }
    }

    private func matches(_ query: LibraryQuery) -> [Int] {
        let filters = query.filters
        let years = Set(filters.years)
        var indices = sorted[query.sort] ?? []
        if query.order == .descending { indices.reverse() }
        return indices.filter { index in
            guard inScope(index, query) else { return false }
            guard filters.isActive else { return true }
            let title = titles[index]
            switch filters.watch {
            case .all: break
            case .watched: if !title.item.isPlayed { return false }
            case .unwatched: if title.item.isPlayed { return false }
            case .inProgress: if !title.resumable { return false }
            }
            if filters.favoritesOnly, !title.favorite { return false }
            if !filters.genres.isEmpty, !title.genres.contains(where: filters.genres.contains) { return false }
            if !years.isEmpty, !years.contains(title.item.year ?? 0) { return false }
            if !filters.officialRatings.isEmpty, !filters.officialRatings.contains(title.item.officialRating ?? "") { return false }
            return true
        }
    }

    /// Two movie libraries, so the merged "Movies" chip shows; one show
    /// library, so "TV shows" does not; and a collections library.
    func libraryViews() async throws -> [LibraryView] {
        try await Task.sleep(for: .milliseconds(150))
        return LibraryView.chips([
            (id: "fake-movies", name: "Movies", collectionType: "movies"),
            (id: "fake-movies-4k", name: "4K movies", collectionType: "movies"),
            (id: "fake-shows", name: "Shows", collectionType: "tvshows"),
            (id: "fake-collections", name: "Collections", collectionType: "boxsets"),
        ])
    }

    func libraryPage(_ query: LibraryQuery, startIndex: Int, limit: Int) async throws -> LibraryPage {
        try await Task.sleep(for: .milliseconds(120))
        if query.content == .boxSets {
            let all = boxSets(query)
            let lower = min(all.count, max(0, startIndex))
            return LibraryPage(items: Array(all[lower..<min(all.count, lower + limit)]), total: all.count)
        }
        let indices = matches(query)
        let lower = min(indices.count, max(0, startIndex))
        let upper = min(indices.count, lower + limit)
        let items = indices[lower..<upper].map { index in
            var item = titles[index].item
            // landscape asks for thumbs, as the server's thumb, else backdrop.
            if query.layout == .landscape, let image = item.image {
                item.image = ImageRef(itemID: image.itemID, kind: .thumb, tag: image.tag)
            }
            return item
        }
        return LibraryPage(items: items, total: indices.count)
    }

    func libraryLetterIndex(_ query: LibraryQuery) async throws -> LibraryLetterIndex {
        try await Task.sleep(for: .milliseconds(200))
        var ascending = query
        ascending.order = .ascending
        let names = query.content == .boxSets ? boxSets(ascending).map(\.sortName) : matches(ascending).map { titles[$0].item.sortName }
        let before = LibraryLetterIndex.bounds.map { bound in names.count { $0 < bound } }
        return LibraryLetterIndex(total: names.count, before: before)
    }

    func libraryFilterOptions(libraryID: String, content: LibraryContent) async throws -> LibraryFilterOptions {
        try await Task.sleep(for: .milliseconds(150))
        return LibraryFilterOptions(genres: titles.flatMap(\.genres), years: titles.compactMap(\.item.year),
                                    officialRatings: titles.compactMap(\.item.officialRating))
    }

    func libraryServerVersion() async throws -> String? { "10.11.6" }

    func libraryImageURL(_ image: ImageRef, maxWidth: Int, quality: Int) -> URL? {
        URL(string: "\(Self.scheme)://\(image.kind.rawValue.lowercased())/\(image.tag)?w=\(maxWidth)")
    }

    func catalogEntry(for item: LibraryGridItem, libraryArtwork: Bool) -> CatalogEntry {
        CatalogEntry(title: CatalogTitle(id: item.id, kind: item.kind, name: item.name), libraryItemID: item.id)
    }

    /// Fake art: a gradient keyed by the title's index, with its number.
    @concurrent
    static func art(for url: URL, maxPixel: CGFloat) async -> UIImage? {
        try? await Task.sleep(for: .milliseconds(60))
        guard !Task.isCancelled, let tag = url.pathComponents.last, let index = Int(tag) else { return nil }
        let landscape = url.host() != "primary"
        let long = min(maxPixel, 600)
        let size = landscape ? CGSize(width: long, height: long * 9 / 16) : CGSize(width: long * 2 / 3, height: long)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let hue = CGFloat((index * 47) % 360) / 360
            let colors = [UIColor(hue: hue, saturation: 0.55, brightness: 0.55, alpha: 1).cgColor,
                          UIColor(hue: hue, saturation: 0.7, brightness: 0.25, alpha: 1).cgColor]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            let text = "\(index)" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: size.width * 0.18, weight: .semibold),
                .foregroundColor: UIColor.white.withAlphaComponent(0.85),
            ]
            let box = text.size(withAttributes: attributes)
            text.draw(at: CGPoint(x: (size.width - box.width) / 2, y: (size.height - box.height) / 2), withAttributes: attributes)
        }
    }
}
#endif
#endif
