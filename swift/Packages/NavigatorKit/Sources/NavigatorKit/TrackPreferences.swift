import Foundation

public enum SubtitleMode: String, CaseIterable, Codable, Sendable {
    case `default` = "Default"
    case always = "Always"
    case onlyForced = "OnlyForced"
    case none = "None"
    case smart = "Smart"

    public var title: String {
        self == .onlyForced ? "Only forced" : rawValue
    }
}

/// The same preferences Jellyfin keeps on the user configuration.
public struct TrackPreferences: Codable, Equatable, Sendable {
    public var audioLanguage: String?
    public var playDefaultAudio: Bool
    public var subtitleLanguage: String?
    public var subtitleMode: SubtitleMode
    public var rememberAudio: Bool
    public var rememberSubtitles: Bool

    public init(audioLanguage: String? = nil, playDefaultAudio: Bool = true,
                subtitleLanguage: String? = nil, subtitleMode: SubtitleMode = .default,
                rememberAudio: Bool = true, rememberSubtitles: Bool = true) {
        self.audioLanguage = audioLanguage
        self.playDefaultAudio = playDefaultAudio
        self.subtitleLanguage = subtitleLanguage
        self.subtitleMode = subtitleMode
        self.rememberAudio = rememberAudio
        self.rememberSubtitles = rememberSubtitles
    }
}

public enum TrackLanguage {
    /// matching ignores region and script; containers frequently omit them.
    public static func normalize(_ language: String?) -> String? {
        guard let raw = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let base = raw.split(whereSeparator: { $0 == "-" || $0 == "_" }).first,
              (2...3).contains(base.count), base.allSatisfy(\.isLetter),
              !["und", "mul", "zxx"].contains(base) else { return nil }
        let aliases = ["pob": "pt", "pb": "pt", "scc": "sr", "scr": "hr"]
        let canonical = Locale.canonicalLanguageIdentifier(from: aliases[String(base)] ?? String(base))
        return canonical.split(separator: "-").first.map(String.init)?.lowercased()
    }

    public static func matches(_ a: String?, _ b: String?) -> Bool {
        guard let a = normalize(a), let b = normalize(b) else { return false }
        return a == b
    }

    /// Jellyfin accepts ISO 639-2 language codes in its user configuration.
    public static func serverCode(_ language: String?) -> String? {
        guard let language = normalize(language) else { return nil }
        return Locale.Language(identifier: language).languageCode?.identifier(.alpha3) ?? language
    }

    public static let commonLanguages = [
        "ar", "bn", "zh", "cs", "da", "nl", "en", "fi", "fr", "de", "el", "he",
        "hi", "hu", "id", "it", "ja", "ko", "ms", "nb", "fa", "pl", "pt", "ro",
        "ru", "es", "sv", "ta", "te", "th", "tr", "uk", "vi",
    ]

    public static func nativeName(_ code: String) -> String {
        Locale(identifier: code).localizedString(forLanguageCode: code)?.capitalized(with: Locale(identifier: code)) ?? code
    }
}

/// One choice in the player, independent of either engine's id numbering.
public struct TrackOption: Equatable, Sendable {
    public var id: Int
    public var language: String?
    public var codec: String?
    public var title: String?
    public var isDefault: Bool
    public var isForced: Bool
    public var isExternal: Bool
    /// Only set when the adapter knows the index (e.g. a supplied sidecar).
    public var serverIndex: Int?

    public init(id: Int, language: String? = nil, codec: String? = nil, title: String? = nil,
                isDefault: Bool = false, isForced: Bool = false, isExternal: Bool = false,
                serverIndex: Int? = nil) {
        self.id = id
        self.language = language
        self.codec = codec
        self.title = title
        self.isDefault = isDefault
        self.isForced = isForced
        self.isExternal = isExternal
        self.serverIndex = serverIndex
    }
}

public struct ServerTrackDefaults: Equatable, Sendable {
    public var audioIndex: Int?
    /// nil or -1 means the server selected no subtitles.
    public var subtitleIndex: Int?

    public init(audioIndex: Int?, subtitleIndex: Int?) {
        self.audioIndex = audioIndex
        self.subtitleIndex = subtitleIndex
    }
}

/// A series choice follows language, not an episode's stream index.
public enum RememberedTrackChoice: Codable, Equatable, Sendable {
    case off
    case language(String, forced: Bool)

    public init?(track: TrackOption) {
        guard let language = TrackLanguage.normalize(track.language) else { return nil }
        self = .language(language, forced: track.isForced)
    }
}

public struct RememberedTracks: Codable, Equatable, Sendable {
    public var audio: RememberedTrackChoice?
    public var subtitle: RememberedTrackChoice?

    public init(audio: RememberedTrackChoice? = nil, subtitle: RememberedTrackChoice? = nil) {
        self.audio = audio
        self.subtitle = subtitle
    }
}

public enum TrackSelection {
    /// Map within one kind, never across embedded and external tracks. Aether's
    /// file ids can differ from Jellyfin's indices (e.g. sidecar audio first),
    /// and AVPlayer's ids are ordinal. Metadata wins over position.
    public static func map(_ options: [TrackOption], to streams: [PlaybackStream],
                           transcodedIndex: Int? = nil) -> [TrackOption] {
        var result = options.map { option in
            var unmapped = option
            unmapped.serverIndex = nil
            return unmapped
        }
        var used: Set<Int> = []
        let embedded = streams.filter { !$0.isExternal }.sorted { $0.index < $1.index }
        let localPositions = options.indices.filter { !options[$0].isExternal }

        func assign(_ position: Int, _ stream: PlaybackStream) {
            used.insert(stream.index)
            result[position].serverIndex = stream.index
            if TrackLanguage.normalize(result[position].language) == nil {
                result[position].language = stream.language
            }
            result[position].isDefault = stream.isDefault || result[position].isDefault
            result[position].isForced = stream.isForced || result[position].isForced
        }

        // sidecars are registered by the adapters with their exact server ids.
        for position in options.indices where options[position].isExternal {
            if let stream = streams.first(where: { $0.isExternal && $0.index == options[position].serverIndex }),
               !used.contains(stream.index) {
                assign(position, stream)
            }
        }

        // a single HLS rendition is usually the server's requested audio or
        // subtitle; its codec and ordinal are properties of the transcode.
        if localPositions.count == 1, let position = localPositions.first, let transcodedIndex,
           let stream = streams.first(where: { $0.index == transcodedIndex }),
           !used.contains(stream.index),
           TrackLanguage.normalize(options[position].language) == nil ||
                TrackLanguage.normalize(stream.language) == nil ||
                TrackLanguage.matches(stream.language, options[position].language) {
            assign(position, stream)
            return result
        }

        struct Pair {
            let position: Int
            let stream: PlaybackStream
            let score: Int
        }
        var pairs: [Pair] = []
        for (ordinal, position) in localPositions.enumerated() {
            let option = options[position]
            for (streamOrdinal, stream) in embedded.enumerated() {
                let languageMatches = TrackLanguage.matches(option.language, stream.language)
                let bothKnown = TrackLanguage.normalize(option.language) != nil && TrackLanguage.normalize(stream.language) != nil
                guard !bothKnown || languageMatches else { continue }
                let titleMatches = option.title.map { !$0.isEmpty && $0.caseInsensitiveCompare(stream.title ?? "") == .orderedSame } == true
                let codecMatches = codec(option.codec) != nil && codec(option.codec) == codec(stream.codec)
                // when only some tracks are exposed, an ordinal alone is not
                // enough evidence to report an index from the original file.
                guard localPositions.count == embedded.count || languageMatches || titleMatches || codecMatches || embedded.count == 1 else { continue }
                let score = (languageMatches ? 1000 : 0) + (titleMatches ? 100 : 0) + (codecMatches ? 50 : 0)
                    + (option.isForced == stream.isForced ? 12 : 0) + (option.isDefault == stream.isDefault ? 8 : 0)
                    + (ordinal == streamOrdinal ? 4 : 0) + (option.id == stream.index ? 1 : 0)
                pairs.append(Pair(position: position, stream: stream, score: score))
            }
        }
        var assigned: Set<Int> = []
        for pair in pairs.sorted(by: {
            if $0.score != $1.score { return $0.score > $1.score }
            return ($0.position, $0.stream.index) < ($1.position, $1.stream.index)
        }) where !assigned.contains(pair.position) && !used.contains(pair.stream.index) {
            assign(pair.position, pair.stream)
            assigned.insert(pair.position)
        }
        return result
    }

    private static func codec(_ value: String?) -> String? {
        guard let value = value?.lowercased(), !value.isEmpty else { return nil }
        return switch value {
        case "srt": "subrip"
        case "e-ac-3", "ec-3": "eac3"
        case "ac-3": "ac3"
        case "pgs", "pgssub": "hdmv_pgs_subtitle"
        case "tx3g": "mov_text"
        case "vtt": "webvtt"
        default: value
        }
    }

    public static func audio(in tracks: [TrackOption], preferences: TrackPreferences,
                             server: ServerTrackDefaults?, remembered: RememberedTrackChoice?) -> TrackOption? {
        if preferences.rememberAudio, let pick = recalled(remembered, in: tracks) { return pick }
        let preferred = tracks.filter { TrackLanguage.matches($0.language, preferences.audioLanguage) }
        if let index = server?.audioIndex, let pick = tracks.first(where: { $0.serverIndex == index }) {
            // Jellyfin picks its default from the account's languages, so it
            // normally agrees. Servers that only echo the file's own default
            // (AIOMetadata, add-on releases) can name a dub instead; the
            // account's language wins when the file has it.
            let overruled = !preferences.playDefaultAudio
                && TrackLanguage.normalize(preferences.audioLanguage) != nil
                && !TrackLanguage.matches(pick.language, preferences.audioLanguage)
                && !preferred.isEmpty
            if !overruled { return pick }
        }
        if preferences.playDefaultAudio, let pick = tracks.first(where: \.isDefault) { return pick }
        return preferred.first(where: \.isDefault) ?? preferred.first ?? tracks.first(where: \.isDefault) ?? tracks.first
    }

    public static func subtitle(in tracks: [TrackOption], audio: TrackOption?, preferences: TrackPreferences,
                                server: ServerTrackDefaults?, remembered: RememberedTrackChoice?) -> TrackOption? {
        let mode = preferences.subtitleMode
        guard mode != .none else { return nil }
        let available = mode == .onlyForced ? tracks.filter(\.isForced) : tracks
        if preferences.rememberSubtitles {
            if remembered == .off { return nil }
            if let pick = recalled(remembered, in: available) { return pick }
        }
        let pref = TrackLanguage.normalize(preferences.subtitleLanguage)
        // smart depends on the audio actually chosen, not the server's
        // original pick (which may differ after a remembered series choice).
        if mode == .smart, pref == nil || TrackLanguage.matches(audio?.language, pref) { return nil }
        if let server, audio?.serverIndex == server.audioIndex,
           audio == nil || audio?.serverIndex != nil {
            if let index = server.subtitleIndex, index >= 0 {
                // smart and always name a language, so a server pick in
                // another one (the file's own flag) does not count
                if let pick = available.first(where: { $0.serverIndex == index }),
                   (mode != .smart && mode != .always) || pref == nil || TrackLanguage.matches(pick.language, pref) { return pick }
            } else if mode != .always || server.subtitleIndex != nil {
                // -1 is an explicit off (Jellyfin's remembered choice).
                // no index at all, under "always", is a server that did not
                // apply the account's languages, so the languages decide
                return nil
            }
        }

        func matchesPreference(_ track: TrackOption) -> Bool {
            pref == nil || TrackLanguage.matches(track.language, pref)
        }
        let forced = available.filter { $0.isForced && (matchesPreference($0) || TrackLanguage.normalize($0.language) == nil) }
        let preferredForced = forced.filter(matchesPreference)
        let bestForced = preferredForced.first(where: \.isDefault) ?? preferredForced.first ?? forced.first
        let full = available.filter { !$0.isForced && matchesPreference($0) }
        let bestFull = full.first(where: \.isDefault) ?? full.first
        switch mode {
        case .none: return nil
        case .onlyForced: return bestForced
        case .always: return bestFull ?? bestForced
        case .smart: return bestFull ?? preferredForced.first
        case .default:
            let flagged = available.filter { $0.isDefault || $0.isForced || $0.isExternal }
            return flagged.first { $0.isExternal && matchesPreference($0) }
                ?? flagged.first { $0.isDefault && matchesPreference($0) }
                ?? flagged.first(where: \.isDefault) ?? flagged.first(where: \.isExternal) ?? bestForced
        }
    }

    private static func recalled(_ choice: RememberedTrackChoice?, in tracks: [TrackOption]) -> TrackOption? {
        guard case .language(let language, let forced) = choice else { return nil }
        let matching = tracks.filter { TrackLanguage.matches($0.language, language) }
        let sameKind = matching.filter { $0.isForced == forced }
        return sameKind.first(where: \.isDefault) ?? sameKind.first ?? matching.first(where: \.isDefault) ?? matching.first
    }
}

/// Last known server preferences and manual series choices, scoped to the
/// server's user (not a changing token). Downloaded playback never needs HTTP.
/// Jellyfin remembers stream indices per item, not languages across episodes.
@MainActor
public struct TrackPreferenceStore {
    private let defaults: UserDefaults
    private let key: String

    private struct State: Codable {
        var preferences = TrackPreferences()
        var series: [String: RememberedTracks] = [:]
    }

    public init(session: StoredSession, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let account = session.server.absoluteString + "\n" + session.userID
        key = "navigator.playback.tracks." + Data(account.utf8).base64EncodedString()
    }

    private var state: State {
        get { defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State() }
        nonmutating set { defaults.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    public var preferences: TrackPreferences { state.preferences }

    public func cache(_ preferences: TrackPreferences) {
        var next = state
        next.preferences = preferences
        for id in Array(next.series.keys) {
            if !preferences.rememberAudio { next.series[id]?.audio = nil }
            if !preferences.rememberSubtitles { next.series[id]?.subtitle = nil }
            if next.series[id] == RememberedTracks() { next.series.removeValue(forKey: id) }
        }
        state = next
    }

    public func remembered(seriesID: String?) -> RememberedTracks {
        seriesID.flatMap { state.series[$0] } ?? RememberedTracks()
    }

    public func remember(_ choice: RememberedTrackChoice?, kind: PlaybackStream.Kind, seriesID: String?) {
        guard let seriesID else { return }
        var next = state
        var tracks = next.series[seriesID] ?? RememberedTracks()
        switch kind {
        case .audio where next.preferences.rememberAudio: tracks.audio = choice
        case .subtitle where next.preferences.rememberSubtitles: tracks.subtitle = choice
        default: return
        }
        next.series[seriesID] = tracks
        state = next
    }
}
