import Foundation
import JellyfinAPI
@testable import NavigatorKit
import Testing

struct TrickplaySourceTests {
    private static let manifest = Data("""
        {
          "Id": "movie",
          "Trickplay": {
            "source": {
              "160": {"Width":160,"Height":90,"TileWidth":10,"TileHeight":10,"ThumbnailCount":190,"Interval":10000},
              "320": {"Width":320,"Height":180,"TileWidth":10,"TileHeight":10,"ThumbnailCount":190,"Interval":10000,"Bandwidth":7193},
              "640": {"Width":640,"Height":360,"TileWidth":10,"TileHeight":10,"ThumbnailCount":190,"Interval":10000},
              "480": {"Width":480,"Height":270,"TileWidth":0,"TileHeight":10,"ThumbnailCount":190,"Interval":10000}
            },
            "other+source": {
              "240": {"Width":240,"Height":135,"TileWidth":5,"TileHeight":2,"ThumbnailCount":11,"Interval":100}
            }
          }
        }
        """.utf8)

    private func trickplay(source id: String = "source") throws -> TrickplaySource? {
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Self.manifest)
        return TrickplaySource(item: item, server: URL(string: "https://jellyfin.example.test/stable")!,
                               itemID: "movie", mediaSourceID: id, authorization: "fixture authorization")
    }

    @Test func parsesOnlyThePlayingSourcesUsableWidths() throws {
        let source = try #require(try trickplay())
        #expect(source.closestVariant(toPixelWidth: { _ in 190 })?.width == 160)
        #expect(source.closestVariant(toPixelWidth: { _ in 240 })?.width == 320)
        #expect(source.closestVariant(toPixelWidth: { _ in 475 })?.width == 320)
        #expect(source.closestVariant(toPixelWidth: { _ in 490 })?.width == 640)
        #expect(try trickplay(source: "other+source")?.closestVariant(toPixelWidth: { _ in 320 })?.width == 240)
        #expect(try trickplay(source: "missing") == nil)
    }

    @Test func cellsAreRowMajorAndClampToTheLastThumbnail() throws {
        let source = try #require(try trickplay())
        let variant = try #require(source.closestVariant(toPixelWidth: { _ in 320 }))
        #expect(variant.lastSheet == 1)
        #expect(variant.cell(at: -1) == variant.cell(at: 0))
        #expect(variant.cell(at: 9.999).rect == CGRect(x: 0, y: 0, width: 320, height: 180))
        #expect(variant.cell(at: 10).rect == CGRect(x: 320, y: 0, width: 320, height: 180))
        #expect(variant.cell(at: 100).rect == CGRect(x: 0, y: 180, width: 320, height: 180))
        #expect(variant.cell(at: 999.999).sheet == 0)
        #expect(variant.cell(at: 1000).sheet == 1)
        #expect(variant.cell(at: 1000).rect == CGRect(x: 0, y: 0, width: 320, height: 180))
        let last = variant.cell(at: 1890)
        #expect(last.sheet == 1)
        #expect(last.startSeconds == 1890)
        #expect(last.rect == CGRect(x: 2880, y: 1440, width: 320, height: 180))
        #expect(variant.cell(at: 1900) == last)
        #expect(variant.cell(at: .greatestFiniteMagnitude) == last)
    }

    @Test func requestKeepsServerPrefixAndAuthenticatesForTheSelectedSource() throws {
        let source = try #require(try trickplay(source: "other+source"))
        let variant = try #require(source.closestVariant(toPixelWidth: { _ in 240 }))
        #expect(variant.cell(at: 0.3).startSeconds == 0.3)
        let request = try #require(source.request(for: variant, sheet: 1))
        let url = try #require(request.url)
        #expect(url.path == "/stable/Videos/movie/Trickplay/240/1.jpg")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(query == [URLQueryItem(name: "mediaSourceId", value: "other+source")])
        #expect(url.absoluteString.hasSuffix("?mediaSourceId=other%2Bsource"))
        #expect(request.value(forHTTPHeaderField: "Authorization") == "fixture authorization")
        #expect(source.request(for: variant, sheet: 2) == nil)
    }

    @Test func selectsTrickplayOnlyForEligibleSessionsAndFallsBackAfterFailure() throws {
        let source = try #require(try trickplay())
        #expect(ScrubPreviewSource(trickplay: source, preferTrickplay: false).trickplay == nil)
        #expect(ScrubPreviewSource().trickplay == nil)
        #expect(ScrubPreviewSource(trickplay: source, isDownloaded: true).trickplay == nil)

        var selection = ScrubPreviewSource(trickplay: source)
        #expect(selection.trickplay != nil)
        selection.trickplayFailed()
        #expect(selection.trickplay == nil)
        #expect(ScrubPreviewSource(trickplay: source).trickplay != nil)
    }
}
