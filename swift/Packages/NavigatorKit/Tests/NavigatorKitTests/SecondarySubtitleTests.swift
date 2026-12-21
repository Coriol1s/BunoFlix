import Foundation
import Testing
@testable import NavigatorKit

struct SecondarySubtitleTests {
    private let server = URL(string: "https://jf.example")!

    private let streams = [
        PlaybackStream(index: 0, kind: .video),
        PlaybackStream(index: 1, kind: .audio, language: "jpn"),
        PlaybackStream(index: 2, kind: .subtitle, codec: "subrip", language: "eng", title: "English", isTextSubtitle: true),
        PlaybackStream(index: 3, kind: .subtitle, codec: "ass", language: "jpn", isExternal: true, isTextSubtitle: true),
        PlaybackStream(index: 4, kind: .subtitle, codec: "hdmv_pgs_subtitle", language: "fra", isTextSubtitle: false),
    ]

    @Test func textStreamsGetWebVTTURLsAndPictureStreamsDoNot() {
        let urls = SecondarySubtitle.vttURLs(streams, server: server, itemID: "item", sourceID: "src", apiKey: "key")
        #expect(Set(urls.keys) == [2, 3])
        #expect(urls[2]?.absoluteString == "https://jf.example/Videos/item/src/Subtitles/2/0/Stream.vtt?ApiKey=key")
    }

    @Test func optionsLeaveOutPictureTracksAndTheMainTrack() {
        let urls = SecondarySubtitle.vttURLs(streams, server: server, itemID: "item", sourceID: "src", apiKey: "key")
        #expect(SecondarySubtitle.options(in: streams, urls: urls, excluding: nil).map(\.streamIndex) == [2, 3])
        #expect(SecondarySubtitle.options(in: streams, urls: urls, excluding: 2).map(\.streamIndex) == [3])
        // a text track without a fetchable file cannot be offered
        #expect(SecondarySubtitle.options(in: streams, urls: [:], excluding: nil).isEmpty)
    }

    @Test func downloadedSubtitleFilesAreKeyedByStreamIndex() {
        let file = URL(fileURLWithPath: "/tmp/subtitle-3.vtt")
        let external = ExternalSubtitle(streamIndex: 3, url: file, language: "jpn", title: nil)
        #expect(SecondarySubtitle.vttURLs([external]) == [3: file])
    }
}
