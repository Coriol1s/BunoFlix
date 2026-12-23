import Foundation

/// One channel or guide entry of Jellyfin's Live TV, as the Sports tab uses it.
public struct LiveListing: Sendable, Equatable {
    public var channelID: String
    public var channelName: String
    public var channelNumber: String?
    public var channelImage: ImageRef?
    /// The guide entry. Nil for a channel with nothing on.
    public var programID: String?
    public var name: String?
    public var detail: String?
    public var start: Date?
    public var end: Date?
    public var genres: [String]
    public var isSports: Bool
    public var image: ImageRef?

    public init(channelID: String, channelName: String, channelNumber: String? = nil, channelImage: ImageRef? = nil,
                programID: String? = nil, name: String? = nil, detail: String? = nil, start: Date? = nil, end: Date? = nil,
                genres: [String] = [], isSports: Bool = false, image: ImageRef? = nil) {
        self.channelID = channelID
        self.channelName = channelName
        self.channelNumber = channelNumber
        self.channelImage = channelImage
        self.programID = programID
        self.name = name
        self.detail = detail
        self.start = start
        self.end = end
        self.genres = genres
        self.isSports = isSports
        self.image = image
    }
}

/// A match, or a channel, to show and play.
public struct LiveMatch: Identifiable, Hashable, Sendable {
    public var id: String
    public var channelID: String
    public var channel: String
    public var title: String
    /// "3rd Test".
    public var detail: String?
    public var sport: String?
    public var isLive: Bool
    /// Nil when the guide only holds filler times.
    public var start: Date?
    public var end: Date?
    public var image: ImageRef?

    public init(id: String, channelID: String, channel: String, title: String, detail: String? = nil, sport: String? = nil,
                isLive: Bool, start: Date? = nil, end: Date? = nil, image: ImageRef? = nil) {
        self.id = id
        self.channelID = channelID
        self.channel = channel
        self.title = title
        self.detail = detail
        self.sport = sport
        self.isLive = isLive
        self.start = start
        self.end = end
        self.image = image
    }

    /// The line above the title in the player.
    public var line: String { [detail, sport].compactMap { $0 }.joined(separator: " · ") }

    /// How much of it has been played, when the times are real.
    public func progress(at now: Date) -> Double? {
        guard let start, let end, end > start, now >= start else { return nil }
        return min(1, now.timeIntervalSince(start) / end.timeIntervalSince(start))
    }
}

/// The Sports tab's lists.
public struct LiveSportsBoard: Sendable, Equatable {
    public var live: [LiveMatch] = []
    public var upcoming: [LiveMatch] = []
    /// Sports channels with nothing marked live.
    public var channels: [LiveMatch] = []

    public init() {}

    public var isEmpty: Bool { live.isEmpty && upcoming.isEmpty && channels.isEmpty }
    /// In alphabetical order.
    public var sports: [String] { Set((live + upcoming + channels).compactMap(\.sport)).sorted() }

    /// - Parameters:
    ///   - channels: every channel, with what is on now.
    ///   - programs: the guide's sports entries, now and later.
    ///   - everyChannel: also list channels that show no sign of sport.
    public static func build(channels: [LiveListing], programs: [LiveListing], now: Date, everyChannel: Bool = false) -> LiveSportsBoard {
        var board = LiveSportsBoard()
        // Some sources make one channel for each match and mark the ones that
        // are on with "[LIVE]". Then only that mark counts, because the guide
        // around it is filler: every channel shows the same few hours.
        let tags = channels.contains { isTagged($0.channelName) || isTagged($0.name ?? "") }
        let filler = fillerStarts(channels) .union(fillerStarts(programs))
        let sportsChannels = Set(programs.map(\.channelID))

        func match(_ item: LiveListing, id: String, live: Bool) -> LiveMatch {
            let channel = clean(item.channelName, number: item.channelNumber)
            let title = item.name.map { clean($0, number: nil) }.flatMap { $0.isEmpty ? nil : $0 } ?? channel
            let detail = item.detail.map { clean($0, number: nil) }.flatMap { $0.isEmpty || $0 == title ? nil : $0 }
            let real = item.start.map { !filler.contains($0) } ?? false
            return LiveMatch(id: id, channelID: item.channelID, channel: channel, title: title, detail: detail,
                             sport: sport(item), isLive: live, start: real ? item.start : nil, end: real ? item.end : nil,
                             image: item.image ?? item.channelImage)
        }

        var showing: Set<String> = []
        for item in channels {
            let tagged = isTagged(item.channelName) || isTagged(item.name ?? "")
            guard tagged || item.isSports || sportsChannels.contains(item.channelID) || sport(item) != nil
                    || looksLikeSport(item.channelName) || everyChannel else { continue }
            let airing = item.start.map { $0 <= now } ?? false && item.end.map { $0 > now } ?? false
            let live = tags ? tagged : (item.isSports && airing)
            let entry = match(item, id: item.channelID, live: live)
            showing.insert(item.channelID + "|" + entry.title.lowercased())
            if live { board.live.append(entry) } else { board.channels.append(entry) }
        }

        var seen: Set<String> = []
        for item in programs.sorted(by: { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }) {
            guard let start = item.start, start > now, !filler.contains(start) else { continue }
            let entry = match(item, id: item.programID ?? "\(item.channelID)-\(start.timeIntervalSince1970)", live: false)
            // the rest of a match that is already on, or the same one on a second channel.
            guard !showing.contains(item.channelID + "|" + entry.title.lowercased()) else { continue }
            guard seen.insert("\(entry.title.lowercased())|\(entry.detail ?? "")|\(start.timeIntervalSince1970)").inserted else { continue }
            board.upcoming.append(entry)
        }
        return board
    }

    // MARK: Reading the names

    static func isTagged(_ name: String) -> Bool {
        name.range(of: #"^\s*(\d+\s+)?(\[\s*live\s*\]|\(\s*live\s*\)|live\s*[:|])"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// "900 [LIVE] India Vs Sri Lanka" → "India vs Sri Lanka".
    static func clean(_ name: String, number: String?) -> String {
        var text = name.trimmingCharacters(in: .whitespaces)
        if let number, text.hasPrefix(number + " ") { text = String(text.dropFirst(number.count + 1)) }
        text = text.replacingOccurrences(of: #"^\s*(\d+\s+(?=[\[(]))?(\[\s*live\s*\]|\(\s*live\s*\)|live\s*[:|])\s*[-:|]?\s*"#,
                                         with: "", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"\s+v(s)?\.?\s+"#, with: " vs ", options: [.regularExpression, .caseInsensitive])
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// Starting times that three or more channels share to the second.
    static func fillerStarts(_ items: [LiveListing]) -> Set<Date> {
        var channels: [Date: Set<String>] = [:]
        for item in items { if let start = item.start { channels[start, default: []].insert(item.channelID) } }
        return Set(channels.filter { $0.value.count >= 3 }.keys)
    }

    private static let sports: [(name: String, words: String)] = [
        ("Cricket", #"cricket|t20i?|odi|(1st|2nd|3rd|4th|5th|only) test|ipl|bbl|wpl|psl|ilt20"#),
        ("Football", #"football|soccer|premier league|la liga|bundesliga|serie a|ligue 1|champions league|isl"#),
        ("Tennis", #"tennis|atp|wta|grand slam"#),
        ("Kabaddi", #"kabaddi|pkl"#),
        ("Hockey", #"hockey|nhl"#),
        ("Basketball", #"basketball|nba|wnba"#),
        ("Motorsport", #"motorsports?|formula (1|one|2|3|e)|f1|motogp|nascar"#),
        ("Badminton", #"badminton|bwf"#),
        ("Fighting", #"boxing|ufc|mma|wrestling|wwe"#),
        ("Golf", #"golf|pga"#),
        ("Rugby", #"rugby"#),
        ("Baseball", #"baseball|mlb"#),
        ("Volleyball", #"volleyball"#),
        ("Table tennis", #"table tennis"#),
    ]

    static func sport(_ item: LiveListing) -> String? {
        for text in [item.genres.joined(separator: " | "), item.detail ?? "", item.name ?? "", item.channelName] where !text.isEmpty {
            if text.range(of: #"\btable tennis\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return "Table tennis" }
            for sport in sports where text.range(of: "\\b(\(sport.words))\\b", options: [.regularExpression, .caseInsensitive]) != nil {
                return sport.name
            }
        }
        return nil
    }

    /// The sport a group's name is about, "IPL 2026" included.
    public static func sport(named name: String) -> String? {
        sport(LiveListing(channelID: "", channelName: name))
    }

    static func looksLikeSport(_ name: String) -> Bool {
        name.range(of: #"\b(sports?|espn|eurosport|willow|fancode)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
