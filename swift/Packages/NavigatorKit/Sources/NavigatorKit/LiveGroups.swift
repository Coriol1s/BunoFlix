import Foundation

/// A channel group as its source has it: Dispatcharr, or a plugin that reads
/// the playlist for Jellyfin, which itself forgets the groups.
public struct LiveGroupSource: Sendable, Equatable {
    public struct Channel: Sendable, Equatable {
        /// Jellyfin's ID, when the source knows it.
        public var id: String?
        public var number: String?
        public var name: String

        public init(id: String? = nil, number: String? = nil, name: String = "") {
            self.id = id
            self.number = number
            self.name = name
        }
    }

    public var name: String
    public var channels: [Channel]

    public init(name: String, channels: [Channel]) {
        self.name = name
        self.channels = channels
    }
}

/// A channel group to show, with the channels Jellyfin can play.
public struct LiveGroup: Identifiable, Sendable, Equatable {
    /// The page with every channel on it.
    public static let everyID = "*"

    public var id: String
    public var name: String
    public var channels: [LiveMatch]

    public init(id: String, name: String, channels: [LiveMatch]) {
        self.id = id
        self.name = name
        self.channels = channels
    }

    /// Sorts Jellyfin's channels into the groups, in the groups' order. A
    /// channel no group claims goes to "Other"; a group with none is left out.
    public static func build(channels: [LiveMatch], listings: [LiveListing], sources: [LiveGroupSource]) -> [LiveGroup] {
        guard !sources.isEmpty else { return [] }
        var byID: [String: Int] = [:], byBoth: [String: Int] = [:], byName: [String: Int] = [:], byNumber: [String: Int] = [:]
        for (index, source) in sources.enumerated() {
            for channel in source.channels {
                if let id = channel.id { byID[id] = byID[id] ?? index }
                let name = plain(channel.name), number = plain(number: channel.number)
                if !name.isEmpty { byName[name] = byName[name] ?? index }
                if let number {
                    byNumber[number] = byNumber[number] ?? index
                    if !name.isEmpty { byBoth[number + "|" + name] = byBoth[number + "|" + name] ?? index }
                }
            }
        }

        let listed = Dictionary(listings.map { ($0.channelID, $0) }, uniquingKeysWith: { first, _ in first })
        var sorted: [Int: [LiveMatch]] = [:]
        var rest: [LiveMatch] = []
        for match in channels {
            let listing = listed[match.channelID]
            let number = plain(number: listing?.channelNumber)
            let name = plain(listing?.channelName ?? match.channel, number: listing?.channelNumber)
            // the name goes before the number alone: numbers are handed to other channels over time.
            let found = byID[match.channelID] ?? number.flatMap { byBoth[$0 + "|" + name] } ?? byName[name] ?? number.flatMap { byNumber[$0] }
            if let found { sorted[found, default: []].append(match) } else { rest.append(match) }
        }

        var groups = sources.enumerated().compactMap { index, source in
            sorted[index].map { LiveGroup(id: source.name, name: source.name, channels: $0) }
        }
        // nothing matched: the source is about other channels.
        guard !groups.isEmpty else { return [] }
        if !rest.isEmpty { groups.append(LiveGroup(id: "*other", name: "Other channels", channels: rest)) }
        return groups
    }

    /// "900 [LIVE] India Vs Sri Lanka" and "India vs Sri Lanka" are the same channel.
    static func plain(_ name: String, number: String? = nil) -> String {
        LiveSportsBoard.clean(name, number: number).lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// "900.0" and "900" are the same number.
    static func plain(number: String?) -> String? {
        guard let text = number?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        guard let value = Double(text) else { return text }
        return value == value.rounded() && abs(value) < 1e12 ? String(Int(value)) : String(value)
    }
}

/// Everything the Sports tab shows.
public struct LivePage: Sendable, Equatable {
    public var board = LiveSportsBoard()
    /// Empty without a source for them.
    public var groups: [LiveGroup] = []
    public var every: [LiveMatch] = []

    public init() {}
}
