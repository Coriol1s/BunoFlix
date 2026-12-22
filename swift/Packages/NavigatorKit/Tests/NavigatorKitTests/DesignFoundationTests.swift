import CoreGraphics
import Foundation
@testable import NavigatorKit
import Testing

@MainActor
struct AppSettingsTests {
    let defaults: UserDefaults

    init() throws {
        defaults = try #require(UserDefaults(suiteName: "navigator.tests.\(UUID().uuidString)"))
    }

    @Test func defaultsFollowTheSystemWithHapticsAndGlassOn() {
        let settings = AppSettings(defaults: defaults)
        #expect(settings.appearance == .system)
        #expect(settings.hapticsEnabled)
        #expect(settings.liquidGlassEnabled)
        #expect(settings.askNavigatorEnabled)
    }

    @Test func changesPersistAcrossInstances() {
        let settings = AppSettings(defaults: defaults)
        settings.appearance = .dark
        settings.hapticsEnabled = false
        settings.liquidGlassEnabled = false
        settings.askNavigatorEnabled = false

        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.appearance == .dark)
        #expect(!reloaded.hapticsEnabled)
        #expect(!reloaded.liquidGlassEnabled)
        #expect(!reloaded.askNavigatorEnabled)
    }

    @Test func unknownStoredAppearanceFallsBackToSystem() {
        defaults.set("sepia", forKey: AppSettings.Key.appearance)
        #expect(AppSettings(defaults: defaults).appearance == .system)
    }

    @Test func subtitleAppearanceDefaultsPersistsAndResets() {
        let settings = AppSettings(defaults: defaults)
        #expect(settings.subtitleSize == .standard)
        #expect(settings.subtitleColor == .white)
        #expect(settings.subtitleOutline == .thin)
        #expect(settings.subtitleAppearanceIsDefault)

        settings.subtitleSize = .extraLarge
        settings.subtitleColor = .yellow
        settings.subtitleOutline = .strong
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.subtitleSize == .extraLarge)
        #expect(reloaded.subtitleColor == .yellow)
        #expect(reloaded.subtitleOutline == .strong)
        #expect(!reloaded.subtitleAppearanceIsDefault)

        reloaded.resetSubtitleAppearance()
        #expect(AppSettings(defaults: defaults).subtitleAppearanceIsDefault)
    }

    @Test func secondarySubtitleSettingsDefaultPersistAndReset() {
        let settings = AppSettings(defaults: defaults)
        #expect(settings.secondarySubtitlePlacement == .top)
        #expect(settings.secondarySubtitleSize == .small)
        #expect(settings.secondarySubtitleOpacity == 80)
        #expect(settings.subtitleAppearanceIsDefault)

        settings.secondarySubtitlePlacement = .above
        settings.secondarySubtitleSize = .large
        settings.secondarySubtitleOpacity = 50
        #expect(!settings.subtitleAppearanceIsDefault)
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.secondarySubtitlePlacement == .above)
        #expect(reloaded.secondarySubtitleSize == .large)
        #expect(reloaded.secondarySubtitleOpacity == 50)

        reloaded.resetSubtitleAppearance()
        let reset = AppSettings(defaults: defaults)
        #expect(reset.subtitleAppearanceIsDefault)
        #expect(reset.secondarySubtitleOpacity == 80)
    }

    @Test func secondarySubtitleOpacityClampsAndSnapsToTens() {
        #expect(SecondarySubtitleOpacity.range == 30...100)
        #expect(SecondarySubtitleOpacity.clamp(0) == 30)
        #expect(SecondarySubtitleOpacity.clamp(25) == 30)
        #expect(SecondarySubtitleOpacity.clamp(64) == 60)
        #expect(SecondarySubtitleOpacity.clamp(65) == 70)
        #expect(SecondarySubtitleOpacity.clamp(100) == 100)
        #expect(SecondarySubtitleOpacity.clamp(250) == 100)
        // a stored or assigned value outside the range never survives
        defaults.set(5, forKey: AppSettings.Key.secondarySubtitleOpacity)
        #expect(AppSettings(defaults: defaults).secondarySubtitleOpacity == 30)
        let settings = AppSettings(defaults: defaults)
        settings.secondarySubtitleOpacity = 999
        #expect(settings.secondarySubtitleOpacity == 100)
        #expect(AppSettings(defaults: defaults).secondarySubtitleOpacity == 100)
    }

    @Test func secondarySubtitleChoicesMatchTheWebValues() {
        #expect(SecondarySubtitlePlacement.allCases.map(\.rawValue) == ["top", "above"])
        #expect(SecondarySubtitlePlacement.allCases.map(\.title) == ["Top", "Above main"])
        defaults.set("middle", forKey: AppSettings.Key.secondarySubtitlePlacement)
        defaults.set("huge", forKey: AppSettings.Key.secondarySubtitleSize)
        let settings = AppSettings(defaults: defaults)
        #expect(settings.secondarySubtitlePlacement == .top)
        #expect(settings.secondarySubtitleSize == .small)
    }

    @Test func subtitleAppearanceMatchesTheWebValues() {
        // the stored raw values are the web's, so the choices read the same everywhere
        #expect(SubtitleSize.allCases.map(\.rawValue) == ["small", "standard", "large", "extra-large"])
        #expect(SubtitleSize.allCases.map(\.scale) == [0.8, 1, 1.2, 1.5])
        #expect(SubtitleColor.allCases.map(\.rgb) == [0xFFFFFF, 0xFFF4DC, 0xFFE45C, 0xBDE7FF])
        #expect(SubtitleOutline.allCases.map(\.strokeWidth) == [1.5, 3, 0])
        defaults.set("huge", forKey: AppSettings.Key.subtitleSize)
        #expect(AppSettings(defaults: defaults).subtitleSize == .standard)
    }
}

struct LiquidGlassPolicyTests {
    @Test(arguments: [
        (true, false, true, true),
        (false, false, true, false),
        (true, true, true, false),
        (true, false, false, false),
    ])
    func nativeGlassNeedsSupportNoReduceTransparencyAndTheSetting(supported: Bool, reduce: Bool, enabled: Bool, expected: Bool) {
        #expect(LiquidGlassPolicy.usesNativeGlass(systemSupportsGlass: supported, reduceTransparency: reduce, enabledInSettings: enabled) == expected)
    }
}

struct HapticFeedbackTests {
    @Test(arguments: [
        (HapticFeedback.selection, HapticEffect?.some(.selection)),
        (.carousel, .selection),
        (.railDot, .selection),
        (.railPress, .softImpact),
        (.impact, .lightImpact),
        (.success, .success),
        (.endStop, .rigidImpact),
        (.reveal, .tick),
        (.toggleOn, .toggleOn),
        (.toggleOff, .toggleOff),
        (.hold, .mediumImpact),
        (.drop, .softImpact),
        (.failure, .error),
        (.remove, .heavyImpact),
        (.summon, .summon),
        (.none, nil),
    ])
    func mapsLikeTheMobileApp(feedback: HapticFeedback, effect: HapticEffect?) {
        #expect(feedback.effect(enabled: true) == effect)
    }

    @Test func disabledPreferenceSilencesEverything() {
        for feedback in [HapticFeedback.selection, .impact, .carousel, .railPress, .railDot, .success, .endStop, .reveal,
                         .toggleOn, .toggleOff, .hold, .drop, .failure, .remove, .summon] {
            #expect(feedback.effect(enabled: false) == nil)
        }
    }
}

struct HapticThrottleTests {
    @Test func aRevealTicksUnlessTheLastTickWasUnderTheGapAgo() {
        var throttle = HapticThrottle(gap: .milliseconds(70))
        let start = ContinuousClock.now
        var played = 0
        for elapsed in [0, 30, 70, 139, 140] {
            if throttle.allows(at: start + .milliseconds(elapsed)) { played += 1 }
        }
        // ticks at 0, 70 and 140; the reveals at 30 and 139 stay quiet
        #expect(played == 3)
    }

    @Test func theFirstRevealAlwaysTicks() {
        var throttle = HapticThrottle()
        #expect(throttle.gap == .milliseconds(70))
        let plays = throttle.allows(at: .now)
        #expect(plays)
    }
}

struct HapticEndStopTests {
    @Test func playsOnceWhenTheValueReachesAnEnd() {
        var stop = HapticEndStop()
        #expect(stop.reached(0.5) == false)
        #expect(stop.reached(0.9) == false)
        #expect(stop.reached(1) == true)
        // pushing on against the end stays quiet
        #expect(stop.reached(1) == false)
        #expect(stop.reached(1) == false)
    }

    @Test func jitterAtTheEndDoesNotPlayAgain() {
        var stop = HapticEndStop()
        #expect(stop.reached(0) == true)
        #expect(stop.reached(0.01) == false)
        #expect(stop.reached(0) == false)
    }

    @Test func rearmsAfterLeavingTheEnd() {
        var stop = HapticEndStop()
        #expect(stop.reached(1) == true)
        #expect(stop.reached(0.5) == false)
        #expect(stop.reached(1) == true)
        #expect(stop.reached(0.3) == false)
        #expect(stop.reached(0) == true)
    }

    @Test func startingAtAnEndAndPushingPlaysOnce() {
        // a swipe that starts at full and pushes up says it is already at the top
        var stop = HapticEndStop()
        #expect(stop.reached(1) == true)
        #expect(stop.reached(1) == false)
    }
}

struct RouteTests {
    @Test func moviesAndShowsOpenTheirOwnPage() {
        let movie = MediaItem(id: "m", kind: .movie, name: "Movie")
        let show = MediaItem(id: "s", kind: .series, name: "Show")
        #expect(Route.title(for: movie) == .movie(movie))
        #expect(Route.title(for: show) == .series(show))
    }

    @Test func episodeOpensItsShowWithTheEpisodeSelected() throws {
        let backdrop = ImageRef(itemID: "s", kind: .backdrop, tag: "b")
        let episode = MediaItem(id: "e", kind: .episode, name: "Pilot", seriesID: "s", seriesName: "Show", seasonNumber: 2, episodeNumber: 5, backdrop: backdrop)
        guard case let .episode(series, season, number) = Route.title(for: episode) else {
            Issue.record("Expected an episode route")
            return
        }
        #expect(series.id == "s")
        #expect(series.kind == .series)
        #expect(series.name == "Show")
        #expect(series.backdrop == backdrop)
        #expect(season == 2)
        #expect(number == 5)
    }

    @Test func episodeWithoutNumbersOpensTheShow() {
        let episode = MediaItem(id: "e", kind: .episode, name: "Special", seriesID: "s", seriesName: "Show")
        #expect(Route.title(for: episode).item?.id == "s")
    }

    @Test func goToSeriesLeavesTheEpisodeUnselected() {
        let episode = MediaItem(id: "e", kind: .episode, name: "Pilot", seriesID: "s", seriesName: "Show", seasonNumber: 2, episodeNumber: 5)
        let show = MediaItem(id: "s", kind: .series, name: "Show")
        #expect(Route.title(for: episode, selectEpisode: false) == .series(show))
    }

    @Test func onlyThePlayerCoversTheWindow() {
        let movie = MediaItem(id: "m", kind: .movie, name: "Movie")
        #expect(Route.player(movie).presentsFullScreen)
        #expect(!Route.movie(movie).presentsFullScreen)
        #expect(!Route.licenses.presentsFullScreen)
    }

    @Test func thePlayerRouteCarriesTheChosenVersion() {
        let movie = MediaItem(id: "m", kind: .movie, name: "Movie")
        #expect(Route.player(movie, mediaSourceID: "v2").presentsFullScreen)
        #expect(Route.player(movie, mediaSourceID: "v2").item?.id == "m")
        #expect(Route.player(movie, mediaSourceID: "v2") != Route.player(movie))
    }
}

struct WordmarkTests {
    @Test func alphaBoundsFindTheInk() throws {
        var alpha = [UInt8](repeating: 0, count: 100)
        for y in 3...6 { for x in 2...5 { alpha[y * 10 + x] = 255 } }
        // A faint glow below the threshold does not count.
        alpha[0] = 20
        let bounds = try #require(Wordmark.alphaBounds(alpha: alpha, width: 10, height: 10))
        #expect(bounds == WordmarkBounds(left: 0.2, top: 0.3, width: 0.4, height: 0.4))
    }

    @Test func emptyImageHasNoBounds() {
        #expect(Wordmark.alphaBounds(alpha: [UInt8](repeating: 0, count: 16), width: 4, height: 4) == nil)
    }

    @Test func fullCanvasCentersInTheSlot() {
        let frame = Wordmark.fit(slot: CGSize(width: 300, height: 100), aspect: 4, bounds: .full)
        #expect(frame == CGRect(x: 0, y: 12.5, width: 300, height: 75))
    }

    @Test func paddedCanvasFitsItsVisibleInk() {
        // The ink fills the middle half of a 4:1 canvas. With room to spare,
        // the ink (not the canvas) fills the slot and stays centered.
        let bounds = WordmarkBounds(left: 0.25, top: 0, width: 0.5, height: 1)
        let frame = Wordmark.fit(slot: CGSize(width: 300, height: 100), aspect: 4, bounds: bounds, canvasWidth: 600)
        #expect(frame == CGRect(x: -50, y: 0, width: 400, height: 100))
    }

    @Test func canvasNeverGrowsPastTheRealWidth() {
        let bounds = WordmarkBounds(left: 0.25, top: 0, width: 0.5, height: 1)
        let frame = Wordmark.fit(slot: CGSize(width: 300, height: 100), aspect: 4, bounds: bounds)
        #expect(frame.width == 300)
        #expect(frame.minX == 0)
    }

    @Test func leadingAlignmentKeepsTheWholeImageOnScreen() {
        // The ink starts 10% into the canvas. The image may not slide past
        // the leading edge to line the ink up, so small details stay visible.
        let bounds = WordmarkBounds(left: 0.1, top: 0, width: 0.8, height: 1)
        let frame = Wordmark.fit(slot: CGSize(width: 400, height: 100), aspect: 2, bounds: bounds, alignment: CGPoint(x: 0, y: 1), canvasWidth: 400)
        #expect(frame == CGRect(x: 0, y: 0, width: 200, height: 100))
    }

    @Test func wideMarksGetMoreRoomOnTitlePages() {
        let wide = Wordmark.detailSize(availableWidth: 1000, roomy: true, aspect: 5, bounds: nil)
        let square = Wordmark.detailSize(availableWidth: 1000, roomy: true, aspect: 1, bounds: nil)
        #expect(wide.width > 470 && wide.width <= 480)
        #expect(square.height == 120)
        // A very long mark is held to the column width.
        let long = Wordmark.detailSize(availableWidth: 370, roomy: false, aspect: 9, bounds: nil)
        #expect(abs(long.width - 340.4) < 0.01)
    }

    @Test func posterCardLogosKeepClearSidesAndMatchInWeight() {
        let long = Wordmark.posterCardSize(cardWidth: 200, aspect: 6, bounds: nil)
        let stacked = Wordmark.posterCardSize(cardWidth: 200, aspect: 1.2, bounds: nil)
        let medium = Wordmark.posterCardSize(cardWidth: 200, aspect: 3, bounds: nil)
        let tall = Wordmark.posterCardSize(cardWidth: 200, aspect: 0.8, bounds: nil)
        // A long mark stops short of the edges; a tall one stops at the
        // height cap.
        #expect(abs(long.width - 160) < 0.01)
        #expect(abs(tall.height - 68) < 0.01)
        // Between those, ink area stays close, so no logo shouts.
        let areas = [long, stacked, medium].map { $0.width * $0.height }
        #expect(areas.max()! / areas.min()! < 1.6)
    }

    @Test func playerLoadingLogosFillByInkNotCanvas() {
        // a landscape phone's slot. a logo whose canvas is mostly empty
        // still draws its ink at full size.
        let slot = CGSize(width: 480, height: 104)
        let padded = WordmarkBounds(left: 0.25, top: 0.3, width: 0.5, height: 0.4)
        let plain = Wordmark.playerLoadingSize(slot: slot, shortSide: 402, aspect: 5.5, bounds: nil)
        let margins = Wordmark.playerLoadingSize(slot: slot, shortSide: 402, aspect: 5.5 / 0.5 * 0.4, bounds: padded)
        #expect(abs(plain.width - margins.width) < 0.01)
        #expect(plain.height > 60 && plain.height < 72)
        // a very long mark stops at the slot width; a stacked one at its height.
        #expect(Wordmark.playerLoadingSize(slot: slot, shortSide: 402, aspect: 12, bounds: nil).width <= 480)
        #expect(Wordmark.playerLoadingSize(slot: slot, shortSide: 402, aspect: 0.8, bounds: nil).height <= 104)
    }

    @Test func logoSizeFollowsShapeWithoutJumps() {
        // Narrower marks are taller, wider marks shorter, with no step at
        // any aspect, so two similar logos never get very different sizes.
        var previous = Double.infinity
        for step in 1...40 {
            let aspect = Double(step) * 0.25
            let height = Wordmark.opticalHeight(aspect: aspect, reference: 38, minimum: 20, maximum: 44)
            #expect(height <= previous)
            #expect(previous == .infinity || previous - height < 3)
            previous = height
        }
        // A square mark and a 6:1 mark read at a similar size: the square
        // one is taller, but covers less area than the long one.
        let square = Wordmark.opticalHeight(aspect: 1, reference: 38, minimum: 20, maximum: 44)
        let long = Wordmark.opticalHeight(aspect: 6, reference: 38, minimum: 20, maximum: 44)
        #expect(square == 44)
        #expect(long < 38 && long > 30)
        #expect(square * square < long * long * 6)
    }

    @Test func onlyPaleColorlessMarksAreInkedInLightMode() {
        let white = WordmarkAnalysis(aspect: 3, bounds: .full, coverage: 0.4, luminance: 0.9, colorfulShare: 0)
        // Metallic gold: middle tones near 0.3 with cream highlights near 0.67.
        let gold = WordmarkAnalysis(aspect: 3, bounds: .full, coverage: 0.4, luminance: 0.34, colorfulShare: 0.95, highlightLuminance: 0.67)
        let paleColor = WordmarkAnalysis(aspect: 3, bounds: .full, coverage: 0.4, luminance: 0.9, colorfulShare: 0.5)
        let gray = WordmarkAnalysis(aspect: 3, bounds: .full, coverage: 0.4, luminance: 0.2, colorfulShare: 0, highlightLuminance: 0.3)
        let opaqueTile = WordmarkAnalysis(aspect: 3, bounds: .full, coverage: 1, luminance: 0.9)
        let dark = WordmarkAnalysis(aspect: 3, bounds: .full, coverage: 0.4, luminance: 0.03, highlightLuminance: 0.05)
        #expect(Wordmark.treatment(white, light: true) == .ink)
        #expect(Wordmark.treatment(white, light: false) == .none)
        // Colored marks keep their own colors.
        #expect(Wordmark.treatment(gold, light: true) == .none)
        #expect(Wordmark.treatment(paleColor, light: true) == .none)
        #expect(Wordmark.treatment(opaqueTile, light: true) == .none)
        #expect(Wordmark.treatment(dark, light: true) == .none)
        // On a dark surface, only a near-black colorless mark flips to white.
        #expect(Wordmark.treatment(dark, light: false) == .ink)
        #expect(Wordmark.treatment(gray, light: false) == .none)
        #expect(Wordmark.treatment(gold, light: false) == .none)
        let darkRed = WordmarkAnalysis(aspect: 3, bounds: .full, coverage: 0.4, luminance: 0.05, colorfulShare: 0.9)
        #expect(Wordmark.treatment(darkRed, light: false) == .none)
        let darkWithWhite = WordmarkAnalysis(aspect: 3, bounds: .full, coverage: 0.4, luminance: 0.06, highlightLuminance: 0.9)
        #expect(Wordmark.treatment(darkWithWhite, light: false) == .none)
        // Colored and mid-gray marks look for a plain version; plain ones do not.
        #expect(Wordmark.wantsPlainVariant(gold))
        #expect(Wordmark.wantsPlainVariant(paleColor))
        #expect(Wordmark.wantsPlainVariant(gray))
        #expect(!Wordmark.wantsPlainVariant(white))
        #expect(!Wordmark.wantsPlainVariant(dark))
        #expect(!Wordmark.wantsPlainVariant(opaqueTile))
    }

    @Test func plainLogosAreOneColorWhiteOrBlack() {
        let white = WordmarkAnalysis(aspect: 3, bounds: .full, coverage: 0.3, luminance: 1, colorfulShare: 0)
        let black = WordmarkAnalysis(aspect: 3, bounds: .full, coverage: 0.3, luminance: 0.01, colorfulShare: 0, highlightLuminance: 0.02)
        let gold = WordmarkAnalysis(aspect: 3, bounds: .full, coverage: 0.3, luminance: 0.34, colorfulShare: 0.95, highlightLuminance: 0.65)
        let gray = WordmarkAnalysis(aspect: 3, bounds: .full, coverage: 0.3, luminance: 0.2, colorfulShare: 0, highlightLuminance: 0.3)
        #expect(Wordmark.isPlain(white))
        #expect(Wordmark.isPlain(black))
        #expect(!Wordmark.isPlain(gold))
        #expect(!Wordmark.isPlain(gray))
    }

    @Test func analysisMeasuresColorfulInkByChroma() throws {
        // Opaque white, opaque gold (#D4AF37), half-transparent cream
        // (premultiplied), fully transparent.
        let rgba: [UInt8] = [255, 255, 255, 255, 212, 175, 55, 255, 118, 113, 103, 128, 0, 0, 0, 0]
        let analysis = try #require(Wordmark.analyze(rgba: rgba, width: 4, height: 1))
        // Gold is colored; white and cream are not.
        #expect(abs(analysis.colorfulShare - 1.0 / 3) < 0.0001)
        // The brightest tenth of three visible pixels is the white one.
        #expect(analysis.highlightLuminance > 0.99)
    }

    @Test func analysisReadsPremultipliedPixels() throws {
        // Two pixels: opaque white and fully transparent.
        let rgba: [UInt8] = [255, 255, 255, 255, 0, 0, 0, 0]
        let analysis = try #require(Wordmark.analyze(rgba: rgba, width: 2, height: 1))
        #expect(analysis.coverage == 0.5)
        #expect(abs(analysis.luminance - 1) < 0.0001)
        #expect(analysis.bounds == WordmarkBounds(left: 0, top: 0, width: 0.5, height: 1))
        #expect(analysis.opticalAspect == 1)
    }
}

struct ArtworkRetryTests {
    @Test func threeRetriesSpreadByIdentity() {
        #expect(ArtworkRetry.delay(attempt: 0, identity: "abc") == .milliseconds(2354))
        #expect(ArtworkRetry.delay(attempt: 1, identity: "abc") == .milliseconds(6354))
        #expect(ArtworkRetry.delay(attempt: 2, identity: "abc") == .milliseconds(15354))
        #expect(ArtworkRetry.delay(attempt: 3, identity: "abc") == nil)
    }
}

struct HeroPresentationTests {
    @Test func typeTwoGenresAndRating() {
        let show = MediaItem(id: "s", kind: .series, name: "Show", officialRating: " TV-14 ", genres: ["Drama", " Drama", "Comedy", "Crime"])
        #expect(HeroPresentation.metadata(for: show) == ["TV show", "Drama", "Comedy", "TV-14"])
        #expect(HeroPresentation.metadata(for: show, rating: false) == ["TV show", "Drama", "Comedy"])
        let movie = MediaItem(id: "m", kind: .movie, name: "Movie")
        #expect(HeroPresentation.metadata(for: movie) == ["Movie"])
    }
}

struct ArtworkSizeTests {
    @Test(arguments: [(0.0, 240), (240.0, 240), (241.0, 360), (432.0, 480), (3000.0, 3840), (9000.0, 3840), (Double.nan, 240)])
    func roundsUpToATier(pixels: Double, tier: Int) {
        #expect(ArtworkSize.tier(forPixels: pixels) == tier)
    }
}

@Suite struct TimeLeftTests {
    @Test func minutesOnly() {
        #expect(TimeLeft.format(minutes: 42) == ("42m left", "42 minutes left"))
        #expect(TimeLeft.format(minutes: 1).spoken == "1 minute left")
    }

    @Test func hoursAndMinutes() {
        #expect(TimeLeft.format(minutes: 65) == ("1h 5m left", "1 hour 5 minutes left"))
        #expect(TimeLeft.format(minutes: 120) == ("2h left", "2 hours left"))
    }

    @Test func negativeIsZero() {
        #expect(TimeLeft.format(minutes: -3) == ("0m left", "0 minutes left"))
    }
}
