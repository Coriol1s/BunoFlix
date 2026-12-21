import Foundation
@testable import NavigatorKit
import Testing

struct TitleCreditsTests {
    @Test func seriesCreditsItsCreatorsBeforeTheCrew() throws {
        let row = try ProviderJSON.decode(Data("""
        {"id":95396,"name":"Severance","created_by":[{"id":1,"name":"Dan Erickson","profile_path":"/dan.jpg"},{"id":1,"name":"Duplicate"}],
         "credits":{"cast":[],"crew":[{"id":2,"name":"Ben Stiller","job":"Director"}]}}
        """.utf8))
        let title = try #require(TMDBClient.parseTitle(row, kind: .series, imdbID: "tt11280740"))
        #expect(title.people?.map(\.name) == ["Dan Erickson", "Ben Stiller"])
        #expect(title.people?.map(\.credit) == ["Creator", "Director"])
        #expect(title.people?.first?.publicImage?.lastPathComponent == "dan.jpg")
    }

    @Test func movieIgnoresCreators() throws {
        let row = try ProviderJSON.decode(Data("""
        {"id":7,"title":"Film","created_by":[{"id":1,"name":"Nobody"}],"credits":{"cast":[],"crew":[]}}
        """.utf8))
        let title = try #require(TMDBClient.parseTitle(row, kind: .movie, imdbID: "tt7"))
        #expect(title.people == nil)
    }

    @Test func genresMatchTheirIconAcrossProviderSpellings() {
        #expect(GenreIcon.icon(for: "Science Fiction") == .rocket)
        #expect(GenreIcon.icon(for: "Sci-Fi & Fantasy") == .rocket)
        #expect(GenreIcon.icon(for: "sci-fi") == .rocket)
        #expect(GenreIcon.icon(for: "Western") == .cactus)
        #expect(GenreIcon.icon(for: "War & Politics") == .landmark)
        #expect(GenreIcon.icon(for: "War") == .swords)
        #expect(GenreIcon.icon(for: "Unheard Of") == .clapperboard)
    }
}
