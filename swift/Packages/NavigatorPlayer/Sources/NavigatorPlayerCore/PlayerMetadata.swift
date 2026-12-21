import Foundation

/// What the chrome and the loading screen say about the title.
public struct PlayerMetadata: Equatable, Sendable {
    /// The show or movie name.
    public var title: String
    /// `S1 E2 · Episode title` for an episode.
    public var subtitle: String?
    public var releaseYear: Int?
    public var artwork: URL?
    public var fallbackArtwork: URL?
    public var logo: URL?

    public init(title: String, subtitle: String? = nil, releaseYear: Int? = nil, artwork: URL? = nil, fallbackArtwork: URL? = nil, logo: URL? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.releaseYear = releaseYear
        self.artwork = artwork
        self.fallbackArtwork = fallbackArtwork
        self.logo = logo
    }

    /// The mobile `buildPlayerMetadata`: an episode names its show as the
    /// title and puts the code and episode name on the line above.
    public init(title: String?, episodeTitle: String? = nil, episodeCode: String? = nil, releaseYear: Int? = nil, artwork: URL? = nil, fallbackArtwork: URL? = nil, logo: URL? = nil) {
        let show = title?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "Playback"
        let episode = episodeTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        if let code = episodeCode?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty {
            let name = episode.flatMap { $0 == show ? nil : $0 }
            self.init(title: show, subtitle: [code, name].compactMap { $0 }.joined(separator: " · "), artwork: artwork, fallbackArtwork: fallbackArtwork, logo: logo)
        } else {
            self.init(title: show, releaseYear: releaseYear, artwork: artwork, fallbackArtwork: fallbackArtwork, logo: logo)
        }
    }

    /// The 14-point line above the title: the episode line, or the year.
    public var metadataLine: String? {
        if let subtitle = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty { return subtitle }
        if let releaseYear, releaseYear > 0 { return String(releaseYear) }
        return nil
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
