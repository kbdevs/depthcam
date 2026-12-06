import XCTest

/// Walks the app through every state and attaches a screenshot of each, for visual QA.
/// Run: xcodebuild test -scheme DepthLens -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
/// then export with: xcrun xcresulttool export attachments --path <result>.xcresult --output-path <dir>
final class DepthLensQATests: XCTestCase {
    @MainActor
    func testEveryState() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["Try an example"].waitForExistence(timeout: 30))
        shot("01 welcome")

        app.buttons["Try an example"].tap()
        if app.staticTexts["Finding what's near and far"].waitForExistence(timeout: 20) {
            shot("02 finding depth")
        }
        let save = app.buttons["Save to Photos"]
        XCTAssertTrue(save.waitForExistence(timeout: 240))
        waitUntilEnabled(save, timeout: 240)
        settle(2)
        shot("03 editor")

        let photo = app.otherElements["Photo"]
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.62)).tap()
        settle(3)
        shot("04 focus moved")

        let dial = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Background blur' AND value BEGINSWITH 'f/'")).firstMatch
        if dial.exists {
            // Drag the ruler right: toward Less.
            dial.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: dial.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)))
            settle(3)
            shot("05 less blur")
            dial.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: dial.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.5)))
            settle(2)
        } else {
            XCTFail("Blur dial not found")
        }

        for look in ["Soft glow", "Swirl", "Night lights"] {
            let card = app.buttons[look]
            if !card.isHittable { app.scrollViews.element(boundBy: 0).swipeLeft() }
            if card.waitForExistence(timeout: 5) {
                card.tap()
                waitUntilEnabled(save, timeout: 120)
                settle(3)
                shot("06 look \(look)")
            }
        }

        app.buttons["Portrait"].firstMatch.tap()
        waitUntilEnabled(save, timeout: 120)

        // All lenses.
        let all = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'All ' AND label ENDSWITH ' lenses'")).firstMatch
        if !all.isHittable { for _ in 0..<3 { app.scrollViews.element(boundBy: 0).swipeLeft() } }
        all.tap()
        settle(2)
        shot("07 all lenses")
        app.swipeUp()
        settle(1)
        shot("08 all lenses scrolled")
        let lens = app.buttons["Canon EF 50mm f/1.0L USM"]
        if lens.waitForExistence(timeout: 5) {
            lens.tap()
            waitUntilEnabled(save, timeout: 120)
            settle(3)
            shot("09 catalogue lens chosen")
        } else {
            app.buttons["Done"].firstMatch.tap()
        }

        // Real lens profile.
        let profile = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'About the real lens'")).firstMatch
        if profile.waitForExistence(timeout: 5) {
            profile.tap()
            settle(4)
            shot("10 lens profile")
            app.swipeDown(velocity: .fast)
            settle(2)
        }

        // Menu, depth map, zoom, help.
        app.buttons["More options"].tap()
        settle(1)
        shot("11 menu")
        app.buttons["Show depth map"].tap()
        settle(2)
        shot("12 depth map")
        app.buttons["More options"].tap()
        app.buttons["Hide depth map"].tap()
        settle(1)

        app.buttons["More options"].tap()
        let zoom = app.switches["Zoom like the real lens"].exists ? app.switches["Zoom like the real lens"] : app.buttons["Zoom like the real lens"]
        zoom.tap()
        waitUntilEnabled(save, timeout: 120)
        settle(3)
        shot("13 zoom like the lens")
        app.buttons["More options"].tap()
        let unzoom = app.switches["Zoom like the real lens"].exists ? app.switches["Zoom like the real lens"] : app.buttons["Zoom like the real lens"]
        unzoom.tap()
        waitUntilEnabled(save, timeout: 120)

        app.buttons["More options"].tap()
        app.buttons["How it works"].tap()
        settle(2)
        shot("14 help")
        app.swipeUp()
        settle(1)
        shot("15 help scrolled")
        app.buttons["Done"].firstMatch.tap()
        settle(1)

        #if targetEnvironment(simulator)
        // Save, allowing photo access when asked. Skipped on a real phone so the test does not
        // add pictures to the owner's photo library.
        addUIInterruptionMonitor(withDescription: "Photos") { alert in
            for title in ["Allow", "Allow Full Access", "OK"] where alert.buttons[title].exists {
                alert.buttons[title].tap()
                return true
            }
            return false
        }
        save.tap()
        app.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for title in ["Allow", "Allow Full Access", "OK"] where springboard.buttons[title].waitForExistence(timeout: 3) {
            springboard.buttons[title].tap()
            break
        }
        if app.buttons["Saved to Photos"].waitForExistence(timeout: 60) {
            shot("16 saved")
        } else {
            shot("16 after save")
        }
        #endif
    }

    /// One screenshot of each editor layout with the example photo, for comparing them.
    @MainActor
    func testLayouts() throws {
        continueAfterFailure = true
        for style in ["ring", "rangefinder"] {
            let app = XCUIApplication()
            app.launchArguments = ["-editorStyle", style, "-hasSetFocus", "YES"]
            app.launch()
            XCTAssertTrue(app.buttons["Try an example"].waitForExistence(timeout: 30))
            app.buttons["Try an example"].tap()
            let save = app.buttons["Save to Photos"]
            XCTAssertTrue(save.waitForExistence(timeout: 240), "\(style): no save control")
            waitUntilEnabled(save, timeout: 240)
            settle(2)
            shot("layout \(style)")
            app.terminate()
        }
    }

    // MARK: - Helpers

    @MainActor
    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    @MainActor
    private func waitUntilEnabled(_ element: XCUIElement, timeout: TimeInterval) {
        let predicate = NSPredicate(format: "exists == true AND isEnabled == true")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        _ = XCTWaiter.wait(for: [expectation], timeout: timeout)
    }
}
