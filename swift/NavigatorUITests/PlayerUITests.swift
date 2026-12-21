import XCTest

/// Player checks that need real touches in landscape, where Maestro's swipe
/// misses on iOS. Sign in first (`apple/maestro/sign-in-demo.yaml`); each
/// test starts on Home and plays the first hero title. Run while recording
/// video or taking simulator screenshots to see the scrub preview.
final class PlayerUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// The elapsed clock advances, a hold on the timeline shows the scrub
    /// preview, and releasing seeks to the finger.
    @MainActor
    func testClockAdvancesAndScrubSeeks() throws {
        let app = openPlayer()
        let first = try elapsed(app)
        sleep(4)
        let second = try elapsed(app)
        XCTAssertNotEqual(first, second, "The clock did not advance.")

        // Pause first: paused chrome does not auto-hide under the finger.
        showChrome(app)
        element(app, "player-play-pause").tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'player-play-pause' AND label == 'Play'")).firstMatch.waitForExistence(timeout: 3))
        let paused = try elapsed(app)
        let timeline = element(app, "player-timeline")
        let start = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))
        let end = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5))
        // Hold long enough for a screenshot of the preview from outside.
        start.press(forDuration: 0.4, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 4)
        sleep(1)
        let after = try elapsed(app)
        print("elapsed before scrub:", paused, "after:", after)
        XCTAssertGreaterThan(abs(seconds(after) - seconds(paused)), 60, "The drag did not seek.")
        element(app, "player-play-pause").tap()
    }

    /// Seeks past the 5% Jellyfin needs before it keeps a resume point, then
    /// closes and goes back to Home. The player reports the stop and
    /// reloads Home, so Continue Watching shows. Check the server's resume
    /// list for the item afterwards.
    @MainActor
    func testSeekThenCloseReportsProgress() throws {
        let app = openPlayer()
        showChrome(app)
        element(app, "player-play-pause").tap()
        let timeline = element(app, "player-timeline")
        let start = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        let middle = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.3, thenDragTo: middle, withVelocity: .fast, thenHoldForDuration: 0.5)
        sleep(2)
        print("elapsed before close:", try elapsed(app))
        showChrome(app)
        element(app, "player-close").tap()
        XCTAssertTrue(element(app, "player").waitForNonExistence(timeout: 10), "The player did not close.")
        // Closing returns to the title page the player opened from.
        XCTAssertTrue(element(app, "title-play").waitForExistence(timeout: 10), "Closing did not return to the title page.")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element(app, "rail-continue").waitForExistence(timeout: 30), "Home did not show Continue Watching.")
    }

    /// Plays any item by ID, for titles that are not on Home. Set
    /// `TEST_RUNNER_NAV_PLAY_ITEM` (and optionally `TEST_RUNNER_NAV_PLAY_SOURCE`
    /// for one version) when running xcodebuild; skipped otherwise. Debug
    /// builds open the player from the launch arguments once signed in.
    ///
    /// The test opens the tracks drawer, scrubs far from the playhead and
    /// checks the seek, and opens the chapters drawer when the title has
    /// chapters, saving a screenshot at each step. Take simulator screenshots
    /// during the four-second hold to see the scrub preview. With
    /// `TEST_RUNNER_NAV_SUBTITLE_ROW` set to a drawer row (such as
    /// `playback-subtitle-select-1`), it picks that subtitle track and waits
    /// up to two minutes for a cue to draw; set
    /// `TEST_RUNNER_NAV_SUBTITLE_KIND=bitmap` for picture subtitles. With
    /// `TEST_RUNNER_NAV_SECOND_SUBTITLE_ROW` set to a Second subtitles row
    /// (such as `playback-second-subtitle-select-first`), it also picks that
    /// track and waits for the second line to draw.
    @MainActor
    func testPlaysRequestedItem() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let id = environment["NAV_PLAY_ITEM"], !id.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_NAV_PLAY_ITEM to an item ID.")
        }
        let app = XCUIApplication()
        app.launchArguments += ["-NavigatorPlayItemID", id]
        if let source = environment["NAV_PLAY_SOURCE"], !source.isEmpty {
            app.launchArguments += ["-NavigatorPlayMediaSourceID", source]
        }
        app.launch()
        XCTAssertTrue(element(app, "player").waitForExistence(timeout: 30), "The player did not open.")
        XCTAssertTrue(element(app, "player-first-frame").waitForExistence(timeout: 120), "The first frame never arrived.")
        XCTAssertTrue(element(app, "player-progressed").waitForExistence(timeout: 60), "The clock did not advance.")
        attachScreenshot("playing")

        showChrome(app)
        attachScreenshot("chrome")
        element(app, "player-tracks").tap()
        XCTAssertTrue(element(app, "player-drawer-tracks").waitForExistence(timeout: 3))
        XCTAssertTrue(element(app, "playback-audio-active").exists)
        attachScreenshot("drawer")
        let subtitleRow = environment["NAV_SUBTITLE_ROW"] ?? ""
        if !subtitleRow.isEmpty {
            element(app, subtitleRow).tap()
            XCTAssertTrue(element(app, "playback-subtitle-active").waitForExistence(timeout: 3))
        }
        let secondRow = environment["NAV_SECOND_SUBTITLE_ROW"] ?? ""
        if !secondRow.isEmpty {
            element(app, secondRow).tap()
            XCTAssertTrue(element(app, "playback-second-subtitle-active").waitForExistence(timeout: 3))
            attachScreenshot("second-subtitle-drawer")
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        XCTAssertTrue(element(app, "player-drawer-tracks").waitForNonExistence(timeout: 3))
        if !subtitleRow.isEmpty {
            let cue = element(app, environment["NAV_SUBTITLE_KIND"] == "bitmap" ? "player-subtitle-bitmap" : "player-subtitle")
            XCTAssertTrue(cue.waitForExistence(timeout: 120), "No subtitle drew for \(subtitleRow).")
            attachScreenshot("subtitle")
        }
        if !secondRow.isEmpty {
            XCTAssertTrue(element(app, "player-subtitle-secondary").waitForExistence(timeout: 120), "No second subtitle drew for \(secondRow).")
            attachScreenshot("second-subtitle")
        }

        // Scrub far from the playhead. The preview comes from the origin.
        showChrome(app)
        element(app, "player-play-pause").tap()
        let before = try elapsed(app)
        let timeline = element(app, "player-timeline")
        let start = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
        let end = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        start.press(forDuration: 0.3, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 4)
        sleep(1)
        let after = try elapsed(app)
        print("elapsed before scrub:", before, "after:", after)
        XCTAssertGreaterThan(abs(seconds(after) - seconds(before)), 60, "The drag did not seek.")
        attachScreenshot("scrubbed")

        // Chapter images load in the background after the first frame.
        showChrome(app)
        let chapters = element(app, "player-chapters")
        if chapters.exists {
            chapters.tap()
            XCTAssertTrue(element(app, "player-drawer-chapters").waitForExistence(timeout: 3))
            sleep(5)
            attachScreenshot("chapters")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        }
    }

    /// The Audio & subtitles drawer opens from its button and closes from
    /// the backdrop.
    @MainActor
    func testTracksDrawerOpensAndCloses() throws {
        let app = openPlayer()
        showChrome(app)
        element(app, "player-tracks").tap()
        XCTAssertTrue(element(app, "player-drawer-tracks").waitForExistence(timeout: 3))
        XCTAssertTrue(element(app, "playback-audio-active").exists)
        sleep(3)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        sleep(1)
        XCTAssertFalse(element(app, "player-drawer-tracks").exists)
    }

    // MARK: Helpers

    @MainActor
    private func openPlayer() -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(element(app, "home-hero").waitForExistence(timeout: 30), "Sign in first; this test starts on Home.")
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'hero-view-'")).firstMatch.tap()
        let play = element(app, "title-play")
        XCTAssertTrue(play.waitForExistence(timeout: 15))
        sleep(1)
        play.tap()
        // The shared demo server is sometimes slow to start a stream.
        XCTAssertTrue(element(app, "player-first-frame").waitForExistence(timeout: 90), "The first frame never arrived.")
        XCTAssertTrue(element(app, "player-progressed").waitForExistence(timeout: 60), "The clock did not advance.")
        return app
    }

    /// Shows the chrome with a fresh five seconds before it auto-hides: a
    /// tap hides visible chrome and the next tap shows it again. The taps go
    /// between the top bar and the transport row, where no control sits.
    /// Hidden controls stay in the tree, so the marker tells the state.
    @MainActor
    private func showChrome(_ app: XCUIApplication) {
        let shown = element(app, "player-chrome-visible")
        let spot = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        if shown.exists {
            spot.tap()
            XCTAssertTrue(shown.waitForNonExistence(timeout: 2), "The chrome did not hide on a tap.")
        }
        spot.tap()
        XCTAssertTrue(shown.waitForExistence(timeout: 3), "The chrome did not show on a tap.")
    }

    @MainActor
    private func elapsed(_ app: XCUIApplication) throws -> String {
        let label = element(app, "player-elapsed").label
        XCTAssertFalse(label.isEmpty)
        return label
    }

    /// Seconds in a spoken clock such as "Elapsed 1 hour, 2 minutes, 3 seconds".
    private func seconds(_ label: String) -> Int {
        var total = 0
        let words = label.replacingOccurrences(of: ",", with: "").split(separator: " ")
        for (index, word) in words.enumerated() where index > 0 {
            guard let value = Int(words[index - 1]) else { continue }
            if word.hasPrefix("hour") { total += value * 3600 }
            if word.hasPrefix("minute") { total += value * 60 }
            if word.hasPrefix("second") { total += value }
        }
        return total
    }

    @MainActor
    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier]
    }
}
