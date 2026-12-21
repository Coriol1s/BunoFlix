#if DEBUG && os(iOS)
import Foundation
import NavigatorKit

/// Sample downloads for reviewing the Downloads design without a server.
/// Launch a Debug build with `-NavigatorDemoDownloads`. The samples live in
/// memory only and use public Cinemeta artwork. Transfers move on their own.
enum DownloadDemo {
    static var isEnabled: Bool {
        ProcessInfo.processInfo.arguments.contains("-NavigatorDemoDownloads")
    }

    private static let gigabyte: Int64 = 1_000_000_000

    static var samples: [DownloadPreviewSample] {
        [
            movie("tt15398776", "Oppenheimer", year: 2023, genres: ["Drama", "History"], minutes: 180,
                  bytes: 21 * gigabyte, watched: 0.64, version: "2160p HEVC Dolby Vision Atmos",
                  overview: "The physicist who led the Manhattan Project faces what his work has made."),
            episode("tt2297757", "Nathan for You", genres: ["Comedy"], season: 1, number: 1, name: "Yogurt Shop/Pizzeria",
                    overview: "Nathan tries a bold menu idea to bring customers back to a frozen yogurt shop.", minutes: 22, bytes: 410_000_000, isPlayed: true),
            episode("tt2297757", "Nathan for You", genres: ["Comedy"], season: 1, number: 2, name: "Santa/Petting Zoo",
                    overview: "A mall Santa and a petting zoo each get an unusual plan to stand out.", minutes: 22, bytes: 395_000_000, watched: 0.3),
            movie("tt16311594", "F1", year: 2025, genres: ["Action", "Drama"], minutes: 155,
                  bytes: 14 * gigabyte, version: "2160p HEVC HDR10 Atmos",
                  overview: "A veteran driver comes back to Formula 1 to race beside a young teammate."),
            episode("tt11280740", "Severance", genres: ["Thriller", "Drama"], season: 2, number: 1, name: "Hello, Ms. Cobel",
                    overview: "Mark returns to the severed floor and finds that much has changed.", minutes: 56, bytes: 2_400_000_000, isPlayed: true),
            episode("tt11280740", "Severance", genres: ["Thriller", "Drama"], season: 2, number: 2, name: "Goodbye, Mrs. Selvig",
                    overview: "The team starts a new project while questions about the reintegration grow.", minutes: 49, bytes: 2_100_000_000, watched: 0.42),
            episode("tt14452776", "The Bear", genres: ["Comedy", "Drama"], season: 3, number: 1, name: "Tomorrow",
                    overview: "Carmy looks back at the kitchens that shaped him as the restaurant opens.", minutes: 37, bytes: 1_300_000_000, state: .paused, received: 0.48),
            episode("tt11280740", "Severance", genres: ["Thriller", "Drama"], season: 2, number: 3, name: "Who Is Alive?",
                    overview: "An off-site exercise tests the team in ways nobody expected.", minutes: 52, bytes: 2_300_000_000, state: .transferring, received: 0.35,
                    watched: 0.3),
            movie("tt15239678", "Dune: Part Two", year: 2024, genres: ["Science Fiction", "Adventure"], minutes: 166,
                  bytes: 18 * gigabyte, state: .transferring, received: 0.62, version: "2160p HEVC Dolby Vision Atmos",
                  overview: "Paul Atreides joins the Fremen and moves against the house that destroyed his family."),
        ]
    }

    private static func artwork(_ imdb: String) -> [DownloadArtwork: URL] {
        var artwork: [DownloadArtwork: URL] = [:]
        for (kind, path) in [(DownloadArtwork.poster, "poster"), (.backdrop, "background"), (.logo, "logo")] {
            artwork[kind] = URL(string: "https://images.metahub.space/\(path)/medium/\(imdb)/img")
        }
        return artwork
    }

    private static func movie(_ imdb: String, _ name: String, year: Int, genres: [String], minutes: Int, bytes: Int64,
                              state: DownloadState = .ready, received: Double = 1, watched: Double = 0,
                              version: String, overview: String) -> DownloadPreviewSample {
        DownloadPreviewSample(
            item: MediaItem(id: "demo-\(imdb)", kind: .movie, name: name, overview: overview, year: year,
                            runtimeMinutes: minutes, genres: genres),
            state: state, expectedBytes: bytes, received: received, bytesPerSecond: Double(bytes) / 90,
            durationSeconds: Double(minutes * 60), watched: watched, technicalLine: version, artwork: artwork(imdb)
        )
    }

    private static func episode(_ imdb: String, _ show: String, genres: [String], season: Int, number: Int, name: String,
                                overview: String, minutes: Int, bytes: Int64, state: DownloadState = .ready, received: Double = 1,
                                watched: Double = 0, isPlayed: Bool = false) -> DownloadPreviewSample {
        var artwork = artwork(imdb)
        artwork[.still] = URL(string: "https://episodes.metahub.space/\(imdb)/\(season)/\(number)/w780.jpg")
        return DownloadPreviewSample(
            item: MediaItem(id: "demo-\(imdb)-\(season)-\(number)", kind: .episode, name: name, overview: overview, runtimeMinutes: minutes,
                            genres: genres, seriesID: "demo-\(imdb)", seriesName: show, seasonNumber: season,
                            episodeNumber: number),
            state: state, expectedBytes: bytes, received: received, bytesPerSecond: Double(bytes) / 90,
            durationSeconds: Double(minutes * 60), watched: watched, isPlayed: isPlayed,
            technicalLine: "1080p H.264 AAC", artwork: artwork
        )
    }
}
#endif
