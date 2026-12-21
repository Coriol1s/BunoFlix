import CoreGraphics
import Foundation
import NavigatorPlayerCore
import Testing

/// Layout, metadata, track names and subtitles, ported from
/// `mobile/tests/player-presentation.test.mjs` and `player-track-language.test.mjs`.
struct PlayerLayoutTests {
    private func metrics(_ width: Double, _ height: Double, top: Double = 0, bottom: Double = 0, left: Double = 0, right: Double = 0, scale: Double = 1, iPhone: Bool = false, housing: SensorHousingSide? = nil) -> PlayerLayoutMetrics {
        PlayerLayoutMetrics(width: width, height: height, insets: PlayerInsets(top: top, leading: left, bottom: bottom, trailing: right), fontScale: scale, iPhone: iPhone, sensorHousing: housing)
    }

    @Test func compactPortraitPhone() {
        let portrait = metrics(393, 852, top: 59, bottom: 34)
        #expect(!portrait.landscape)
        #expect(!portrait.tablet)
        #expect(!portrait.inlineSideTimes)
        #expect(portrait.gutter == 16)
        // The title stays beside the utility circles, just above the bar.
        #expect(!portrait.stackTitleAndTools)
        #expect(metrics(320, 568, top: 20).stackTitleAndTools)
        #expect(metrics(393, 852, top: 59, bottom: 34, scale: 1.5).stackTitleAndTools)
        #expect(portrait.bottomPadding == 46)
        #expect(portrait.drawerWidth == 338)
        let transport = portrait.seekButtonSize * 2 + portrait.playButtonSize + portrait.transportGap * 2
        #expect(transport <= 393 - portrait.horizontalInset * 2)
    }

    @Test func landscapePhone() {
        let landscape = metrics(852, 393, bottom: 21, left: 59, right: 59)
        #expect(landscape.landscape)
        #expect(landscape.inlineSideTimes)
        #expect(landscape.gutter == 32)
        #expect(landscape.horizontalInset == 59)
        #expect(!landscape.stackTitleAndTools)
        #expect(landscape.seekButtonSize < landscape.playButtonSize)
        #expect(landscape.chromeButtonSize <= 36)
        #expect(landscape.bottomPadding == 29)
        #expect(!metrics(852, 393, bottom: 21, left: 59, right: 59, scale: 1.5).inlineSideTimes)
    }

    @Test func oneSidedCutoutKeepsTheTimelineCentered() {
        let cutout = metrics(1000, 449, bottom: 24, left: 67)
        #expect(cutout.horizontalInset == 67)
        #expect(cutout.drawerTopInset == 8)
        #expect(cutout.drawerBottomInset == 24)
        #expect(cutout.drawerTrailingInset == 8)
        #expect(cutout.drawerTrailingRadius == 24)
        #expect(cutout.drawerWidth == 400)
        #expect(cutout.bottomPadding == 32)
        let reversed = metrics(1000, 449, bottom: 24, right: 67)
        #expect(reversed.horizontalInset == cutout.horizontalInset)
        #expect(reversed.drawerTrailingInset == 67)
        #expect(reversed.drawerWidth == cutout.drawerWidth)
    }

    @Test func iPhoneDrawerFollowsTheSensorHousingAndDisplayCorner() {
        let islandLeft = metrics(852, 393, bottom: 21, left: 59, right: 59, iPhone: true, housing: .leading)
        #expect(islandLeft.drawerTopInset == 8)
        #expect(islandLeft.drawerBottomInset == 8)
        #expect(islandLeft.drawerTrailingInset == 8)
        // The 55-point display corner minus the 8-point margin.
        #expect(islandLeft.drawerTrailingRadius == 47)
        #expect(islandLeft.horizontalInset == 59)
        // Forced landscape puts the island on the leading side.
        #expect(metrics(852, 393, bottom: 21, left: 59, right: 59, iPhone: true).drawerTrailingInset == 8)
        let islandRight = metrics(852, 393, bottom: 21, left: 59, right: 59, iPhone: true, housing: .trailing)
        #expect(islandRight.drawerTrailingInset == 59)
        #expect(islandRight.drawerTrailingRadius == 24)
        #expect(metrics(956, 440, bottom: 21, left: 62, right: 62, iPhone: true).drawerTrailingRadius == 54)
        // 46% of the safe width between the sensor housing insets.
        #expect(islandLeft.drawerWidth == 338)
        #expect(islandRight.drawerWidth == islandLeft.drawerWidth)
        #expect(metrics(956, 440, bottom: 21, left: 62, right: 62, iPhone: true).drawerWidth == 383)
        let portrait = metrics(393, 852, top: 59, bottom: 34, iPhone: true)
        #expect(portrait.drawerTrailingInset == 8)
        #expect(portrait.drawerTrailingRadius == 24)
    }

    @Test func tablet() {
        let iPad = metrics(1194, 834, top: 24, bottom: 20)
        #expect(iPad.tablet)
        #expect(iPad.gutter == 32)
        #expect(iPad.titleFontSize == 28)
        #expect(iPad.inlineSideTimes)
        #expect(iPad.bottomPadding == 32)
        // The timeline row's touch area stops at the home indicator inset.
        #expect(iPad.chromeBottomPadding == 20)
        #expect(iPad.drawerBottomInset == 20)
        #expect(iPad.drawerWidth == 460)
        #expect(metrics(834, 1194, top: 24, bottom: 20).drawerWidth == 460)
    }

    @Test func tabletCornersBalance() {
        // A 13-inch iPad Pro in landscape, status bar hidden.
        let iPad = metrics(1376, 1032, bottom: 20)
        let circleSlack = (48 - iPad.chromeButtonSize) / 2
        // The Close circle sits 32 points from the top and from the side.
        #expect(iPad.topPadding + circleSlack == 32)
        #expect(iPad.horizontalInset == 32)
        // The times' visible bottom sits 34 points up: the 32-point margin,
        // raised 2 points so the touch row stays out of the 20-point inset.
        // It sat 54 points up before the row's slack came out of the margin.
        #expect(iPad.chromeBottomPadding + PlayerLayoutMetrics.inlineTimelineSlack == 34)
        // A top inset larger than the margin still clears it by 8 points.
        #expect(metrics(834, 1194, top: 32, bottom: 20).topPadding + circleSlack == 40)
    }

    @Test func landscapePhoneTimelineSitsOnItsMargin() {
        let landscape = metrics(852, 393, bottom: 21, left: 59, right: 59)
        #expect(landscape.inlineSideTimes)
        // 29 less the 14-point slack is under the 21-point inset, so the
        // touch row stops at the inset.
        #expect(landscape.chromeBottomPadding == 21)
        // Stacked times have no slack below them.
        let portrait = metrics(393, 852, top: 59, bottom: 34)
        #expect(portrait.chromeBottomPadding == portrait.bottomPadding)
    }

    @Test func tinyWindowStillFits() {
        let compact = metrics(280, 640)
        #expect(compact.seekButtonSize * 2 + compact.playButtonSize + compact.transportGap * 2 <= 280 - compact.horizontalInset * 2)
        #expect(compact.drawerWidth == 260)
        #expect(metrics(280, 640, left: 30, right: 20).drawerWidth == 230)
        #expect(compact.bottomPadding == 24)
    }

    @Test func loadingWordmarkSlot() {
        let portrait = PlayerLayoutMetrics.loadingWordmarkSlot(width: 393, height: 852)
        #expect(portrait.width == 393 * 0.8)
        #expect(portrait.height == 140)
        let wide = PlayerLayoutMetrics.loadingWordmarkSlot(width: 2000, height: 1000)
        #expect(wide.width == 560)
    }
}

struct PlayerMetadataTests {
    @Test func movieShowsItsYear() {
        let movie = PlayerMetadata(title: "Dune: Part Two", releaseYear: 2024)
        #expect(movie.title == "Dune: Part Two")
        #expect(movie.metadataLine == "2024")
    }

    @Test func episodeNamesTheShowAndPutsTheEpisodeAbove() {
        let episode = PlayerMetadata(title: "Severance", episodeTitle: "Good News About Hell", episodeCode: "S1 E1")
        #expect(episode.title == "Severance")
        #expect(episode.metadataLine == "S1 E1 · Good News About Hell")
        #expect(PlayerMetadata(title: "Severance", episodeTitle: nil, episodeCode: "S1 E2").metadataLine == "S1 E2")
        #expect(PlayerMetadata(title: "Severance", episodeTitle: "Severance", episodeCode: "S1 E2").metadataLine == "S1 E2")
        #expect(PlayerMetadata(title: nil, episodeTitle: nil).title == "Playback")
    }
}

struct PlayerTrackLanguageTests {
    private func display(_ name: String?, _ language: String?, _ codec: String? = nil, index: Int = 0) -> [String?] {
        let result = PlayerTrackLanguage.display(name: name, language: language, codec: codec, index: index)
        return [result.label, result.detail, result.language]
    }

    @Test func labelsPutTheLanguageFirst() {
        #expect(display("DTS-HD MA 5.1", "eng") == ["English", "DTS-HD MA 5.1", "en"])
        #expect(display("English SDH", "en") == ["English", "SDH", "en"])
        #expect(display("en", "en", "aac") == ["English", "AAC", "en"])
        #expect(display("Commentary", nil) == ["Commentary", nil, nil])
        #expect(display(nil, nil, index: 2) == ["Track 3", nil, nil])
    }

    @Test func engineNamesDoNotRepeatTheLanguageOrCodec() {
        #expect(display("ENG (eac3)", "ENG", "eac3") == ["English", "Dolby Digital Plus", "en"])
        #expect(display("ENG (srt)", "eng", "srt") == ["English", "SRT", "en"])
        #expect(display("SDH", "eng", "srt") == ["English", "SDH · SRT", "en"])
        #expect(display("ARA (srt)", "ara", "srt") == ["Arabic", "SRT", "ar"])
        #expect(display("Commentary (ac3)", "eng", "ac3") == ["English", "Commentary · Dolby Digital", "en"])
        #expect(display("Track (pgs)", nil, "hdmv_pgs_subtitle", index: 1) == ["Track (pgs)", "PGS", nil])
    }

    @Test func audioFormatsGetTheFilterLogos() {
        func format(_ name: String?, _ codec: String?) -> [String?] {
            let result = PlayerTrackLanguage.display(name: name, language: "eng", codec: codec, index: 0)
            return [result.format, result.formatDetail]
        }
        #expect(format("ENG (eac3)", "eac3") == ["dd+", nil])
        #expect(format("Commentary (ac3)", "ac3") == ["dd", "Commentary"])
        #expect(format("Dolby Digital Plus 5.1", "eac3") == ["dd+", "5.1"])
        #expect(format("TrueHD Atmos 7.1", "truehd") == ["atmos", "TrueHD 7.1 · Dolby TrueHD"])
        #expect(format("DD+ Atmos", "eac3") == ["atmos", "DD+ · Dolby Digital Plus"])
        #expect(format("DTS:X 7.1", "dts") == ["dts-x", "7.1"])
        #expect(format("DTS-HD MA 5.1", "dts") == [nil, nil])
        #expect(format(nil, "aac") == [nil, nil])
        #expect(format("SDH", "srt") == [nil, nil])
    }

    @Test func languagesCanonicalizeAndGetFlags() {
        #expect(PlayerTrackLanguage.canonical(" EN_us ") == "en-US")
        #expect(PlayerTrackLanguage.canonical("pob") == "pt-BR")
        #expect(PlayerTrackLanguage.canonical("ENG") == "en")
        #expect(PlayerTrackLanguage.canonical("spa") == "es")
        #expect(PlayerTrackLanguage.display(name: nil, language: "en", codec: nil, index: 0).flag == "GB")
        for code in [nil, "", "unknown", "und", "mul", "zxx"] {
            #expect(PlayerTrackLanguage.display(name: nil, language: code, codec: nil, index: 0).flag == nil)
        }
    }

    @Test func tracksSortLikeWeb() {
        let tracks: [(id: String, name: String, language: String?)] = [
            ("0", "Arabic", "ar"), ("1", "Commentary", nil), ("2", "English", "eng"), ("3", "Danish", "da"), ("4", "English", "en"),
        ]
        let sorted = PlayerTrackLanguage.sorted(tracks) { PlayerTrackLanguage.display(name: $0.name, language: $0.language, codec: nil, index: 0) }
        #expect(sorted.map(\.id) == ["2", "4", "0", "3", "1"])
    }
}

struct PlayerSubtitleTests {
    @Test func styleMatchesTheWebDefault() {
        #expect(PlayerSubtitleStyle.fontSize(width: 393) == 18)
        #expect(PlayerSubtitleStyle.fontSize(width: 1194) == 1194 * 0.021)
        #expect(PlayerSubtitleStyle.fontSize(width: 3000) == 30)
        #expect(PlayerSubtitleStyle.baseBottom(height: 852, bottomInset: 34) == 51)
        #expect(PlayerSubtitleStyle.baseBottom(height: 834, bottomInset: 20) == 50)
        #expect(PlayerSubtitleStyle.baseBottom(height: 300, bottomInset: 34) == 46)
        #expect(PlayerSubtitleStyle.outlineOffsets.count == 8)
        for offset in PlayerSubtitleStyle.outlineOffsets {
            #expect(abs((offset.x * offset.x + offset.y * offset.y).squareRoot() - 0.75) < 0.0001)
        }
    }

    @Test func liftClearsTheVisibleChromeOnly() {
        // Before the chrome is measured, use the fixed estimate.
        #expect(PlayerSubtitleStyle.raisedBottom(visibleChromeTops: [], estimate: 158) == 158)
        // The higher of the title top and the circle top, plus the gap.
        #expect(PlayerSubtitleStyle.raisedBottom(visibleChromeTops: [120, 112], estimate: 158) == 132)
        // An unlaid-out view reports zero and is ignored.
        #expect(PlayerSubtitleStyle.raisedBottom(visibleChromeTops: [0, 96], estimate: 158) == 108)
    }

    @Test func webVTTParsesCuesAndStripsTags() {
        let text = """
        WEBVTT

        1
        00:00:01.000 --> 00:00:03.500 align:start
        <i>Hello</i> &amp; welcome

        00:01:02.250 --> 00:01:04.000
        Two
        lines

        00:00:05.000 --> 00:00:04.000
        Backwards
        """
        let cues = WebVTT.parse(text)
        #expect(cues == [
            PlayerTextCue(start: 1, end: 3.5, text: "Hello & welcome"),
            PlayerTextCue(start: 62.25, end: 64, text: "Two\nlines"),
        ])
        #expect(WebVTT.activeText(cues, at: 2) == "Hello & welcome")
        #expect(WebVTT.activeText(cues, at: 3.5) == "")
        #expect(WebVTT.activeText(cues, at: .nan) == "")
        #expect(WebVTT.timestamp("01:02:03.456") == 3723.456)
        #expect(WebVTT.timestamp("02:03,5") == 123.5)
        #expect(WebVTT.timestamp("bad") == nil)
    }

    @Test func secondaryCueLookupFollowsTheSubtitleDelay() {
        let cues = [PlayerTextCue(start: 10, end: 12, text: "Second line")]
        #expect(WebVTT.activeText(cues, clock: 10.5, delay: 0) == "Second line")
        // a later delay holds the line back
        #expect(WebVTT.activeText(cues, clock: 10.5, delay: 1) == "")
        #expect(WebVTT.activeText(cues, clock: 11.5, delay: 1) == "Second line")
        // an earlier delay shows it sooner
        #expect(WebVTT.activeText(cues, clock: 9.5, delay: -1) == "Second line")
        #expect(WebVTT.activeText([], clock: 3, delay: 0) == "")
    }

    @Test func secondaryTopPlacementStaysInsideTheSafeArea() {
        #expect(PlayerSubtitleStyle.secondaryTop(height: 400) == 32)
        #expect(PlayerSubtitleStyle.secondaryTop(height: 800) == 64)
        // a tall inset wins over 8% of a short window
        #expect(PlayerSubtitleStyle.secondaryTop(height: 300, topInset: 59) == 67)
    }

    @Test func bitmapCuesSitInThePicture() {
        // A 16:9 picture letterboxed in a 4:3 view.
        let picture = SubtitleBitmapLayout.pictureRect(bounds: CGRect(x: 0, y: 0, width: 1200, height: 900), displaySize: CGSize(width: 1920, height: 1080), fill: false)
        #expect(picture == CGRect(x: 0, y: 112.5, width: 1200, height: 675))
        let filled = SubtitleBitmapLayout.pictureRect(bounds: CGRect(x: 0, y: 0, width: 1200, height: 900), displaySize: CGSize(width: 1920, height: 1080), fill: true)
        #expect(filled.height == 900)
        #expect(filled.width == 1600)

        // A cue in the bottom tenth of a canvas the size of the video.
        let cue = SubtitleBitmapLayout.frame(
            position: CGRect(x: 0.25, y: 0.9, width: 0.5, height: 0.1),
            canvasSize: CGSize(width: 1920, height: 1080),
            codedSize: CGSize(width: 1920, height: 1080),
            picture: picture
        )
        #expect(cue == CGRect(x: 300, y: 112.5 + 607.5, width: 600, height: 67.5))

        // A 1080p canvas over a cropped 1920x800 encode overhangs the picture.
        let cropped = SubtitleBitmapLayout.frame(
            position: CGRect(x: 0, y: 0, width: 1, height: 1),
            canvasSize: CGSize(width: 1920, height: 1080),
            codedSize: CGSize(width: 1920, height: 800),
            picture: CGRect(x: 0, y: 0, width: 960, height: 400)
        )
        #expect(cropped.height == 540)
        #expect(cropped.minY == -70)
    }
}

struct PreviewPlanningTests {
    @Test func longTitlesUseWiderBuckets() {
        #expect(PreviewPlanning.scrubStep(duration: 600) == 1)
        #expect(PreviewPlanning.scrubStep(duration: 1800) == 2)
        #expect(PreviewPlanning.scrubStep(duration: 3600) == 3)
        #expect(PreviewPlanning.scrubStep(duration: 7200) == 5)
        #expect(PreviewPlanning.scrubStep(duration: 4 * 3600) == 10)
        #expect(PreviewPlanning.scrubStep(duration: .nan) == 1)
    }

    @Test func previewTimesQuantizeAndAvoidTheEndFrame() {
        #expect(PreviewPlanning.previewTime(12.4, duration: 100, step: 5) == 10)
        #expect(PreviewPlanning.previewTime(99.95, duration: 100) == 99)
        #expect(PreviewPlanning.previewTime(12.3456, duration: 100, exact: true) == 12.346)
        #expect(PreviewPlanning.previewTime(-1, duration: 100) == nil)
        #expect(PreviewPlanning.previewTime(5, duration: 0) == nil)
        #expect(PreviewPlanning.nearbyDistance(step: 1) == 10)
        #expect(PreviewPlanning.nearbyDistance(step: 5) == 15)
    }

    @Test func nearestFrameWins() {
        let near = (time: 10.0, frame: "near")
        let far = (time: 30.0, frame: "far")
        #expect(PreviewPlanning.nearest(current: near, candidate: far, target: 11, maxDistance: 10)?.frame == "near")
        #expect(PreviewPlanning.nearest(current: far, candidate: near, target: 11, maxDistance: 10)?.frame == "near")
        #expect(PreviewPlanning.nearest(current: far, candidate: nil, target: 11, maxDistance: 10) == nil)
    }

    @Test func chapterSpansAndSamples() {
        let spans = PreviewPlanning.chapterSpans([0, 60, 60, 300], duration: 600)
        #expect(spans == [
            .init(start: 0, end: 60), .init(start: 60, end: 600), .init(start: 60, end: 300), .init(start: 300, end: 600),
        ])
        #expect(PreviewPlanning.chapterSampleTimes(.init(start: 100, end: 200)) == [102, 104, 107, 100])
        #expect(PreviewPlanning.chapterSampleTimes(.init(start: 0, end: 4)) == [2, 3, 3.6, 0])
    }

    @Test func blackFramesAreDetected() throws {
        func image(gray: CGFloat) throws -> CGImage {
            let context = try #require(CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(red: gray, green: gray, blue: gray, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
            return try #require(context.makeImage())
        }
        #expect(PreviewPlanning.isMostlyBlack(try image(gray: 0)))
        #expect(!PreviewPlanning.isMostlyBlack(try image(gray: 0.5)))
    }
}
