import Foundation
@testable import NavigatorKit
import Testing

struct ServerAddressTests {
    @Test func bareHostTriesHTTPSThenHTTPThenDefaultPort() {
        #expect(ServerAddress.candidates(for: " jellyfin.local/ ").map(\.absoluteString) == [
            "https://jellyfin.local",
            "http://jellyfin.local",
            "http://jellyfin.local:8096",
        ])
    }

    @Test func pathIsKeptForTheDefaultPort() {
        #expect(ServerAddress.candidates(for: "demo.jellyfin.org/stable").map(\.absoluteString) == [
            "https://demo.jellyfin.org/stable",
            "http://demo.jellyfin.org/stable",
            "http://demo.jellyfin.org:8096/stable",
        ])
    }

    @Test func typedPortSkipsTheDefaultPort() {
        #expect(ServerAddress.candidates(for: "192.168.1.4:8920").map(\.absoluteString) == [
            "https://192.168.1.4:8920",
            "http://192.168.1.4:8920",
        ])
    }

    @Test func typedSchemeIsUsedAsGiven() {
        #expect(ServerAddress.candidates(for: "http://nas:8096/").map(\.absoluteString) == ["http://nas:8096"])
        #expect(ServerAddress.candidates(for: "   ").isEmpty)
    }

    @Test func browserAddressDropsTheWebClientRoute() {
        #expect(ServerAddress.candidates(for: "http://192.168.1.4:8096/web/#/home.html").map(\.absoluteString) == [
            "http://192.168.1.4:8096",
            "http://192.168.1.4:8096/web",
        ])
        #expect(ServerAddress.candidates(for: "https://media.example.com/jellyfin/web/index.html#!/details?id=1").map(\.absoluteString) == [
            "https://media.example.com/jellyfin",
            "https://media.example.com/jellyfin/web/index.html",
        ])
        #expect(ServerAddress.candidates(for: "nas:8096/web/index.html").map(\.absoluteString) == [
            "https://nas:8096",
            "http://nas:8096",
            "https://nas:8096/web/index.html",
            "http://nas:8096/web/index.html",
        ])
    }
}

struct HomeLayoutTests {
    func item(_ id: String, _ kind: MediaKind, backdrop: Bool = true) -> MediaItem {
        MediaItem(id: id, kind: kind, name: id, backdrop: backdrop ? ImageRef(itemID: id, kind: .backdrop, tag: "t") : nil)
    }

    @Test func moviesAndShowsTakeTurns() {
        let movies = (1...5).map { item("m\($0)", .movie) }
        let shows = (1...2).map { item("s\($0)", .series) }
        #expect(HomeLayout.featured(movies: movies, shows: shows).map(\.id) == ["m1", "s1", "m2", "s2", "m3", "m4"])
    }

    @Test func titlesWithoutBackdropsAreLeftOut() {
        let movies = [item("m1", .movie, backdrop: false), item("m2", .movie)]
        #expect(HomeLayout.featured(movies: movies, shows: []).map(\.id) == ["m2"])
    }
}

struct MediaItemTests {
    @Test func episodeCodeAndTimeLeft() {
        let episode = MediaItem(id: "e", kind: .episode, name: "Pilot", runtimeMinutes: 40, seriesID: "s", seasonNumber: 1, episodeNumber: 2, progress: 0.25)
        #expect(episode.episodeCode == "S1 E2")
        #expect(episode.minutesLeft == 30)
        #expect(episode.titleID == "s")
    }
}
