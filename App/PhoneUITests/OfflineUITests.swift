import XCTest

/// The app the way someone on a plane meets it: signed in to a stand-in Churn
/// on this machine whose connection the test takes away and gives back.
/// Each test has its own server, sign-in, settings and saved titles.
@MainActor
final class OfflineUITests: XCTestCase {
    private var churn: StandInChurn!
    private var app: XCUIApplication!
    private var pictures = 0

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var device: String { isPad ? "iPad" : "iPhone" }

    override func setUp() async throws { continueAfterFailure = false }

    override func tearDown() async throws {
        if let app {
            app.terminate()
            // Opened once more, it removes what it kept for this test.
            app.launchEnvironment["CHURN_TEST_OVER"] = "1"
            app.launch()
            app.terminate()
        }
        churn?.stop()
    }

    // MARK: The trips

    /// Boarded with nothing saved, then with a movie saved, then landed.
    func testOpeningWithNoConnection() throws {
        try signIn()
        churn.connection(.none)
        reopen()
        let nothing = app.staticTexts["You're Offline"].firstMatch
        XCTAssertTrue(nothing.waitForExistence(timeout: 15), app.debugDescription)
        let advice = text(containing: "download movies and episodes")
        XCTAssertTrue(advice.exists)
        // It was once squeezed to a letter on each line.
        XCTAssertGreaterThan(advice.frame.width, 200)
        picture("nothing saved")

        churn.connection(.good)
        XCTAssertTrue(app.staticTexts["Continue Watching"].waitForExistence(timeout: 20), "Comes back by itself")
        XCTAssertFalse(app.staticTexts["You're offline"].exists)
        saveAMovie()

        churn.connection(.none)
        reopen()
        XCTAssertTrue(app.staticTexts["On This \(device)"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.staticTexts["You're offline"].exists)
        picture("opening offline")
        app.buttons["Paddington 2"].firstMatch.tap()
        XCTAssertTrue(TestMovie.isOnScreen(), "The saved movie's picture never came: \(app.debugDescription)")
        picture("saved movie playing")

        reopen()
        XCTAssertTrue(app.staticTexts["You're offline"].waitForExistence(timeout: 15))
        churn.connection(.good)
        XCTAssertTrue(app.staticTexts["Continue Watching"].waitForExistence(timeout: 15), "Landed")
        XCTAssertFalse(app.staticTexts["You're offline"].exists)
        picture("landed")
    }

    /// The connection goes while the app is open.
    func testLosingTheConnection() throws {
        try signIn()
        saveAMovie()
        churn.connection(.none)
        XCTAssertTrue(app.staticTexts["You're offline"].waitForExistence(timeout: 40), app.debugDescription)
        let saved = app.staticTexts["On This \(device)"]
        XCTAssertTrue(saved.exists)
        // Still there, below what's saved.
        XCTAssertLessThan(saved.frame.minY, app.staticTexts["Continue Watching"].frame.minY)
        picture("lost home")

        app.buttons.matching(NSPredicate(format: "label == 'Arrival' AND value == '2016'")).firstMatch.tap()
        button(startingWith: "Resume").tap()
        let alert = app.alerts["You're Offline"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(alert.staticTexts["Arrival isn't saved on this \(device), so it needs a connection."].exists, alert.debugDescription)
        picture("play something not saved")
        alert.buttons["See What's on This \(device)"].tap()
        XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Paddington 2"].waitForExistence(timeout: 5))
        picture("what's saved")

        app.segmentedControls.firstMatch.buttons["On Its Way"].tap()
        XCTAssertTrue(text(containing: "what's on its way needs a connection").waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Find Something New"].exists)
        picture("on its way")

        openTab("Discover")
        XCTAssertTrue(text(containing: "something new needs a connection").waitForExistence(timeout: 5))
        picture("discover")

        openTab("Search")
        XCTAssertTrue(text(containing: "Search needs a connection").waitForExistence(timeout: 5))
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("dune")
        XCTAssertTrue(text(containing: "Search needs a connection").waitForExistence(timeout: 5))
        picture("search")
    }

    /// Wi-Fi that takes every request and answers none.
    func testWiFiThatGoesNowhere() throws {
        try signIn()
        saveAMovie()
        churn.connection(.silent)
        reopen()
        // Four seconds of looking, and the app's own start.
        XCTAssertTrue(app.staticTexts["On This \(device)"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(text(containing: "Looking for Churn").waitForNonExistence(timeout: 5))
        picture("opened on bad wifi")

        churn.connection(.good)
        reopen()
        XCTAssertTrue(app.staticTexts["Continue Watching"].waitForExistence(timeout: 20))
        app.buttons.matching(NSPredicate(format: "label == 'Arrival' AND value == '2016'")).firstMatch.tap()
        let resume = button(startingWith: "Resume")
        // Refused before the player is even on screen.
        churn.connection(.none)
        resume.tap()
        XCTAssertTrue(app.alerts["You're Offline"].waitForExistence(timeout: 20), app.debugDescription)
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(resume.isHittable, "No black player is left behind")

        churn.connection(.good)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["You're offline"].waitForNonExistence(timeout: 15))
        // Home moves up once more when its library is back.
        XCTAssertTrue(app.staticTexts["On This \(device)"].waitForNonExistence(timeout: 15))
        app.buttons.matching(NSPredicate(format: "label == 'Arrival' AND value == '2016'")).firstMatch.tap()
        XCTAssertTrue(resume.waitForExistence(timeout: 10))
        churn.connection(.silent)
        resume.tap()
        XCTAssertTrue(app.alerts["You're Offline"].waitForExistence(timeout: 20), app.debugDescription)
        picture("play on bad wifi")
        app.alerts.buttons["OK"].tap()

        // Tapped again, Play shows it was heard while it asks once more. Just
        // after a question went unanswered it says so at once instead.
        let asking = app.buttons.matching(NSPredicate(format: "value == 'Checking the connection'")).firstMatch
        var showed = false
        for _ in 0..<12 where !showed {
            resume.tap()
            showed = asking.waitForExistence(timeout: 2)
            if showed { picture("finding out") }
            XCTAssertTrue(app.alerts["You're Offline"].waitForExistence(timeout: 20), app.debugDescription)
            app.alerts.buttons["OK"].tap()
        }
        XCTAssertTrue(showed, "Nothing showed while Play asked Churn again")
        XCTAssertFalse(asking.exists)
    }

    /// A page opened while Churn is down fills in when it's back, untouched.
    func testAPageThatFailedFillsInByItself() throws {
        try signIn()
        // A show's page forgets its trouble as soon as it asks again.
        let show = app.buttons.matching(NSPredicate(format: "label == 'The Bear' AND value == '2022'")).firstMatch
        for _ in 0..<4 where !show.isHittable { app.swipeUp() }
        churn.connection(.down)
        show.tap()
        let season = app.buttons["Season"]
        XCTAssertFalse(season.waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Churn isn't answering right now."].exists, app.debugDescription)
        picture("show with churn down")
        churn.connection(.good)
        XCTAssertTrue(season.waitForExistence(timeout: 20), app.debugDescription)
        picture("show with churn back")
        app.navigationBars.buttons.firstMatch.tap()

        openTab("Discover")
        let learn = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Learn Something'")).firstMatch
        XCTAssertTrue(learn.waitForExistence(timeout: 20), app.debugDescription)
        churn.connection(.down)
        learn.tap()
        XCTAssertTrue(app.navigationBars["Learn Something"].waitForExistence(timeout: 10))
        let row = app.staticTexts["Popular documentaries"]
        XCTAssertFalse(row.waitForExistence(timeout: 6))
        picture("churn down")
        churn.connection(.good)
        XCTAssertTrue(row.waitForExistence(timeout: 20), app.debugDescription)
        picture("churn back")
    }

    // MARK: Steps

    private func signIn() throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "GreenMovie", withExtension: "mp4"))
        // Real posters, for pictures to show someone, come from the internet.
        churn = try StandInChurn(movie: Data(contentsOf: file),
                                 artwork: ProcessInfo.processInfo.environment["CHURN_ARTWORK"] == "1")
        let listening = expectation(for: NSPredicate { [churn] _, _ in churn?.address != nil }, evaluatedWith: nil)
        wait(for: [listening], timeout: 10)
        app = XCUIApplication()
        app.launchEnvironment["CHURN_DEMO"] = "0"
        app.launchEnvironment["CHURN_TEST_HOME"] = UUID().uuidString
        // Only ever this test's own server: a household's real Churn answers to "churn" on its network.
        app.launchEnvironment["CHURN_NO_TAILNET"] = "1"
        app.launchArguments = ["-serverAddress", try XCTUnwrap(churn.address).absoluteString]
        app.launch()
        let button = app.buttons["Sign In with Passkey"]
        XCTAssertTrue(button.waitForExistence(timeout: 40), app.debugDescription)
        // Stops here if not: only this test's own server may be signed in to.
        XCTAssertTrue(app.staticTexts["127.0.0.1"].exists, "Not at the test's own server: \(app.debugDescription)")
        // A first tap may only skip the opening animation. The stand-in then
        // approves at once, which closes the system's own question by itself.
        let deadline = Date.now + 30
        while !churn.asked.contains("POST tv/pair/start"), .now < deadline {
            button.tap()
            _ = button.waitForNonExistence(timeout: 4)
        }
        XCTAssertTrue(app.staticTexts["Continue Watching"].waitForExistence(timeout: 30), "Asked: \(churn.asked)")
        // The system's question closes a moment later; a tap before then is stopped by it.
        let question = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        XCTAssertTrue(question.waitForNonExistence(timeout: 10), question.debugDescription)
    }

    private func reopen() {
        app.terminate()
        app.launch()
    }

    private func saveAMovie() {
        app.buttons.matching(NSPredicate(format: "label == 'Paddington 2' AND value == '2017'")).firstMatch.tap()
        let download = app.buttons["Download"].firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 10))
        download.tap()
        XCTAssertTrue(app.buttons["Downloaded"].firstMatch.waitForExistence(timeout: 40), app.debugDescription)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Continue Watching"].waitForExistence(timeout: 10))
    }

    private func openTab(_ name: String) {
        // The iPad's floating tab buttons aren't inside an accessibility tab bar.
        let tab = isPad ? app.buttons[name].firstMatch : app.tabBars.buttons[name]
        XCTAssertTrue(tab.waitForExistence(timeout: 5), app.debugDescription)
        tab.tap()
    }

    private func button(startingWith label: String) -> XCUIElement {
        let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), app.debugDescription)
        return button
    }

    private func text(containing words: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    private func picture(_ name: String) {
        pictures += 1
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = String(format: "%02d %@", pictures, name)
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
