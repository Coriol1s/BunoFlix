import Foundation
@testable import NavigatorKit
import Testing

struct TitleLayoutTests {
    @Test func artworkHeightMatchesMobile() {
        // iPhone 17 Pro portrait: 402 x 874.
        #expect(TitleLayout.artworkHeight(width: 402, height: 874, roomy: false) == min(480, 402 * 1.16, 874 * 0.54))
        // A phone turned sideways keeps the compact height.
        #expect(TitleLayout.artworkHeight(width: 874, height: 402, roomy: false) == 400)
        // iPad Pro 13-inch portrait and landscape.
        #expect(TitleLayout.artworkHeight(width: 1032, height: 1376, roomy: true) == 520)
        #expect(TitleLayout.artworkHeight(width: 1376, height: 1032, roomy: true) == 520)
        #expect(TitleLayout.artworkHeight(width: 800, height: 400, roomy: true) == 260)
    }

    @Test func overlapAndGapsFollowTheWindow() {
        #expect(TitleLayout.artworkOverlap(roomy: true, height: 1032) == 48)
        #expect(TitleLayout.artworkOverlap(roomy: true, height: 430) == 0)
        #expect(TitleLayout.artworkOverlap(roomy: false, height: 900) == 0)
        #expect(TitleLayout.identityGap(roomy: true) == 30)
        #expect(TitleLayout.identityGap(roomy: false) == 26)
        #expect(TitleLayout.isTablet(width: 1032, height: 1376))
        #expect(!TitleLayout.isTablet(width: 874, height: 402))
    }

    @Test func gutterWidensOnBigWindows() {
        #expect(TitleLayout.gutter(width: 393) == 16)
        #expect(TitleLayout.gutter(width: 834) == 32)
        // 11-inch iPad in landscape, 13-inch in portrait and landscape.
        #expect(TitleLayout.gutter(width: 1194) == 40)
        #expect(TitleLayout.gutter(width: 1032) == 40)
        #expect(TitleLayout.gutter(width: 1376) == 48)
        #expect(TitleLayout.wideGutter(width: 999) == nil)
    }

    @Test func compactWordmarkClearsBack() {
        let phone = TitleLayout.compactWordmark(safeWidth: 402, gutter: 16, roomy: false, aspect: 4, bounds: nil, leadingTablet: false)
        #expect(phone.inset == 76)
        #expect(phone.width == 250)
        #expect(phone.height == 38)
        let tablet = TitleLayout.compactWordmark(safeWidth: 1032, gutter: 32, roomy: true, aspect: 2, bounds: nil, leadingTablet: true)
        #expect(tablet.width == 280)
        #expect(tablet.height == 36)
        // A square stacked logo grows to the Back control's height.
        let square = TitleLayout.compactWordmark(safeWidth: 402, gutter: 16, roomy: false, aspect: 1.1, bounds: nil, leadingTablet: false)
        #expect(square.height == 44)
    }
}

struct ArtworkToolbarTests {
    @Test func phoneAndTabletMetrics() {
        let phone = ArtworkToolbar(topInset: 62, fontScale: 1, gutter: 16, tablet: false)
        #expect(phone.paddingTop == 68)
        #expect(phone.paddingBottom == 18)
        #expect(phone.height == 134)
        #expect(phone.backGutter == 16)
        let tablet = ArtworkToolbar(topInset: 24, fontScale: 1, gutter: 32, tablet: true)
        #expect(tablet.paddingTop == 32)
        #expect(tablet.paddingBottom == 16)
        #expect(tablet.backGutter == 16)
    }

    @Test func tabletBackCentersOnTheTabBarOnIPadOS27() {
        // iPadOS 27 reports a 32-point top inset, and the tab bar runs 32 to 76.
        let row = ArtworkToolbar(topInset: 96, fontScale: 1, gutter: 48, tablet: true, windowTopInset: 32)
        #expect(row.paddingTop + 24 == 54)
        #expect(row.backGutter == 48)
        #expect(ArtworkToolbar.tabBarTop(windowTopInset: 24) == 32)
        #expect(ArtworkToolbar.tabBarTop(windowTopInset: 32) == 32)
    }

    @Test func tabletBackJoinsTheTabBarRowWhenTheTabBarIsOnTop() {
        // a page pushed under library's bar reports only the status bar.
        let row = ArtworkToolbar(topInset: 32, fontScale: 1, gutter: 48, tablet: true, windowTopInset: 32, tabBarOnTop: true)
        #expect(row.paddingTop + 24 == 54)
        #expect(row.backGutter == 48)
        let phone = ArtworkToolbar(topInset: 32, fontScale: 1, gutter: 16, tablet: false, windowTopInset: 32, tabBarOnTop: true)
        #expect(phone.paddingTop == 38)
    }

    @Test func tabletBackSharesTheFloatingTabBarRow() {
        // Status bar 24, tab bar 32 to 76, page safe area below it.
        let row = ArtworkToolbar(topInset: 96, fontScale: 1, gutter: 32, tablet: true, windowTopInset: 24)
        // The 48-point Back target is centered on the tab bar at 54.
        #expect(row.paddingTop + 24 == 24 + 8 + 22)
        #expect(row.backGutter == 32)
        #expect(row.height == 30 + 48 + 16)
        // No tab bar inset (the stream page hides the bar): unchanged.
        let hidden = ArtworkToolbar(topInset: 24, fontScale: 1, gutter: 32, tablet: true, windowTopInset: 24)
        #expect(hidden == ArtworkToolbar(topInset: 24, fontScale: 1, gutter: 32, tablet: true))
        // Phones never move.
        let phone = ArtworkToolbar(topInset: 62, fontScale: 1, gutter: 16, tablet: false, windowTopInset: 24)
        #expect(phone == ArtworkToolbar(topInset: 62, fontScale: 1, gutter: 16, tablet: false))
    }

    @Test func progressIsReversibleAndBounded() {
        let rest = ArtworkToolbar.progress(scrollY: 0, titleTop: 400, titleHeight: 100, toolbarHeight: 134)
        #expect(rest.surface == 0 && rest.title == 0)
        let contact = 400.0 - 134
        let mid = ArtworkToolbar.progress(scrollY: contact + 6, titleTop: 400, titleHeight: 100, toolbarHeight: 134)
        #expect(mid.surface > 0 && mid.surface < 1)
        #expect(mid.title > 0 && mid.title < 1)
        let done = ArtworkToolbar.progress(scrollY: 2000, titleTop: 400, titleHeight: 100, toolbarHeight: 134)
        #expect(done.surface == 1 && done.title == 1)
        let overscroll = ArtworkToolbar.progress(scrollY: -80, titleTop: 400, titleHeight: 100, toolbarHeight: 134)
        #expect(overscroll.surface == 0 && overscroll.title == 0)
    }
}

struct CardLayoutTests {
    @Test func episodeCardsMatchMobile() {
        let phone = EpisodeCardLayout(availableWidth: 402, fontScale: 1)
        #expect(phone.width == 257)
        #expect(phone.artworkHeight == 118)
        #expect(phone.imageHeight == 145)
        #expect(phone.copyHeight == 15 + 20 + 54 + 18 + 26)
        #expect(phone.titleLines == 1)
        let pad = EpisodeCardLayout(availableWidth: 1032, fontScale: 1)
        #expect(pad.width == 216)
        let wide = EpisodeCardLayout(availableWidth: 1376, fontScale: 1)
        #expect(wide.width == 272)
        let large = EpisodeCardLayout(availableWidth: 402, fontScale: 1.4)
        #expect(large.titleLines == 2)
    }

    @Test func castCellsReserveThreeLines() {
        let compact = CastRailLayout(fontScale: 1, roomy: false)
        #expect(compact.avatarSize == 96)
        #expect(compact.width == 112)
        #expect(compact.copyHeight == 59)
        #expect(compact.height == 96 + 8 + 59)
        #expect(CastRailLayout(fontScale: 1, roomy: true).avatarSize == 112)
        #expect(CastRailLayout.roleLineLimit(nameLines: 1) == 2)
        #expect(CastRailLayout.roleLineLimit(nameLines: 2) == 1)
        #expect(CastRailLayout.roleLineLimit(nameLines: 5) == 1)
    }
}

struct EpisodeGlassTests {
    @Test func positionsMapOntoTheCard() {
        let end = 0.55
        #expect(EpisodeGlass.position(0, imageEnd: end) == 0)
        #expect(abs(EpisodeGlass.position(EpisodeGlass.referenceImageEnd, imageEnd: end) - end) < 1e-9)
        #expect(EpisodeGlass.position(1, imageEnd: end) == 1)
        #expect(EpisodeGlass.imageEnd(imageHeight: 145, cardHeight: 251) == 0.578)
        #expect(EpisodeGlass.imageEnd(imageHeight: 10, cardHeight: 1000) == 0.12)
    }

    @Test func veilDeepensForBrightStills() {
        #expect(EpisodeGlass.veil(lowerPeak: 0.4).alpha == 0.62)
        #expect(EpisodeGlass.veil(lowerPeak: nil).alpha == 0.72)
        let bright = EpisodeGlass.veil(lowerPeak: 1)
        #expect(bright.red == 36 && abs(bright.alpha - 0.72) < 1e-9)
        let stops = EpisodeGlass.veilStops(imageEnd: 0.58)
        #expect(stops.first?.alpha == 0)
        #expect(stops.last?.alpha == 1)
    }

    @Test func lowerPeakReadsTheLowerRows() {
        let rows = (0..<16).map { $0 < 8 ? [1.0, 1.0, 1.0] : [0.1, 0.1, 0.1] }
        let peak = try? #require(EpisodeGlass.lowerPeak(rows: rows, contentStart: 0.9))
        #expect((peak ?? 1) < 0.2)
        #expect(EpisodeGlass.lowerPeak(rows: [], contentStart: 0.5) == nil)
    }
}

struct TitleFormatTests {
    @Test func runtimesReadInHoursAndMinutes() {
        #expect(TitleFormat.runtime("152 min")! == ("2h 32m", "2 hours 32 minutes"))
        #expect(TitleFormat.runtime("120 mins")! == ("2h", "2 hours"))
        #expect(TitleFormat.runtime(" 45 Min ")! == ("45m", "45 minutes"))
        #expect(TitleFormat.runtime("98")?.text == "1h 38m")
        #expect(TitleFormat.runtime("2h 5min")! == ("2h 5min", "2h 5min"))
        #expect(TitleFormat.runtime("0 min") == nil)
        #expect(TitleFormat.runtime("  ") == nil)
        #expect(TitleFormat.runtime(nil) == nil)
    }

    @Test func datesAndYears() throws {
        let date = try #require(TitleFormat.day("2008-01-21"))
        #expect(TitleFormat.releaseDate(date) == "Jan 21, 2008")
        #expect(TitleFormat.titleRelease(date: date, year: nil) == "2008")
        let future = try #require(TitleFormat.day("2999-03-04T00:00:00Z"))
        #expect(TitleFormat.titleRelease(date: future, year: 2999) == "Mar 4, 2999")
        #expect(TitleFormat.titleRelease(date: nil, year: 2025) == "2025")
        #expect(TitleFormat.day("soon") == nil)
    }

    @Test func ratingsCodesAndTimes() {
        #expect(TitleFormat.rating(7.66) == "7.7")
        #expect(TitleFormat.rating(0) == nil)
        #expect(TitleFormat.rating(11) == nil)
        #expect(TitleFormat.episodeCode(season: 1, episode: 2) == "S01E02")
        #expect(TitleFormat.episodeCode(season: 0, episode: 12) == "S00E12")
        #expect(TitleFormat.playbackTime(seconds: 3723) == "1:02:03")
        #expect(TitleFormat.playbackTime(seconds: 123.9) == "2:03")
        #expect(TitleFormat.seasonCount([0, 1, 2]) == "2 Seasons")
        #expect(TitleFormat.seasonCount([0, 1]) == "1 Season")
        #expect(TitleFormat.seasonCount([0]) == nil)
    }
}

struct EpisodeShuffleTests {
    struct Row { let coordinates: EpisodeCoordinates; let date: Date? }

    @Test func skipsTheCurrentAndUnreleasedEpisodes() throws {
        let one = try #require(EpisodeCoordinates(season: 1, episode: 1))
        let two = try #require(EpisodeCoordinates(season: 1, episode: 2))
        let three = try #require(EpisodeCoordinates(season: 1, episode: 3))
        let rows = [Row(coordinates: one, date: nil), Row(coordinates: two, date: .distantPast), Row(coordinates: three, date: .distantFuture)]
        let pick = EpisodeShuffle.choose(from: rows, current: one, coordinates: \.coordinates, releaseDate: \.date, random: { _ in 0 })
        #expect(pick?.coordinates == two)
        let only = EpisodeShuffle.choose(from: [rows[0]], current: one, coordinates: \.coordinates, releaseDate: \.date)
        #expect(only?.coordinates == one)
        #expect(EpisodeShuffle.choose(from: [rows[2]], current: nil, coordinates: \.coordinates, releaseDate: \.date) == nil)
    }
}

struct LocalLikesTests {
    @Test func likesStayOnTheDevice() throws {
        let defaults = try #require(UserDefaults(suiteName: "navigator.tests.\(UUID().uuidString)"))
        #expect(LocalLikes.key(kind: .movie, id: "a") == "navigator.liked.movie.a")
        #expect(!LocalLikes.isLiked(kind: .series, id: "b", defaults: defaults))
        LocalLikes.set(true, kind: .series, id: "b", defaults: defaults)
        #expect(LocalLikes.isLiked(kind: .series, id: "b", defaults: defaults))
        LocalLikes.set(false, kind: .series, id: "b", defaults: defaults)
        #expect(!LocalLikes.isLiked(kind: .series, id: "b", defaults: defaults))
    }
}

struct SVGDrawingTests {
    @Test func everyNetworkMarkDraws() throws {
        let names = ["HBO", "Apple TV+", "Netflix", "AMC", "BBC One", "Hulu", "FX", "Prime Video", "Disney+", "Peacock", "Paramount+", "Showtime", "Starz", "NBC", "CBS", "ABC", "FOX", "PBS", "Channel 4", "Sky", "YouTube", "Crunchyroll", "MTV", "TNT", "The CW", "USA Network", "A&E", "Adult Swim", "Cartoon Network", "ITVX", "Roku", "Max"]
        var drawn = 0
        for name in names {
            guard let logo = NetworkLogo.matching(name) else { continue }
            let drawing = try #require(logo.drawing, "\(name) did not parse")
            #expect(!drawing.shapes.isEmpty, "\(name) has no shapes")
            #expect(abs(drawing.aspect - logo.aspect) / logo.aspect < 0.05, "\(name) aspect")
            drawn += 1
        }
        #expect(drawn >= 20)
    }

    @Test func readsStylesTransformsAndClips() throws {
        let svg = """
        <svg viewBox="0 0 20 10" fill="__INK__"><defs><clipPath id="c"><rect x="0" y="0" width="5" height="10"/></clipPath></defs>\
        <g transform="translate(10 0) scale(2)" fill-rule="evenodd"><rect x="0" y="0" width="2" height="2" fill="__SURFACE__"/></g>\
        <polygon points="0,0 4,0 4,4" stroke="#fff" fill="none" clip-path="url(#c)"/></svg>
        """
        let drawing = try #require(SVGDrawing(svg: svg))
        #expect(drawing.viewBox == CGRect(x: 0, y: 0, width: 20, height: 10))
        #expect(drawing.shapes.count == 2)
        let rect = drawing.shapes[0]
        #expect(rect.fill == .surface)
        #expect(rect.evenOdd)
        #expect(rect.path.boundingBox == CGRect(x: 10, y: 0, width: 4, height: 4))
        let triangle = drawing.shapes[1]
        #expect(triangle.fill == nil)
        #expect(triangle.stroke == .color("#fff"))
        #expect(triangle.clip?.boundingBox == CGRect(x: 0, y: 0, width: 5, height: 10))
    }
}

struct StreamLayoutTests {
    @Test func singleColumnMatchesMobile() {
        let phone = StreamLayout.column(safeWidth: 402, height: 874, topInset: 62, hasArtwork: true, tablet: false)
        #expect(phone.gutter == 16)
        #expect(phone.contentWidth == 370)
        #expect(phone.sidePadding == 16)
        #expect(phone.artworkHeight == max(134 + 120, min(320, 402 * 0.62, 874 * 0.45)))
        let wide = StreamLayout.column(safeWidth: 1200, height: 900, topInset: 24, hasArtwork: false, tablet: false)
        #expect(wide.contentWidth == 760)
        #expect(wide.sidePadding == 220)
    }

    @Test func tabletColumnsNeedARoomyTallWindow() throws {
        #expect(StreamLayout.tabletColumns(safeWidth: 874, availableHeight: 300, tablet: false) == nil)
        let pad = try #require(StreamLayout.tabletColumns(safeWidth: 1032, availableHeight: 1200, tablet: true))
        #expect(pad.gap == 56)
        #expect(pad.leftWidth == 365)
        #expect(pad.rightWidth == 547)
        #expect(pad.inset == 32)
        let landscape = try #require(StreamLayout.tabletColumns(safeWidth: 1376, availableHeight: 900, tablet: true))
        #expect(landscape.leftWidth == 400)
        #expect(landscape.rightWidth == 760)
        #expect(landscape.gap == 88)
        #expect(landscape.inset == 64)
        #expect(StreamLayout.tabletSynopsisLines(availableHeight: 900, titleHeight: 200, fontScale: 1, movie: true, showsFallbackLabel: false) == 6)
        #expect(StreamLayout.tabletSynopsisLines(availableHeight: 300, titleHeight: 200, fontScale: 1, movie: false, showsFallbackLabel: false) == 3)
    }

    @Test func wordmarksAndActions() {
        let mark = StreamLayout.movieWordmark(contentWidth: 370, roomy: false, windowHeight: 874, aspect: 4, bounds: nil)
        #expect(abs(mark.width - 340.4) < 0.01 && abs(mark.height - 85.1) < 0.01)
        #expect(StreamLayout.movieWordmark(contentWidth: 370, roomy: false, windowHeight: 400, aspect: nil, bounds: nil).height == 64)
        #expect(StreamLayout.filterActions(contentWidth: 370, fontScale: 1).inline)
        #expect(!StreamLayout.filterActions(contentWidth: 300, fontScale: 1).inline)
    }

    @Test func formatLogosUseMobileKeys() {
        #expect(StreamFormat.logoKey("Dolby Vision") == "dolby-vision")
        #expect(StreamFormat.logoKey("HDR10+") == "hdr10plus")
        #expect(StreamFormat.logoKey("Dolby Atmos") == "atmos")
        #expect(StreamFormat.logoKey("DTS:X") == "dts-x")
        #expect(StreamFormat.logoKey("Blu-ray") == "bluray")
        #expect(StreamFormat.logoKey("DD+") == "dd+")
        #expect(StreamFormat.logoKey("Remux") == nil)
        #expect(StreamFormat.logoKey("ddp") == nil)
        #expect(StreamFormat.logoSize("imax")?.width == 68)
    }
}
