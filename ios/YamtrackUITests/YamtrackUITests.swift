import XCTest

/// End-to-end checks against a local Yamtrack + API sidecar.
/// Configure with env vars YT_SERVER, YT_USER, YT_PASS, YT_SHOTS (screenshot dir).
final class YamtrackUITests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        continueAfterFailure = false
    }

    private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        if let dir = env["YT_SHOTS"] {
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
        let att = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        att.name = name
        att.lifetime = .keepAlways
        add(att)
    }

    private func allowNotificationsIfAsked(timeout: TimeInterval = 8) {
        let allow = springboard.buttons["Allow"]
        if allow.waitForExistence(timeout: timeout) { allow.tap() }
    }

    func testSignInScheduleAndReceiveAlert() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ytResetState", "1"]
        app.launch()

        // Sign in by typing like a user would.
        let address = app.textFields["Yamtrack address, e.g. yamtrack.example.com"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        shot("01-login")
        address.tap()
        address.typeText(env["YT_SERVER"] ?? "http://127.0.0.1:8001")
        let user = app.textFields["Username"]
        user.tap()
        user.typeText(env["YT_USER"] ?? "tester")
        let pass = app.secureTextFields["Password"]
        pass.tap()
        pass.typeText(env["YT_PASS"] ?? "tester-pass-123")
        app.buttons["Sign In"].tap()

        allowNotificationsIfAsked()
        XCTAssertTrue(app.staticTexts["Up Next"].waitForExistence(timeout: 20))
        sleep(3)
        shot("02-home")

        // Alerts screen shows what's scheduled.
        app.tabBars.buttons["More"].tap()
        app.staticTexts["New Episode Alerts"].tap()
        allowNotificationsIfAsked(timeout: 3)
        let scheduledHeader = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'Scheduled ('")).firstMatch
        sleep(4)
        var found = scheduledHeader.exists
        for _ in 0..<6 where !found {
            app.swipeUp()
            found = scheduledHeader.waitForExistence(timeout: 2)
        }
        sleep(2)
        shot("03-alerts")
        if !found, let dir = env["YT_SHOTS"] {
            try? app.debugDescription.write(toFile: dir + "/tree.txt", atomically: true, encoding: .utf8)
        }
        XCTAssertTrue(found)
        XCTAssertFalse(scheduledHeader.label.lowercased().contains("scheduled (0)"), "Expected scheduled alerts")

        // Background the app and wait for the planted episode alert to fire.
        if let waitFor = env["YT_EXPECT_ALERT"] {
            XCUIDevice.shared.press(.home)
            let match = springboard.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS[c] %@", waitFor)).firstMatch
            let seconds = Double(env["YT_ALERT_WAIT"] ?? "200") ?? 200
            let deadline = Date().addingTimeInterval(seconds)
            var seen = false
            while Date() < deadline && !seen {
                if match.exists {
                    seen = true
                    print("ALERT_FIRED_AT \(Date().timeIntervalSince1970) label=\(match.label)")
                    shot("04-banner")
                    break
                }
                usleep(250_000)
            }
            if !seen {
                // Banner may have been missed; look in Notification Center.
                let start = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.005))
                start.press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.6)))
                seen = match.waitForExistence(timeout: 5)
                shot("04-notification-center")
                if let dir = env["YT_SHOTS"] {
                    try? springboard.debugDescription.write(toFile: dir + "/springboard.txt", atomically: true, encoding: .utf8)
                }
            }
            XCTAssertTrue(seen, "Alert '\(waitFor)' did not fire")
        }
    }

    func testTrackingFlows() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ytServer", env["YT_SERVER"] ?? "http://127.0.0.1:8001",
                               "-ytUser", env["YT_USER"] ?? "tester", "-ytPass", env["YT_PASS"] ?? "tester-pass-123",
                               "-ytNoNotifPrompt", "1"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Up Next"].waitForExistence(timeout: 20))
        sleep(2)

        // Quick +1 from Up Next shows a confirmation toast.
        let plus = app.buttons["Mark next episode watched"].firstMatch
        XCTAssertTrue(plus.waitForExistence(timeout: 10))
        plus.tap()
        let toast = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Watched '")).firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 15), "No 'Watched' toast after +1")
        shot("10-plus-one")

        // Open a season from Continue Watching and toggle an episode.
        app.staticTexts["The Last of Us"].firstMatch.tap()
        let watchButton = app.buttons["Mark watched"].firstMatch
        XCTAssertTrue(watchButton.waitForExistence(timeout: 15))
        let before = app.buttons.matching(identifier: "Mark unwatched").count
        watchButton.tap()
        sleep(4)
        let after = app.buttons.matching(identifier: "Mark unwatched").count
        shot("11-season")
        XCTAssertGreaterThan(after, before, "Episode didn't flip to watched")
        // Undo it again.
        app.buttons.matching(identifier: "Mark unwatched").allElementsBoundByIndex.last?.tap()
        sleep(4)

        // Search and add a movie to Planning from its detail page.
        app.tabBars.buttons["Search"].tap()
        app.buttons["Movies"].firstMatch.tap()
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("Interstellar\n")
        let result = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Interstellar'")).firstMatch
        let gotResult = result.waitForExistence(timeout: 20)
        shot("12-search")
        if !gotResult, let dir = env["YT_SHOTS"] {
            try? app.debugDescription.write(toFile: dir + "/search-tree.txt", atomically: true, encoding: .utf8)
        }
        XCTAssertTrue(gotResult)
        result.tap()
        let planning = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Planning'")).firstMatch
        if planning.waitForExistence(timeout: 15) {
            planning.tap()
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Added as'")).firstMatch.waitForExistence(timeout: 15))
        }
        sleep(3)
        shot("13-movie")
    }

    /// Upcoming episode -> episode page -> season -> show, and back to the episode.
    func testEpisodeNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ytResetState", "1",
                               "-ytServer", env["YT_SERVER"] ?? "http://127.0.0.1:8001",
                               "-ytUser", env["YT_USER"] ?? "tester", "-ytPass", env["YT_PASS"] ?? "tester-pass-123",
                               "-ytNoNotifPrompt", "1"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Up Next"].waitForExistence(timeout: 25))

        let show = env["YT_NAV_SHOW"] ?? "The Gilded Age"
        let season = Int(env["YT_NAV_SEASON"] ?? "4") ?? 4
        let ep = Int(env["YT_NAV_EPISODE"] ?? "8") ?? 8
        let code = "S\(season) · E\(ep)"

        // 1. Airing Soon card opens the EPISODE page.
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", code)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "Airing Soon card missing")
        card.tap()
        XCTAssertTrue(app.staticTexts[code].waitForExistence(timeout: 20), "Episode page didn't open")
        XCTAssertTrue(app.buttons["Mark Watched"].waitForExistence(timeout: 5))
        sleep(2)
        shot("20-episode")

        // 2. Next / previous episode.
        let next = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Next'")).firstMatch
        if next.waitForExistence(timeout: 5) {
            next.tap()
            XCTAssertTrue(app.staticTexts["S\(season) · E\(ep + 1)"].waitForExistence(timeout: 10), "Next episode didn't open")
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Previous'")).firstMatch.tap()
            XCTAssertTrue(app.staticTexts[code].waitForExistence(timeout: 10))
        }

        // 3. Episode -> season via the breadcrumb.
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Season \(season)")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Episodes"].waitForExistence(timeout: 20), "Season page didn't open")
        sleep(2)
        shot("21-season")

        // 4. Season -> show via the show name in the header.
        let showLink = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", show)).firstMatch
        XCTAssertTrue(showLink.waitForExistence(timeout: 10), "Show link missing on season page")
        showLink.tap()
        XCTAssertTrue(app.staticTexts["Seasons"].waitForExistence(timeout: 20), "Show page didn't open")
        sleep(2)
        shot("22-show")

        // 5. Back to the season, then tap E7's row: returns to the existing
        //    episode page instead of stacking a duplicate.
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Episodes"].waitForExistence(timeout: 10))
        let row = app.staticTexts.matching(NSPredicate(format: "label == %@", "E\(ep)")).firstMatch
        for _ in 0..<12 where !row.isHittable { app.swipeUp() }
        row.tap()
        XCTAssertTrue(app.staticTexts[code].waitForExistence(timeout: 10))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Up Next"].waitForExistence(timeout: 10), "Expected to pop straight back to Up Next")
    }
}
