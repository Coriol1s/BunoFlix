import Foundation
import JellyfinAPI
@testable import NavigatorKit
import Testing

struct DownloadPresentationTests {
    @Test func addonNamesBecomeOneCleanLine() {
        // An AIOStreams-style name: line breaks, emoji and a provider tag.
        let summary = MediaVersionSummary(
            title: "HD\n· 204 MB\n🔊 AAC 2.0\n🏷️ [TB] Meteor",
            technical: "720p HEVC AAC 2.0"
        )
        #expect(summary.resolution == "720p")
        #expect(summary.parts() == ["720p", "HEVC", "AAC"])
        #expect(summary.parts(badgeLimit: 0) == ["720p"])
        #expect(!summary.parts(badgeLimit: 9).joined().contains("Meteor"))
    }

    @Test func remuxKeepsItsSourceAndRange() {
        let summary = MediaVersionSummary(title: "4K DV / HDR\nBluRay Remux 69 GB\nTrueHD Atmos", technical: nil)
        #expect(summary.parts() == ["2160p", "Remux", "Dolby Vision", "Dolby Atmos"])
    }

    @Test func cachedSummaryMatchesParsedSummary() {
        let title = "1080p WEB-DL\nAAC 2.0"
        #expect(MediaVersionSummary.cached(title: title, technical: nil) == MediaVersionSummary(title: title, technical: nil))
        #expect(MediaVersionSummary.cached(title: title, technical: nil) == MediaVersionSummary(title: title, technical: nil))
    }

    @Test func episodesSaveTheirStillAndTheShowsArtwork() {
        let seriesPoster = ImageRef(itemID: "series", kind: .primary, tag: "series-tag")
        let seriesBackdrop = ImageRef(itemID: "series", kind: .backdrop, tag: "backdrop-tag")
        let seriesLogo = ImageRef(itemID: "series", kind: .logo, tag: "logo-tag")
        let episode = MediaItem(id: "episode", kind: .episode, name: "Pilot",
                                backdrop: seriesBackdrop, poster: seriesPoster, logo: seriesLogo)
        let withStill = BaseItemDto(id: "episode", imageTags: ["Primary": "still-tag"], type: .episode)
        let artwork = JellyfinService.downloadArtwork(for: episode, detail: withStill)
        #expect(artwork[.still] == ImageRef(itemID: "episode", kind: .primary, tag: "still-tag"))
        #expect(artwork[.poster] == seriesPoster)
        #expect(artwork[.backdrop] == seriesBackdrop)
        #expect(artwork[.logo] == seriesLogo)

        let withoutStill = BaseItemDto(id: "episode", type: .episode)
        #expect(JellyfinService.downloadArtwork(for: episode, detail: withoutStill)[.still] == nil)

        let moviePoster = ImageRef(itemID: "movie", kind: .primary, tag: "poster-tag")
        let movie = MediaItem(id: "movie", kind: .movie, name: "Film", poster: moviePoster)
        let movieDetail = BaseItemDto(id: "movie", imageTags: ["Primary": "other-tag"], type: .movie)
        let movieArtwork = JellyfinService.downloadArtwork(for: movie, detail: movieDetail)
        #expect(movieArtwork[.poster] == moviePoster)
        #expect(movieArtwork[.still] == nil)
    }

    @Test func olderManifestsWithoutArtworkStillDecode() throws {
        let plan = JellyfinDownloadPlan(
            account: DownloadAccount(server: URL(string: "https://jellyfin.example.test")!, userID: "user"),
            item: MediaItem(id: "item", kind: .movie, name: "Movie"), mediaSourceID: "source",
            container: "mkv", technicalLine: nil, expectedBytes: 10, durationSeconds: nil,
            streams: [], chapters: [], request: URLRequest(url: URL(string: "https://jellyfin.example.test/Items/source/Download")!)
        )
        let record = DownloadRecord(plan: plan)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        json.removeValue(forKey: "artwork")
        let decoded = try JSONDecoder().decode(DownloadRecord.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.artwork == nil)
        #expect(decoded.id == record.id)
    }

    @Test func aPlanCarriesTheSlimArtworkTitleAndOlderManifestsWithoutItStillDecode() throws {
        var full = CatalogTitle(id: "tt1", kind: .movie, name: "Film")
        full.tmdbID = 7
        full.poster = URL(string: "https://img.test/p.jpg")
        full.textlessPoster = URL(string: "https://img.test/tp.jpg")
        full.textlessBackdrop = URL(string: "https://img.test/tb.jpg")
        full.logo = URL(string: "https://img.test/l.png")
        full.backdrop = URL(string: "https://img.test/b.jpg")
        full.overview = "Long text"
        full.year = 2020
        full.genres = ["Drama"]
        full.castNames = ["A"]
        let plan = JellyfinDownloadPlan(
            account: DownloadAccount(server: URL(string: "https://jellyfin.example.test")!, userID: "user"),
            item: MediaItem(id: "item", kind: .movie, name: "Movie"), mediaSourceID: "source",
            container: "mkv", technicalLine: nil, expectedBytes: 10, durationSeconds: nil,
            streams: [], chapters: [], request: URLRequest(url: URL(string: "https://jellyfin.example.test/Items/source/Download")!),
            artworkTitle: full
        )
        let slim = try #require(plan.artworkTitle)
        #expect(slim.textlessPoster == full.textlessPoster)
        #expect(slim.logo == full.logo)
        #expect(slim.genres == ["Drama"])
        #expect(slim.overview == nil)
        #expect(slim.backdrop == nil)
        #expect(slim.castNames == nil)

        let record = DownloadRecord(plan: plan)
        let encoded = try JSONEncoder().encode(record)
        #expect(try JSONDecoder().decode(DownloadRecord.self, from: encoded).artworkTitle == slim)

        var json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json.removeValue(forKey: "artworkTitle")
        let old = try JSONDecoder().decode(DownloadRecord.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.artworkTitle == nil)
    }

    @MainActor
    @Test func previewSamplesReplaceTheLibraryInMemory() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = DownloadManager(directory: directory, configuration: .ephemeral)
        let poster = URL(string: "https://images.example.test/poster.jpg")!
        manager.showPreview([
            DownloadPreviewSample(item: MediaItem(id: "ready", kind: .movie, name: "Ready"), expectedBytes: 100,
                                  artwork: [.poster: poster]),
            DownloadPreviewSample(item: MediaItem(id: "moving", kind: .movie, name: "Moving"), state: .transferring,
                                  expectedBytes: 100, received: 0.5, bytesPerSecond: 50),
            DownloadPreviewSample(item: MediaItem(id: "next", kind: .movie, name: "Next"), state: .queued,
                                  expectedBytes: 100, received: 0),
        ])
        #expect(manager.isPreviewing)
        #expect(manager.records.count == 3)
        let ready = try #require(manager.records.first { $0.item.id == "ready" })
        #expect(manager.artworkURL(for: ready.id) == poster)
        #expect(manager.localURL(for: ready.id) == nil)

        // The transfer finishes, then the queued sample starts.
        manager.advancePreview(by: 1)
        #expect(manager.records.first { $0.item.id == "moving" }?.state == .ready)
        #expect(manager.records.first { $0.item.id == "next" }?.state == .transferring)

        manager.remove(ready.id)
        #expect(manager.records.count == 2)
        // Nothing reaches the manifest.
        #expect(DownloadManager(directory: directory, configuration: .ephemeral).records.isEmpty)
    }

    @Test func downloadedEpisodesBecomeEpisodeCards() throws {
        let plan = JellyfinDownloadPlan(
            account: DownloadAccount(server: URL(string: "https://jellyfin.example.test")!, userID: "user"),
            item: MediaItem(id: "episode", kind: .episode, name: "Pilot", seriesID: "show", seasonNumber: 2, episodeNumber: 3),
            mediaSourceID: "source", container: "mkv", technicalLine: nil, expectedBytes: 10, durationSeconds: 600,
            streams: [], chapters: [], request: URLRequest(url: URL(string: "https://jellyfin.example.test/Items/source/Download")!)
        )
        var record = DownloadRecord(plan: plan)
        record.positionSeconds = 150
        let transferring = try #require(SeriesEpisode(download: record))
        #expect(transferring.coordinates == EpisodeCoordinates(season: 2, episode: 3))
        #expect(!transferring.isPlayable)
        #expect(transferring.userData.progress == 0.25)
        #expect(transferring.timeLeft?.label == "8m left")

        record.state = .ready
        record.isPlayed = true
        let watched = try #require(SeriesEpisode(download: record))
        #expect(watched.isPlayable)
        #expect(watched.timeLeft == nil)

        let movie = JellyfinDownloadPlan(
            account: plan.account, item: MediaItem(id: "movie", kind: .movie, name: "Film"), mediaSourceID: "source",
            container: nil, technicalLine: nil, expectedBytes: nil, durationSeconds: nil, streams: [], chapters: [],
            request: plan.request
        )
        #expect(SeriesEpisode(download: DownloadRecord(plan: movie)) == nil)
    }
}
