import Foundation
@testable import NavigatorKit
import Testing

/// Runs against Jellyfin's public demo server. Opt in with
/// `NAVIGATOR_LIVE_DEMO=1 swift test`. The server resets daily, so the test
/// checks shapes, not titles.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NAVIGATOR_LIVE_DEMO"] == "1"))
struct DemoServerTests {
    let info = JellyfinService.ClientInfo(name: "Navigator", version: "0.1.0", deviceName: "swift test")

    @Test func signInLoadsHomeAndResolvesPlayback() async throws {
        let session = try await JellyfinService.signIn(address: "demo.jellyfin.org/stable", username: "demo", password: "", deviceID: "navigator-swift-test", clientInfo: info)
        #expect(session.server.absoluteString == "https://demo.jellyfin.org/stable")
        let service = JellyfinService(session: session, clientInfo: info)

        let home = try await service.loadHome()
        #expect(!home.featured.isEmpty)
        #expect(!home.recentMovies.isEmpty)
        print("featured:", home.featured.map(\.name))
        print("continue watching:", home.continueWatching.map(\.name))
        print("movies:", home.recentMovies.count, "shows:", home.recentShows.count)

        let movie = try #require(home.recentMovies.first)
        let detail = try await service.loadItem(id: movie.id)
        #expect(detail.name == movie.name)
        let source = try await service.playbackSource(for: detail)
        print("playback:", source.isDirectPlay ? "direct" : "transcode", source.url.path())

        if let show = home.recentShows.first {
            let episode = try await service.playTarget(for: show)
            #expect(episode.kind == .episode)
        }
        await service.signOut()
    }
}
