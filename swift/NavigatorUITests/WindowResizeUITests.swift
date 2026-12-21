import XCTest

/// Layout checks that need the system window chrome. Run on an iPad simulator
/// with Settings > Multitasking & Gestures set to Windowed Apps or Stage
/// Manager, while recording video, then inspect the frames.
final class WindowResizeUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// Drags the window's bottom-trailing resize grabber inward, holds, then
    /// drags it back. Asserts that Home is still laid out at each size.
    @MainActor
    func testHomeFollowsWindowResize() throws {
        let app = launchOnHome()
        let full = app.windows.firstMatch.frame
        print("window before:", full)

        let small = resize(app, from: full, to: CGSize(width: full.width * 0.6, height: full.height * 0.7))
        print("window after shrink:", small)
        XCTAssertLessThan(small.width, full.width - 100, "The window did not shrink.")
        XCTAssertTrue(app.descendants(matching: .any)["home-hero"].exists)

        let grown = resize(app, from: small, to: CGSize(width: full.width + 6, height: full.height + 6))
        print("window after grow:", grown)
        XCTAssertTrue(app.descendants(matching: .any)["home-hero"].exists)
    }

    /// Pages the hero to the third title, then shrinks and grows the window.
    /// The same title must stay selected and whole at every size.
    @MainActor
    func testHeroPageSurvivesWindowResize() throws {
        let app = launchOnHome()
        let hero = app.descendants(matching: .any)["home-hero"]
        hero.swipeLeft()
        sleep(1)
        hero.swipeLeft()
        sleep(1)

        let full = app.windows.firstMatch.frame
        let selected = try visibleHeroButton(app, in: full)
        print("selected before:", selected)

        let small = resize(app, from: full, to: CGSize(width: full.width * 0.6, height: full.height * 0.7))
        XCTAssertLessThan(small.width, full.width - 100, "The window did not shrink.")
        XCTAssertEqual(try visibleHeroButton(app, in: small), selected, "The hero changed title on shrink.")

        let grown = resize(app, from: small, to: CGSize(width: full.width + 6, height: full.height + 6))
        XCTAssertEqual(try visibleHeroButton(app, in: grown), selected, "The hero changed title on grow.")
    }

    // MARK: Helpers

    @MainActor
    private func launchOnHome() -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["home-hero"].waitForExistence(timeout: 30), "Sign in first; this test starts on Home.")
        sleep(2)
        return app
    }

    /// Drags the grabber in the window's bottom-trailing corner so the window
    /// ends near `size`, waits for the layout to settle, and returns the new frame.
    @MainActor
    private func resize(_ app: XCUIApplication, from frame: CGRect, to size: CGSize) -> CGRect {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let origin = springboard.coordinate(withNormalizedOffset: .zero)
        let grabber = origin.withOffset(CGVector(dx: frame.maxX - 8, dy: frame.maxY - 8))
        let target = origin.withOffset(CGVector(dx: frame.minX + size.width - 8, dy: frame.minY + size.height - 8))
        grabber.press(forDuration: 0.8, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.5)
        sleep(2)
        return app.windows.firstMatch.frame
    }

    /// The identifier of the one hero View button that lies fully inside the
    /// window. Fails if none or more than one does, which means a slide is cut.
    @MainActor
    private func visibleHeroButton(_ app: XCUIApplication, in window: CGRect) throws -> String {
        let buttons = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'hero-view-'"))
            .allElementsBoundByIndex
        let inside = buttons.filter { button in
            let frame = button.frame
            return !frame.isEmpty && window.insetBy(dx: -1, dy: -1).contains(frame)
        }
        let partial = buttons.filter { button in
            let frame = button.frame
            return !frame.isEmpty && frame.intersects(window) && !window.insetBy(dx: -1, dy: -1).contains(frame)
        }
        XCTAssertEqual(inside.count, 1, "Expected one whole hero slide, found \(inside.map(\.identifier)).")
        XCTAssertTrue(partial.isEmpty, "A hero slide is cut by the window edge: \(partial.map(\.identifier)).")
        return try XCTUnwrap(inside.first?.identifier)
    }
}
