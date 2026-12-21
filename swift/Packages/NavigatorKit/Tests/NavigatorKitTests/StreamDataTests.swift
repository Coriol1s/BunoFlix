import Foundation
import JellyfinAPI
@testable import NavigatorKit
import Testing

struct StreamDataTests {
    @Test func multilineNamesSupplyFactsAndServerOrderSurvivesFiltering() throws {
        let selection = try streamSelection(#"""
        [
          {"Id":"1080","Name":"1080p WEB-DL\nAAC 2.0","Path":"C:\\Movies\\Example.1080p.WEB-DL.mkv"},
          {"Id":"remux","Name":"4K DV / HDR\nBluRay Remux 69 GB\nTrueHD Atmos\n[TB] StremThru","Size":74088185856,"Path":"https://example.test/folder/Example%20Remux.mkv?token=ignored","MediaStreams":[{"Type":"Video","Codec":"hevc","Width":3840,"Height":1600,"BitDepth":10,"VideoRangeType":"DOVIWithHDR10"},{"Type":"Audio","Codec":"truehd","Profile":"Atmos","Channels":8}]},
          {"Id":"dv","Name":"⚡ 4K BluRay ★☆\nFile: Example.2160p.DV.DTS-X.mkv\n12.5 GB"},
          {"Name":"Missing ID"}
        ]
        """#)
        #expect(selection.serverName == "Mock Jellyfin")
        #expect(selection.sources.map(\.id) == ["1080", "remux", "dv"])
        let remux = try #require(selection.sources[safe: 1])
        #expect(remux.technicalLine == "2160p DV HDR10 HEVC 10bit TrueHD Atmos 7.1")
        #expect(remux.resolution == "2160p")
        #expect(remux.dynamicRange == "DV HDR10")
        #expect(remux.videoCodec == "HEVC")
        #expect(remux.audioFormat == "TrueHD Atmos 7.1")
        #expect(remux.bitDepth == 10)
        #expect(remux.source == "Remux")
        #expect(remux.filename == "Example Remux.mkv")
        #expect(remux.sizeLabel == "69 GB")
        #expect(remux.summary.contains("[TB] StremThru"))
        #expect(remux.badges == ["Dolby Vision", "HDR10", "HEVC", "Dolby Atmos", "TrueHD", "7.1"])
        let third = try #require(selection.sources.last)
        #expect(third.stars == [true, false])
        #expect(third.hasLightning)
        #expect(third.sizeLabel == "12.5 GB")
        #expect(third.filename == "Example.2160p.DV.DTS-X.mkv")
        #expect(third.badges.contains("DTS:X"))
        #expect(selection.filtered(query: "uhd").map(\.id) == ["remux", "dv"])
        #expect(selection.filtered(options: ["1080p", "2160p", "truehd"]).map(\.id) == ["remux"])
        #expect(selection.filterGroups.map(\.label) == ["Resolution", "Source", "Dynamic range", "Audio", "Video codec"])
        #expect(selection.filterGroups.first?.options.map(\.id) == ["2160p", "1080p"])
    }

    @Test func filenameHintsWinAndSingleFileHidesItsVersionTitle() throws {
        let selection = try streamSelection(#"""
        [
          {"Id":"one","Name":"2160p HDR10+","Path":"/Movies/IMAX Adventures.1080p.SDR.WEBRip.AVC.DDP.mkv","MediaStreams":[{"Type":"Video","Codec":"h264","Height":1080},{"Type":"Audio","Codec":"dts","Profile":"DTS-HD MA","Channels":6}]}
        ]
        """#)
        let source = try #require(selection.sources.first)
        #expect(source.name == "2160p HDR10+")
        #expect(source.versionTitle == nil)
        #expect(source.resolution == "1080p")
        #expect(source.source == "WEBRip")
        #expect(source.badges == ["SDR", "H.264", "DD+", "5.1"])
        #expect(!source.filterTags.contains("imax"))
        #expect(!source.filterTags.contains("dd"))
        #expect(source.technicalLine == "1080p H.264 DTS-HD 5.1")
    }

    @Test func fiftyVersionsArePreservedWithoutReordering() throws {
        let ids = (1...50).map { "version-\($0)" }.reversed()
        let rows = ids.enumerated().map { index, id in
            index.isMultiple(of: 2)
                ? #"{"Id":"\#(id)","Name":"4K HDR10+ WEB-DL"}"#
                : #"{"Id":"\#(id)","Name":"1080p BluRay DTS-HD"}"#
        }
        let selection = try streamSelection("[" + rows.joined(separator: ",") + "]")
        #expect(selection.sources.map(\.id) == Array(ids))
        #expect(selection.filtered(options: ["hdr10plus", "webdl"]).count == 25)
    }

    private func streamSelection(_ json: String) throws -> StreamSelection {
        let values = try JSONDecoder().decode([MediaSourceInfo].self, from: Data(json.utf8))
        return JellyfinService.streamSelection(values, itemID: "title", itemName: "Movie", serverName: "Mock Jellyfin")
    }
}
