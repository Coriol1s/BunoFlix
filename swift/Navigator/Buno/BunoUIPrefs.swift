import Foundation
import NavigatorKit

/// BunoFlix display settings carried over from the Flutter app, read where
/// the screens draw. Written by Settings with @AppStorage under these keys.
enum BunoUIPrefs {
    enum Key {
        static let nextUp = "bunoflix.home.nextUp"
        static let homeOrder = "bunoflix.home.order"
        static let homeHidden = "bunoflix.home.hidden"
        static let moonbaseRows = "bunoflix.home.moonbaseRows"
        static let posterBadges = "bunoflix.cards.badges"
        static let libraryOrder = "bunoflix.library.order"
        static let libraryHidden = "bunoflix.library.hidden"
        static let libraryKnown = "bunoflix.library.known"
        static let watchedMarks = "bunoflix.library.watchedMarks"
        static let ratingChips = "bunoflix.title.ratingChips"
        static let episodeRatings = "bunoflix.title.episodeRatings"
        static let downloadsTab = "bunoflix.tabs.downloads"
        static let sportsTab = "bunoflix.tabs.sports"
        static let subtitleBackground = "bunoflix.subs.background"
        static let subtitleRaise = "bunoflix.subs.raise"
        static let homeRowsChanged = "bunoflix.home.rowsChanged"
    }

    private static var defaults: UserDefaults { .standard }

    static func flag(_ key: String, _ fallback: Bool) -> Bool {
        defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
    }

    static func list(_ key: String) -> [String] { defaults.stringArray(forKey: key) ?? [] }
    static func setList(_ key: String, _ value: [String]) { defaults.set(value, forKey: key) }

    static var posterBadges: Bool { flag(Key.posterBadges, true) }
    static var watchedMarks: Bool { flag(Key.watchedMarks, false) }
    static var ratingChips: Bool { flag(Key.ratingChips, true) }
    static var episodeRatings: Bool { flag(Key.episodeRatings, true) }
    static var moonbaseRows: Bool { flag(Key.moonbaseRows, true) }

    // MARK: Home rows

    static func isMoonbase(_ id: String) -> Bool { id.hasPrefix("buno:moonbase") }

    /// Hidden rows out, the rest in the saved order; rows never ordered keep
    /// their place after the ordered ones that came before them.
    static func arrangeHome(_ sections: [CatalogSection]) -> [CatalogSection] {
        let hidden = Set(list(Key.homeHidden))
        let showMoonbase = moonbaseRows
        let visible = sections.filter { !hidden.contains($0.id) && (showMoonbase || !isMoonbase($0.id)) }
        return arranged(visible, order: list(Key.homeOrder), id: \.id)
    }

    // MARK: Libraries

    static func arrangeLibraries(_ views: [LibraryView]) -> [LibraryView] {
        // remember them, so Settings can list libraries without a request.
        let known = views.map { "\($0.id)\t\($0.name)" }
        if known != list(Key.libraryKnown) { setList(Key.libraryKnown, known) }
        let hidden = Set(list(Key.libraryHidden))
        let visible = views.filter { !hidden.contains($0.id) }
        return arranged(visible.isEmpty ? views : visible, order: list(Key.libraryOrder), id: \.id)
    }

    static var knownLibraries: [(id: String, name: String)] {
        var out: [(id: String, name: String)] = []
        for line in list(Key.libraryKnown) {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            if parts.count == 2 { out.append((id: parts[0], name: parts[1])) }
        }
        return out
    }

    private static func arranged<T>(_ items: [T], order: [String], id: (T) -> String) -> [T] {
        guard !order.isEmpty else { return items }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        // unranked items sort right after the ranked item before them.
        var lastRank = -1
        let keyed = items.enumerated().map { index, item -> (Double, T) in
            if let r = rank[id(item)] {
                lastRank = r
                return (Double(r), item)
            }
            return (Double(lastRank) + 0.5 + Double(index) / 10_000, item)
        }
        return keyed.sorted { $0.0 < $1.0 }.map { $0.1 }
    }
}
