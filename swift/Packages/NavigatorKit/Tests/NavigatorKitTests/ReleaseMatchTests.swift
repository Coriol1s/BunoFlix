import JellyfinAPI
@testable import NavigatorKit
import Testing

struct ReleaseMatchTests {
    private func file(_ id: String, _ filename: String, resolution: String? = "2160p", source: String? = "WEB-DL",
                      codec: String? = "HEVC", range: String? = "DV") -> ReleaseFingerprint {
        ReleaseFingerprint(id: id, filename: filename, resolution: resolution, source: source,
                           videoCodec: codec, dynamicRange: range)
    }

    @Test func sameGroupAndFormatWinsAcrossEpisodeTitles() {
        let reference = file("ref", "Severance.S01E01.Good.News.About.Hell.2160p.ATVP.WEB-DL.DDP5.1.DV.HEVC-FLUX.mkv")
        let candidates = [
            file("other", "Severance.S01E02.2160p.ATVP.WEB-DL.DDP5.1.DV.HEVC-NTb.mkv"),
            file("flux", "Severance.S01E02.Half.Loop.2160p.ATVP.WEB-DL.DDP5.1.DV.HEVC-FLUX.mkv"),
        ]
        #expect(ReleaseMatcher.match(reference, in: candidates) == .same("flux"))
    }

    @Test func identicalNamingIsTheStrongestMatch() {
        let reference = file("ref", "Show.S02E04.1080p.WEB-DL.DDP5.1.H.264-GRP.mkv", resolution: "1080p", codec: "H.264", range: nil)
        let candidates = [
            file("near", "Show.S02E05.1080p.WEB-DL.DDP5.1.H.264.REPACK-GRP.mkv", resolution: "1080p", codec: "H.264", range: nil),
            file("exact", "Show.S02E05.1080p.WEB-DL.DDP5.1.H.264-GRP.mkv", resolution: "1080p", codec: "H.264", range: nil),
        ]
        #expect(ReleaseMatcher.match(reference, in: candidates) == .same("exact"))
    }

    @Test func differentResolutionOrHDRIsNeverMatched() {
        let reference = file("ref", "Show.S01E01.2160p.WEB-DL.DV.HEVC-GRP.mkv")
        let lower = file("1080", "Show.S01E02.1080p.WEB-DL.HEVC-GRP.mkv", resolution: "1080p", range: nil)
        let hdr = file("hdr", "Show.S01E02.2160p.WEB-DL.HDR.HEVC-GRP.mkv", range: "HDR10")
        #expect(ReleaseMatcher.match(reference, in: [lower, hdr]) == .needsSelection)
        #expect(ReleaseMatcher.match(reference, in: [lower]) == .needsSelection)
    }

    @Test func closeCandidatesWithoutAClearWinnerNeedSelection() {
        let reference = ReleaseFingerprint(id: "ref", resolution: "1080p", source: "WEB-DL", videoCodec: "H.264")
        let first = ReleaseFingerprint(id: "a", resolution: "1080p", source: "WEB-DL", videoCodec: "H.264")
        let second = ReleaseFingerprint(id: "b", resolution: "1080p", source: "WEB-DL", videoCodec: "H.264")
        #expect(ReleaseMatcher.match(reference, in: [first, second]) == .needsSelection)
        #expect(ReleaseMatcher.match(reference, in: [first]) == .similar("a"))
    }

    @Test func probedFactsPickTheClearlyClosestVersion() {
        let reference = ReleaseFingerprint(id: "ref", resolution: "2160p", source: "BluRay", videoCodec: "HEVC",
                                           audioFormat: "TrueHD Atmos 7.1", dynamicRange: "HDR10", bitDepth: 10)
        let full = ReleaseFingerprint(id: "full", resolution: "2160p", source: "BluRay", videoCodec: "HEVC",
                                      audioFormat: "TrueHD Atmos 7.1", dynamicRange: "HDR10", bitDepth: 10)
        let partial = ReleaseFingerprint(id: "partial", resolution: "2160p")
        #expect(ReleaseMatcher.match(reference, in: [partial, full]) == .similar("full"))
    }

    @Test func aUniqueVersionNameMatchesLocalLibraries() {
        let reference = ReleaseFingerprint(id: "ref", name: "2160p Remux")
        let candidates = [ReleaseFingerprint(id: "a", name: "1080p"), ReleaseFingerprint(id: "b", name: "2160p remux")]
        #expect(ReleaseMatcher.match(reference, in: candidates) == .similar("b"))
        let duplicate = candidates + [ReleaseFingerprint(id: "c", name: "2160p Remux")]
        #expect(ReleaseMatcher.match(reference, in: duplicate) == .needsSelection)
    }

    @Test func aDifferentReleaseGroupOrShowIsNotTheSameRelease() {
        let reference = file("ref", "Show.S01E01.2160p.WEB-DL.DDP5.1.DV.HEVC-FLUX.mkv")
        let group = file("group", "Show.S01E02.2160p.WEB-DL.DDP5.1.DV.HEVC-NTb.mkv")
        let show = file("show", "Other.S01E02.2160p.WEB-DL.DDP5.1.DV.HEVC-FLUX.mkv")
        #expect(ReleaseMatcher.match(reference, in: [group, show]) == .needsSelection)
    }

    @Test func upcomingScopeKeepsAFixedWindowFromTheStartEpisode() throws {
        func episode(_ id: String, _ season: Int, _ number: Int) throws -> SeriesEpisode {
            try #require(SeriesEpisode(.init(id: id, indexNumber: number, locationType: .fileSystem, name: id,
                                             parentIndexNumber: season, seriesID: "show", type: .episode)))
        }
        let episodes = try [episode("s0", 0, 1), episode("e1", 1, 1), episode("e2", 1, 2), episode("e3", 1, 3),
                            episode("e4", 1, 4), episode("s2", 2, 1)]
        let start = try #require(EpisodeCoordinates(season: 1, episode: 2))
        let scope = EpisodeDownloadScope.upcoming(from: start, count: 3)
        #expect(scope.select(from: episodes).map(\.id) == ["e2", "e3", "e4"])
        #expect(scope.select(from: episodes, excluding: ["e3"]).map(\.id) == ["e2", "e4"])
        let late = try #require(EpisodeCoordinates(season: 1, episode: 4))
        #expect(EpisodeDownloadScope.upcoming(from: late, count: 3).select(from: episodes).map(\.id) == ["e4", "s2"])
    }
}
