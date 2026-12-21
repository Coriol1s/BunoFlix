import Foundation
@testable import NavigatorKit
import Testing

/// Expected values follow `displayArtworkUrl` and `heroArtworkCandidates` in
/// `mobile/lib/artwork-quality.ts`.
struct ArtworkURLTests {
    private func url(_ text: String) -> URL { URL(string: text)! }

    @Test func phonePostersAskMetahubForMediumAndWideCardsForLarge() {
        let small = url("https://images.metahub.space/poster/small/tt34691287/img")
        #expect(ArtworkURL.display(small, usage: .poster, pixelWidth: 366).absoluteString == "https://images.metahub.space/poster/medium/tt34691287/img")
        #expect(ArtworkURL.display(small, usage: .poster, pixelWidth: 600).absoluteString == "https://images.metahub.space/poster/large/tt34691287/img")
        #expect(ArtworkURL.display(small, usage: .poster, pixelWidth: 900).absoluteString == "https://images.metahub.space/poster/original/tt34691287/img")
    }

    @Test func backdropsAndLogosKeepTheirMetahubSizeExceptFullBleed() {
        let background = url("https://images.metahub.space/background/medium/tt1/img")
        #expect(ArtworkURL.display(background, usage: .episode) == background)
        #expect(ArtworkURL.display(background, usage: .full).absoluteString == "https://images.metahub.space/background/original/tt1/img")
        let logo = url("https://images.metahub.space/logo/medium/tt1/img")
        #expect(ArtworkURL.display(logo, usage: .full) == logo)
    }

    @Test func tmdbAndEpisodeSizesOnlyGrow() {
        #expect(ArtworkURL.display(url("https://image.tmdb.org/t/p/w300/a.jpg"), usage: .episode).absoluteString == "https://image.tmdb.org/t/p/w1280/a.jpg")
        #expect(ArtworkURL.display(url("https://image.tmdb.org/t/p/original/a.jpg"), usage: .poster).absoluteString == "https://image.tmdb.org/t/p/original/a.jpg")
        #expect(ArtworkURL.display(url("https://episodes.metahub.space/tt1/1/2/w780.jpg"), usage: .episode).absoluteString == "https://episodes.metahub.space/tt1/1/2/w1280.jpg")
        let other = url("https://example.com/poster/small/x.jpg")
        #expect(ArtworkURL.display(other, usage: .full) == other)
    }

    @Test func heroTriesOriginalThenMediumBackdropThenALargePoster() {
        var title = CatalogTitle(id: "tt16995302", kind: .movie, name: "The Man with the Bag")
        title.backdrop = url("https://images.metahub.space/background/medium/tt16995302/img")
        title.poster = url("https://images.metahub.space/poster/small/tt16995302/img")
        #expect(ArtworkURL.hero(title).map(\.absoluteString) == [
            "https://images.metahub.space/background/original/tt16995302/img",
            "https://images.metahub.space/background/medium/tt16995302/img",
            "https://images.metahub.space/poster/large/tt16995302/img",
            "https://images.metahub.space/poster/small/tt16995302/img",
        ])
    }
}
