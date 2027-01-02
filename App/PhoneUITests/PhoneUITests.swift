import XCTest

/// The iPhone and iPad app, driven against its demo Churn in memory
/// (CHURN_DEMO=1 in a Debug build). Every launch starts unpaired with a fresh
/// demo library, so the tests share nothing and run in any order, in parallel.
@MainActor
final class PhoneUITests: XCTestCase {
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        // Turning the device waits for the app to settle, which a closing film can hold up for a minute.
        XCUIApplication().terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    // MARK: Signing in

    /// iOS sometimes starts the app itself, without the settings below. It
    /// once found the household's real Churn that way and began signing in.
    func testStartedWithoutItsSettingsItStillUsesTheDemo() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["Sign In with Passkey"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.staticTexts["churn.demo.invalid"].exists, app.debugDescription)
    }

    func testBrowseFromHome() {
        let app = signedIn()
        let movies = app.buttons["Movies"].firstMatch
        XCTAssertTrue(movies.waitForExistence(timeout: 5))
        movies.tap()
        XCTAssertTrue(app.navigationBars["Movies"].waitForExistence(timeout: 5))
        let filter = app.buttons["Sort & Filter"].firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        filter.tap()
        let mine = app.descendants(matching: .any)["Added by Me"].firstMatch
        XCTAssertTrue(mine.waitForExistence(timeout: 5))
        mine.tap()
        XCTAssertTrue(app.staticTexts["1 title"].waitForExistence(timeout: 5))
        let arrival = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Arrival'")).firstMatch
        XCTAssertTrue(arrival.isHittable)
        arrival.tap()
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume'")).firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
    }

    func testSigningInShowsTheLibrary() {
        let app = signedIn()
        XCTAssertTrue(app.staticTexts["Continue Watching"].exists)
        XCTAssertTrue(app.buttons["Paddington 2"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["The Bear"].exists)
    }

    func testSigningOutReturnsToSignIn() {
        let app = signedIn()
        app.buttons["Account"].firstMatch.tap()
        app.buttons["Sign Out"].tap()
        XCTAssertTrue(app.buttons["Sign In with Passkey"].waitForExistence(timeout: 10))
    }

    // MARK: Navigation

    /// The iPhone's tab bar has four tabs. Movies and Shows
    /// belong to the iPad's sidebar (they once leaked into the tab bar).
    func testThePhoneTabBarHasFourTabs() throws {
        try XCTSkipIf(isPad, "The iPad has a sidebar; see testTheIPadSidebarHasTheLibrary.")
        let app = signedIn()
        for tab in ["Home", "Discover", "Downloads", "Search"] {
            XCTAssertTrue(app.tabBars.buttons[tab].exists, "\(tab) is missing from the tab bar")
        }
        XCTAssertFalse(app.tabBars.buttons["On Its Way"].exists)
        XCTAssertFalse(app.tabBars.buttons["Movies"].exists)
        XCTAssertFalse(app.tabBars.buttons["Shows"].exists)
    }

    /// In landscape the iPad shows a sidebar like Apple's TV app, with the
    /// library by kind.
    func testTheIPadSidebarHasTheLibrary() throws {
        try XCTSkipUnless(isPad, "Only the iPad has a sidebar.")
        let app = signedIn(.landscapeLeft)
        // Sidebar items are cells.
        let movies = app.cells["Movies"]
        XCTAssertTrue(movies.waitForExistence(timeout: 5), "No Movies in the sidebar:\n\(app.debugDescription)")
        movies.tap()
        XCTAssertTrue(app.navigationBars["Movies"].waitForExistence(timeout: 5), "Movies didn't open:\n\(app.debugDescription)")
        XCTAssertTrue(app.buttons["Paddington 2, 2017"].firstMatch.waitForExistence(timeout: 5)
                      || app.staticTexts["Paddington 2"].firstMatch.exists)
        app.cells["Shows"].tap()
        XCTAssertTrue(app.navigationBars["Shows"].waitForExistence(timeout: 5))
    }

    func testEveryTabOpens() {
        let app = signedIn()
        openTab("Downloads", in: app)
        XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 5))
        let picker = app.segmentedControls.firstMatch
        XCTAssertTrue(picker.buttons["On Its Way"].isSelected)
        let onDevice = picker.buttons[isPad ? "On This iPad" : "On This iPhone"]
        onDevice.tap()
        XCTAssertTrue(app.staticTexts["No Downloads"].waitForExistence(timeout: 5))
        picker.buttons["On Its Way"].tap()
        XCTAssertFalse(app.staticTexts["No Downloads"].exists)
        openTab("Search", in: app)
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 5))
        openTab("Home", in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 5))
    }

    func testOnItsWayLinkSwitchesFromDeviceDownloadsToTheQueue() throws {
        let app = signedIn()
        openTab("Downloads", in: app)
        let picker = app.segmentedControls.firstMatch
        picker.buttons[isPad ? "On This iPad" : "On This iPhone"].tap()
        XCTAssertTrue(app.staticTexts["No Downloads"].waitForExistence(timeout: 5))

        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "churn://on-its-way")))
        let queue = picker.buttons["On Its Way"]
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: queue)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)
        XCTAssertFalse(app.staticTexts["No Downloads"].exists)
    }

    func testBrowseOpensGenresAndCuratedCollections() {
        let app = signedIn()
        openTab("Discover", in: app)
        let genres = app.buttons["Genres"]
        XCTAssertTrue(genres.waitForExistence(timeout: 10))
        genres.tap()
        let featured = app.buttons["discovery-feature"]
        XCTAssertTrue(featured.waitForExistence(timeout: 10))
        let scienceFiction = app.buttons["Science Fiction"]
        reveal(scienceFiction, in: app)
        scienceFiction.tap()
        XCTAssertTrue(app.navigationBars["Science Fiction"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Dune"].firstMatch.waitForExistence(timeout: 5)
                      || app.buttons["Arrival"].firstMatch.exists)
        app.navigationBars.buttons["Genres"].tap()
        app.navigationBars.buttons["Discover"].tap()

        for (page, title) in [
            ("Best Picture Winners", "Oppenheimer"),
            ("TV Series", "Severance"),
        ] {
            app.buttons[page].tap()
            XCTAssertTrue(app.navigationBars[page].waitForExistence(timeout: 5))
            XCTAssertTrue(featured.waitForExistence(timeout: 10), "\(page) should feature a title")
            XCTAssertEqual(featured.label, "View \(title)")
            if title == "Oppenheimer" {
                featured.tap()
                XCTAssertTrue(app.buttons["Download"].firstMatch.waitForExistence(timeout: 10))
                app.navigationBars.buttons.firstMatch.tap()
            }
            if page == "Best Picture Winners" {
                let earlier = app.buttons["1978–1979"]
                reveal(earlier, in: app)
                earlier.tap()
                let earlierPage = app.navigationBars["1978–1979"]
                XCTAssertTrue(earlierPage.waitForExistence(timeout: 5))
                XCTAssertTrue(featured.waitForExistence(timeout: 10))
                XCTAssertEqual(featured.label, "View Annie Hall")
                earlierPage.buttons.firstMatch.tap()
            }
            app.navigationBars.buttons["Discover"].tap()
        }
    }

    /// Its card on Discover leads to a full page of films, and that page to others.
    func testCultClassicsIsAFullPageThatLeadsOn() {
        let app = signedIn()
        openTab("Discover", in: app)
        XCTAssertTrue(app.buttons["Cult Classics"].waitForExistence(timeout: 10))
        attach(app, "browse-cards")
        app.buttons["Cult Classics"].tap()
        XCTAssertTrue(app.staticTexts["Start Here"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Darker Still"].exists)
        attach(app, "cult-films")
        scrollTo(app.buttons["Giallo"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["Keep Exploring"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Genres"].tap()
        let next = app.buttons["Film noir"].firstMatch
        XCTAssertTrue(app.buttons["Science Fiction"].waitForExistence(timeout: 10))
        attach(app, "genres")
        scrollTo(next, in: app)
        attach(app, "genres-end")
        next.tap()
        XCTAssertTrue(app.staticTexts["Start Here"].waitForExistence(timeout: 10), app.debugDescription)
    }

    /// A day with one event skips the calendar page, and Back is Discover.
    func testTodayInFictionWithOneEventOpensItsMovie() {
        let app = signedIn()
        openTab("Discover", in: app)
        let today = app.buttons["Today in Fiction"]
        XCTAssertTrue(today.waitForExistence(timeout: 10))
        today.tap()
        let movie = app.navigationBars["Dune: Part Two"]
        XCTAssertTrue(movie.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Download"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["Today in Fiction"].exists)
        XCTAssertTrue(app.staticTexts["A made-up event for the demo."].exists, "The calendar's blurb is missing")
        XCTAssertTrue(app.descendants(matching: .any)["Read on ThisDayInFiction"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["Created by Peter Theobald"].firstMatch.exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        movie.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["Genres"].waitForExistence(timeout: 5))
    }

    func testAStoryReadsAndOpensItsMovies() {
        let app = signedIn()
        openTab("Discover", in: app)
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Films Worth Staying In For'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        reveal(card, in: app)
        card.tap()
        XCTAssertTrue(app.staticTexts["A Bear in London"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Never shown"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)

        let link = app.links["Arrival"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5), app.debugDescription)
        link.tap()
        let back = app.navigationBars.buttons["Films Worth Staying In For"]
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Louise Banks"].waitForExistence(timeout: 5), "The link should open Arrival")
        back.tap()

        let movie = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Paddington 2'")).firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 5))
        reveal(movie, in: app)
        movie.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 10))
    }

    func testADirectorsStoryOpensFromTheRowAndThePage() {
        let app = signedIn()
        openTab("Discover", in: app)
        let face = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'Ada Example'")).firstMatch
        XCTAssertTrue(face.waitForExistence(timeout: 10))
        reveal(face, in: app)
        attach(app, "directors-row")
        face.tap()
        XCTAssertTrue(app.staticTexts["A Bear in London"].waitForExistence(timeout: 10))
        app.navigationBars.buttons["Discover"].firstMatch.tap()

        let all = app.buttons["See All Directors"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 10))
        all.tap()
        let last = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Hana Mockup'")).firstMatch
        XCTAssertTrue(app.navigationBars["Directors"].waitForExistence(timeout: 10))
        attach(app, "directors-page")
        reveal(last, in: app)
        last.tap()
        XCTAssertTrue(app.staticTexts["Long takes and short tempers"].waitForExistence(timeout: 10))
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<3 where !element.isHittable { scroll.swipeUp() }
        XCTAssertTrue(element.isHittable)
    }

    // MARK: Titles

    func testAMoviePageOffersPlay() {
        let app = signedIn()
        openPoster("Paddington 2", year: "2017", in: app)
        let play = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play' OR label BEGINSWITH 'Resume'"))
        XCTAssertTrue(play.firstMatch.waitForExistence(timeout: 10))
    }

    /// Play shows the picture, and closing the player offers to go on from there.
    func testPlayingAMovieThenGoingOnFromThere() throws {
        let movie = try TestMovie()
        defer { movie.server.stop() }
        let app = signedIn(.portrait, ["CHURN_DEMO_MOVIE": movie.address])
        openPoster("Paddington 2", year: "2017", in: app)
        let play = app.buttons["Play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(movie.isOnScreen(timeout: 0))
        play.tap()
        XCTAssertTrue(movie.isOnScreen(), "The movie's picture never appeared.")
        attach(app, "playing")
        // Long enough to have somewhere to go on from.
        RunLoop.current.run(until: .now + 3)

        closePlayer(in: app)
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume from 0:'")).firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(movie.isOnScreen(false, timeout: 5), "The player is still on the screen.")
    }

    /// Pausing a film offers what to notice in it; nothing is over it while it plays.
    func testPausingAFilmOffersWhatToNotice() throws {
        let movie = try TestMovie()
        defer { movie.server.stop() }
        let app = signedIn(.portrait, ["CHURN_DEMO_MOVIE": movie.address])
        openPoster("Paddington 2", year: "2017", in: app)
        let play = app.buttons["Play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 10), app.debugDescription)
        play.tap()
        XCTAssertTrue(movie.isOnScreen(), "The movie's picture never appeared.")
        let notice = app.buttons["What to Notice"].firstMatch
        XCTAssertFalse(notice.exists)

        let pause = app.buttons["Pause"].firstMatch
        for _ in 0..<4 where !pause.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
            _ = pause.waitForExistence(timeout: 2)
        }
        pause.tap()
        XCTAssertTrue(notice.waitForExistence(timeout: 5), app.debugDescription)
        attach(app, "notice-paused")
        notice.tap()
        let credit = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Written by Claude from Wikipedia'")).firstMatch
        XCTAssertTrue(credit.waitForExistence(timeout: 20), app.debugDescription)
        attach(app, "notice-reading")
        XCTAssertTrue(credit.isHittable, "The end of the notes is out of sight.")

        // A tap outside closes it, and playing on takes the button away.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        XCTAssertTrue(credit.waitForNonExistence(timeout: 5))

        // Sideways, as most people watch, all of it can still be read.
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(notice.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        notice.tap()
        XCTAssertTrue(credit.waitForExistence(timeout: 5), app.debugDescription)
        attach(app, "notice-sideways")
        XCTAssertLessThan(credit.frame.maxY, notice.frame.minY, "The end of the notes is out of sight.")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.15)).tap()
        XCTAssertTrue(credit.waitForNonExistence(timeout: 5))
        let again = app.buttons["Play"].firstMatch
        for _ in 0..<4 where !again.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
            _ = again.waitForExistence(timeout: 2)
        }
        again.tap()
        XCTAssertTrue(notice.waitForNonExistence(timeout: 5))
        closePlayer(in: app)
    }

    /// A film with commentaries says so, and choosing one plays the film.
    func testAMovieIsPlayedWithACommentary() throws {
        let movie = try TestMovie()
        defer { movie.server.stop() }
        let app = signedIn(.portrait, ["CHURN_DEMO_MOVIE": movie.address])
        openPoster("Paddington 2", year: "2017", in: app)
        let commentary = app.buttons["Commentary"].firstMatch
        XCTAssertTrue(commentary.waitForExistence(timeout: 10), app.debugDescription)
        attach(app, "commentary")
        commentary.tap()
        let director = app.buttons["Director's Commentary"].firstMatch
        XCTAssertTrue(director.waitForExistence(timeout: 5), app.debugDescription)
        attach(app, "commentary menu")
        director.tap()
        XCTAssertTrue(movie.isOnScreen(), "The movie's picture never appeared.")
    }

    /// An extra track nobody named can still be chosen.
    func testAMovieIsPlayedWithAnUnnamedTrack() throws {
        let movie = try TestMovie()
        defer { movie.server.stop() }
        let app = signedIn(.portrait, ["CHURN_DEMO_MOVIE": movie.address, "CHURN_DEMO_COMMENTARY": "0"])
        openPoster("Paddington 2", year: "2017", in: app)
        let other = app.buttons["Other Audio"].firstMatch
        XCTAssertTrue(other.waitForExistence(timeout: 10), app.debugDescription)
        reveal(other, in: app)
        attach(app, "other audio")
        other.tap()
        let track = app.buttons["Track 4: English, stereo"].firstMatch
        XCTAssertTrue(track.waitForExistence(timeout: 5), app.debugDescription)
        attach(app, "other audio menu")
        track.tap()
        XCTAssertTrue(movie.isOnScreen(), "The movie's picture never appeared.")
    }

    /// The trailer plays in the app, and Close returns to the movie's page.
    func testATrailerPlaysAndClosesBackToThePage() throws {
        let movie = try TestMovie()
        defer { movie.server.stop() }
        let app = signedIn(.portrait, ["CHURN_DEMO_MOVIE": movie.address])
        openPoster("Paddington 2", year: "2017", in: app)
        let trailer = app.buttons["Trailer"].firstMatch
        XCTAssertTrue(trailer.waitForExistence(timeout: 10), app.debugDescription)
        attach(app, "trailer button")
        trailer.tap()
        XCTAssertTrue(movie.isOnScreen(), "The trailer's picture never appeared.")
        attach(app, "trailer")
        closePlayer(in: app)
        XCTAssertTrue(trailer.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
    }

    /// While Churn gets a trailer the movie's name is there, and Close gives up on it.
    func testATrailerOnItsWayCanBeLeft() {
        let app = signedIn(.portrait, ["CHURN_DEMO_TRAILER_WAIT": "600"])
        openPoster("Paddington 2", year: "2017", in: app)
        let trailer = app.buttons["Trailer"].firstMatch
        XCTAssertTrue(trailer.waitForExistence(timeout: 10), app.debugDescription)
        // ⌘T is the button's shortcut, for an iPad with a keyboard.
        if isPad { app.typeKey("t", modifierFlags: .command) } else { trailer.tap() }
        let slow = app.staticTexts["The first time takes a few seconds."].firstMatch
        XCTAssertTrue(slow.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.buttons["Skip Forward"].exists, app.debugDescription)
        attach(app, "trailer wait")
        closePlayer(in: app)
        XCTAssertTrue(trailer.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
    }

    /// Saved from its page, a movie waits on Home beside one nobody has yet,
    /// and goes when the bookmark is pressed again.
    func testAMovieIsSavedForLaterAndTakenOffAgain() {
        let app = signedIn(.portrait, ["CHURN_DEMO_SAVED": "1"])
        let shelf = app.staticTexts["Watch Later"]
        XCTAssertTrue(shelf.waitForExistence(timeout: 10), app.debugDescription)
        openPoster("Paddington 2", year: "2017", in: app)
        let save = app.buttons["Watch Later"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(save.isSelected)
        save.tap()
        XCTAssertTrue(save.wait(for: \.isSelected, toEqual: true, timeout: 5), app.debugDescription)
        attach(app, "saved")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(shelf.waitForExistence(timeout: 10), app.debugDescription)
        let paddington = app.buttons.matching(identifier: "Paddington 2")
        XCTAssertTrue(paddington.element(boundBy: 1).waitForExistence(timeout: 5), app.debugDescription)
        let pending = app.buttons["Perfect Days"].firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 5))
        XCTAssertEqual(paddington.firstMatch.frame.width, pending.frame.width, accuracy: 1)
        XCTAssertEqual(paddington.firstMatch.frame.height, pending.frame.height, accuracy: 1)
        attach(app, "watch later at home")
        paddington.firstMatch.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 10), app.debugDescription)
        save.tap()
        XCTAssertTrue(save.wait(for: \.isSelected, toEqual: false, timeout: 5), app.debugDescription)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(paddington.element(boundBy: 1).waitForNonExistence(timeout: 5), app.debugDescription)
    }

    /// Closed near its end, a movie is asked about; the answer shows on its
    /// page, and names it as the reason for what's recommended.
    func testAFinishedMovieIsAskedAboutAndShapesWhatIsRecommended() throws {
        let movie = try TestMovie()
        defer { movie.server.stop() }
        let app = signedIn(.portrait, ["CHURN_DEMO_MOVIE": movie.address, "CHURN_DEMO_POSITION": "560"])
        openPoster("Paddington 2", year: "2017", in: app)
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume from 9:'")).firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 10), app.debugDescription)
        let loved = app.buttons.matching(NSPredicate(format: "label == 'I Loved It'"))
        XCTAssertTrue(loved.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        attach(app, "thumbs")
        resume.tap()
        XCTAssertTrue(movie.isOnScreen(), "The movie's picture never appeared.")
        closePlayer(in: app)

        let question = app.staticTexts["What did you think of Paddington 2?"]
        XCTAssertTrue(question.waitForExistence(timeout: 10), app.debugDescription)
        attach(app, "question")
        // The page has thumbs too, higher up; either answers the question.
        let lowest = try XCTUnwrap(loved.allElementsBoundByIndex.max { $0.frame.minY < $1.frame.minY })
        lowest.tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertTrue(loved.firstMatch.isSelected, app.debugDescription)
        attach(app, "rated")

        openTab("Discover", in: app)
        let because = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Because you loved Paddington 2'")).firstMatch
        for _ in 0..<6 where !because.exists { app.swipeUp() }
        XCTAssertTrue(because.waitForExistence(timeout: 5), app.debugDescription)
        attach(app, "because")
    }

    /// The server sends half the movie and no more, so there is always a
    /// download under way to stop.
    func testStoppingADownloadRemovesIt() throws {
        let movie = try TestMovie(.halfThenHeld)
        defer { movie.server.stop() }
        let app = signedIn(.portrait, ["CHURN_DEMO_MOVIE": movie.address])
        openPoster("Paddington 2", year: "2017", in: app)
        let download = app.buttons["Download"].firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 10), app.debugDescription)
        download.tap()
        let downloading = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Downloading'")).firstMatch
        XCTAssertTrue(downloading.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(eventually { movie.server.isHolding }, "The download never reached the server.")
        attach(app, "downloading")

        downloading.tap()
        let stop = app.buttons["Stop Download"].firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 5), app.debugDescription)
        stop.tap()
        XCTAssertTrue(download.waitForExistence(timeout: 10), "Download wasn't offered again.")
        XCTAssertTrue(eventually { !movie.server.isHolding }, "The download went on after it was stopped.")

        openTab("Downloads", in: app)
        app.segmentedControls.firstMatch.buttons[isPad ? "On This iPad" : "On This iPhone"].tap()
        XCTAssertTrue(app.staticTexts["No Downloads"].waitForExistence(timeout: 5))
    }

    private func eventually(_ timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let end = Date.now + timeout
        while !condition(), Date.now < end { RunLoop.current.run(until: .now + 0.1) }
        return condition()
    }

    func testAShowPageListsItsEpisodes() {
        let app = signedIn()
        app.buttons["The Bear"].firstMatch.tap()
        let season = app.buttons["Season"]
        XCTAssertTrue(season.waitForExistence(timeout: 10))
        XCTAssertEqual(season.value as? String, "Season 2")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Pasta'")).firstMatch.exists
                      || app.buttons.matching(NSPredicate(format: "label CONTAINS 'Pasta'")).firstMatch.exists)
    }

    /// Swiping an episode, and pressing and holding it, offer to save it here.
    func testAnEpisodeOffersItsActionsBySwipeAndByHolding() {
        let app = signedIn()
        app.buttons["The Bear"].firstMatch.tap()
        let episode = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Sundae'")).firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 10))
        if !isPad { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(episode.isHittable)

        episode.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Play from Beginning"].waitForExistence(timeout: 5))
        let device = isPad ? "iPad" : "iPhone"
        XCTAssertTrue(app.buttons["Download to \(device)"].exists)
        attach(app, "held")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Play from Beginning"].waitForNonExistence(timeout: 5))

        // Before iOS 27 only a list's rows swipe; the menu above is the way there.
        guard #available(iOS 27, *) else { return }
        let start = episode.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 110, dy: 0)))
        XCTAssertTrue(app.buttons["Download to \(device)"].waitForExistence(timeout: 5), app.debugDescription)
        attach(app, "swiped")
    }

    /// The server holds every download halfway, so two stay under way and the
    /// third goes on waiting.
    func testASeasonIsDownloadedTwoAtATimeAndStopped() throws {
        let movie = try TestMovie(.halfThenHeld)
        defer { movie.server.stop() }
        let app = signedIn(.portrait, ["CHURN_DEMO_MOVIE": movie.address])
        app.buttons["The Bear"].firstMatch.tap()
        openSeasonMenu(app, choosing: "Download Season 2 to \(device)", picture: "season menu")

        let downloading = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Downloading'"))
        XCTAssertTrue(eventually { downloading.count == 2 && app.buttons["Queued"].exists }, app.debugDescription)
        XCTAssertTrue(eventually { movie.server.isHolding }, "The downloads never reached the server.")
        attach(app, "season downloading")

        openTab("Downloads", in: app)
        let here = app.segmentedControls.firstMatch.buttons["On This \(device)"]
        XCTAssertTrue(here.waitForExistence(timeout: 10))
        if !here.isSelected { here.tap() }
        XCTAssertTrue(app.staticTexts["Queued"].waitForExistence(timeout: 5), app.debugDescription)
        attach(app, "season in Downloads")

        openTab("Home", in: app)
        if !app.buttons["Season"].exists { app.buttons["The Bear"].firstMatch.tap() }
        openSeasonMenu(app, choosing: "Stop Downloading Season 2", picture: "season menu while downloading")
        XCTAssertTrue(eventually { downloading.count == 0 && !app.buttons["Queued"].exists }, app.debugDescription)
        XCTAssertTrue(eventually { !movie.server.isHolding }, "A download went on after the season was stopped.")
    }

    func testASavedSeasonIsRemoved() throws {
        let movie = try TestMovie()
        defer { movie.server.stop() }
        let app = signedIn(.portrait, ["CHURN_DEMO_MOVIE": movie.address])
        app.buttons["The Bear"].firstMatch.tap()
        openSeasonMenu(app, choosing: "Download Season 2 to \(device)")
        let saved = app.buttons.matching(NSPredicate(format: "label == 'Downloaded'"))
        XCTAssertTrue(eventually(30) { saved.count == 3 }, app.debugDescription)
        attach(app, "season saved")

        openSeasonMenu(app, choosing: "Remove Season 2 from \(device)", picture: "season menu when saved")
        let remove = app.buttons["Remove 3 Downloads"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5), app.debugDescription)
        attach(app, "asked before removing")
        remove.tap()
        XCTAssertTrue(eventually { saved.count == 0 }, app.debugDescription)
        XCTAssertTrue(app.buttons["Season"].exists, "The show's page closed.")
    }

    private var device: String { isPad ? "iPad" : "iPhone" }

    private func openSeasonMenu(_ app: XCUIApplication, choosing choice: String, picture: String? = nil) {
        XCTAssertTrue(app.buttons["Season"].waitForExistence(timeout: 10), app.debugDescription)
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5), app.debugDescription)
        more.tap()
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", choice)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
        if let picture { attach(app, picture) }
        item.tap()
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testPlayOnAppleTVAsksThenSaysItsPlaying() {
        let app = signedIn()
        openPoster("Arrival", year: "2016", in: app)
        let button = app.buttons["Play on Apple TV"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), app.debugDescription)
        attach(app, "play-on-tv-button")
        button.tap()
        XCTAssertTrue(app.staticTexts["Choose Allow on Living Room"].waitForExistence(timeout: 5))
        attach(app, "play-on-tv-asking")
        XCTAssertTrue(app.staticTexts["Playing on Living Room"].waitForExistence(timeout: 10))
    }

    func testPlayOnAnAppleTVWhereChurnIsClosed() {
        let app = signedIn(.portrait, ["CHURN_DEMO_HOUSE_TV": "1"])
        openPoster("Arrival", year: "2016", in: app)
        let button = app.buttons["Play on Apple TV"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), app.debugDescription)
        button.tap()
        XCTAssertTrue(app.staticTexts["Asking Bedroom…"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Opening Churn on Bedroom"].waitForExistence(timeout: 10))
        attach(app, "play-on-tv-opening")
    }

    func testHouseholdDownloadQuality() {
        let app = signedIn(.portrait, ["CHURN_DEMO_ADMIN": "1"])
        app.buttons["Account"].firstMatch.tap()
        app.buttons["Settings…"].firstMatch.tap()
        let picker = app.buttons["householdQuality"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10), app.debugDescription)
        attach(app, "quality-default")
        picker.tap()
        let save = app.buttons["Save Space"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5), app.debugDescription)
        attach(app, "quality-menu")
        save.tap()
        XCTAssertTrue(app.staticTexts["Prefers 1080p for everyone, even on a 4K display."].waitForExistence(timeout: 5), app.debugDescription)
        attach(app, "quality-saved")
    }

    func testDownloadingOverCellularIsOffUntilTurnedOn() {
        let app = signedIn()
        app.buttons["Account"].firstMatch.tap()
        app.buttons["Settings…"].firstMatch.tap()
        let cellular = app.switches["Download over Cellular"].firstMatch
        XCTAssertTrue(cellular.waitForExistence(timeout: 10), app.debugDescription)
        attach(app, "settings")
        XCTAssertEqual(cellular.value as? String, "0")
        cellular.switches.firstMatch.tap()
        let on = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: cellular)
        XCTAssertEqual(XCTWaiter.wait(for: [on], timeout: 5), .completed)
        cellular.switches.firstMatch.tap()
    }

    // MARK: Critics and extras

    /// The critics' shelf, every score, and Claude asked only by pressing the button.
    func testAMoviePageShowsCriticsAndWhereToGoNext() {
        let app = signedIn()
        openPoster("Arrival", year: "2016", in: app)
        let critics = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Critics'")).firstMatch
        XCTAssertTrue(critics.waitForExistence(timeout: 10), app.debugDescription)
        scrollTo(critics, in: app)
        XCTAssertTrue(app.staticTexts["Audiences liked it more than critics"].exists)
        attach(app, "critics")
        critics.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Metacritic'")).firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        attach(app, "critics-all")
        app.buttons["Done"].firstMatch.tap()
        let ask = app.buttons["Ask Claude"]
        scrollTo(ask, in: app)
        ask.tap()
        XCTAssertTrue(app.staticTexts["Suggested by Claude, which can be wrong"].waitForExistence(timeout: 10))
        attach(app, "where-to-go-next")
        // Only whoever looks after this Churn is told about extras.
        XCTAssertFalse(app.buttons["Add ratings and reviews"].exists)
    }

    /// Nothing is written until someone asks; then it appears, with its source, and leads to other films.
    func testAMoviePageIntroducesTheFilmWhenAsked() {
        let app = signedIn()
        openPoster("Arrival", year: "2016", in: app)
        let about = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'About This Film'")).firstMatch
        XCTAssertTrue(about.waitForExistence(timeout: 10), app.debugDescription)
        scrollTo(about, in: app)
        attach(app, "notes-before")
        XCTAssertFalse(app.staticTexts["What to Notice"].exists)
        about.tap()
        XCTAssertTrue(app.staticTexts["What to Notice"].waitForExistence(timeout: 10), app.debugDescription)
        attach(app, "notes-writing")
        let credit = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Written by Claude from Wikipedia'")).firstMatch
        XCTAssertTrue(credit.waitForExistence(timeout: 10), app.debugDescription)
        let film = app.buttons.matching(NSPredicate(format: "label CONTAINS 'borrowed for the opening'")).firstMatch
        scrollTo(film, in: app)
        attach(app, "notes-done")
        film.tap()
        XCTAssertTrue(film.waitForNonExistence(timeout: 5))
    }

    /// From the quiet line on a page to the key, without going to the web.
    func testAnAdminAddsRatingsFromAMoviePage() {
        TapsWhilePlaying.dontWaitForTheKeyboard(in: self)
        let app = signedIn(.portrait, ["CHURN_DEMO_ADMIN": "1"])
        openPoster("Arrival", year: "2016", in: app)
        let add = app.buttons["Add ratings and reviews"]
        XCTAssertTrue(app.buttons["Ask Claude"].waitForExistence(timeout: 10), app.debugDescription)
        scrollTo(add, in: app)
        attach(app, "extra-hint")
        add.tap()
        let key = app.secureTextFields.firstMatch
        XCTAssertTrue(key.waitForExistence(timeout: 5), app.debugDescription)
        attach(app, "extra-key")
        key.tap()
        key.typeText("wrong\n")
        XCTAssertTrue(app.staticTexts["That key wasn't accepted."].waitForExistence(timeout: 5), app.debugDescription)
        key.tap()
        key.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "good\n")
        XCTAssertTrue(app.buttons["Disconnect"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(add.waitForNonExistence(timeout: 5))
    }

    func testSettingsListsTheExtrasForAnAdmin() {
        TapsWhilePlaying.dontWaitForTheKeyboard(in: self)
        let app = signedIn(.portrait, ["CHURN_DEMO_ADMIN": "1"])
        app.buttons["Account"].firstMatch.tap()
        app.buttons["Settings…"].firstMatch.tap()
        let claude = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Film notes and guides from Claude'")).firstMatch
        XCTAssertTrue(app.switches["Captions"].firstMatch.waitForExistence(timeout: 10))
        for _ in 0..<5 where !(claude.exists && claude.isHittable) { app.swipeUp() }
        attach(app, "extras")
        claude.tap()
        let key = app.secureTextFields.firstMatch
        XCTAssertTrue(key.waitForExistence(timeout: 5), app.debugDescription)
        key.tap()
        key.typeText("good\n")
        let on = app.switches["Use Claude"].firstMatch
        XCTAssertTrue(on.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(on.value as? String, "0")
        on.switches.firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Monthly Spending Limit'"))
            .firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        attach(app, "extra-claude")
    }

    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 where !(element.exists && element.isHittable) { app.swipeUp() }
        XCTAssertTrue(element.isHittable, app.debugDescription)
    }

    /// The same page in landscape: on a large screen it is two columns, and
    /// the episodes must not run up under the status bar and back button.
    func testAShowPageInLandscapeKeepsItsEpisodesBelowTheBackButton() throws {
        try XCTSkipUnless(isPad, "Two columns need a large screen.")
        let app = signedIn(.landscapeLeft)
        app.buttons["The Bear"].firstMatch.tap()
        let back = app.navigationBars.buttons.firstMatch
        // The season picker heads the episodes column.
        let season = app.buttons["Season"]
        XCTAssertTrue(season.waitForExistence(timeout: 10), "No season picker:\n\(app.debugDescription)")
        XCTAssertGreaterThanOrEqual(season.frame.minY, back.frame.maxY)
    }

    // MARK: Search

    func testSearchFindsTitlesChurnCanGet() {
        let app = signedIn()
        openTab("Search", in: app)
        XCTAssertTrue(app.staticTexts["Tap a movie to preview it or a show to choose seasons and episodes."].waitForExistence(timeout: 5))
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("dune")
        let result = app.staticTexts.matching(NSPredicate(format: "label == 'Dune: Part Two'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        result.tap()
        XCTAssertTrue(app.buttons["Download"].firstMatch.waitForExistence(timeout: 10),
                      "Selecting a movie should offer Download on its preview.")
    }

    /// A search for a subject opens its films, and the button there has a guide written under them.
    func testASubjectOffersAGuideThatAppearsAsItIsWritten() {
        let app = signedIn()
        openTab("Discover", in: app)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Lighthouse noir'")).firstMatch.waitForExistence(timeout: 10))
        attach(app, "guides-row")
        openTab("Search", in: app)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("film noir\n")
        let offer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Film noir, Everybody'")).firstMatch
        XCTAssertTrue(offer.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["No Results for “film noir”"].exists)
        attach(app, "guide-offer")
        offer.tap()
        XCTAssertTrue(app.staticTexts["Start Here"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["You have 2 of these 9 films"].exists, app.debugDescription)
        attach(app, "subject")
        let write = app.buttons["Write the Guide"]
        scrollTo(write, in: app)
        attach(app, "subject-write")
        write.tap()
        XCTAssertTrue(app.staticTexts["Trouble After Dark"].waitForExistence(timeout: 15))
        attach(app, "guide-writing")
        XCTAssertTrue(app.staticTexts["Read More"].waitForExistence(timeout: 20))
        attach(app, "guide-finished")
    }

    /// Every subject can be browsed from Discover, and only the button on its page has one written.
    func testGuidesAreBrowsedWithoutWritingAny() {
        let app = signedIn()
        openTab("Discover", in: app)
        XCTAssertTrue(app.buttons["Film noir"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["See All Guides"].tap()
        XCTAssertTrue(app.buttons["Movements"].waitForExistence(timeout: 10))
        attach(app, "guides-page")
        app.buttons["Movements"].tap()
        let wave = app.buttons["French New Wave"].firstMatch
        XCTAssertTrue(wave.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<3 where !wave.isHittable { app.swipeUp() }
        attach(app, "guides-movements")
        wave.tap()
        let write = app.buttons["Write the Guide"]
        XCTAssertTrue(write.waitForExistence(timeout: 10))
        // Never a dead end.
        let next = app.buttons["Long takes"].firstMatch
        scrollTo(next, in: app)
        attach(app, "subject-end")
        next.tap()
        XCTAssertTrue(app.staticTexts["Long takes"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Darker Still"].waitForExistence(timeout: 10), app.debugDescription)
    }

    /// From a movie here to its guide, on to one that isn't, and to the guide again.
    func testAMoviePageLeadsToItsGuides() {
        let app = signedIn()
        openPoster("Paddington 2", year: "2017", in: app)
        let guide = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Lighthouse noir'")).firstMatch
        XCTAssertTrue(guide.waitForExistence(timeout: 10), app.debugDescription)
        scrollTo(guide, in: app)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Ada Example'")).firstMatch.exists)
        attach(app, "film-guides")
        guide.tap()
        XCTAssertTrue(app.staticTexts["Trouble After Dark"].waitForExistence(timeout: 10), app.debugDescription)
        let dune = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Dune: Part Two'")).firstMatch
        scrollTo(dune, in: app)
        dune.tap()
        XCTAssertTrue(app.buttons["Download"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(guide.waitForExistence(timeout: 10), app.debugDescription)
        scrollTo(guide, in: app)
        attach(app, "film-guides-preview")
    }

    /// From a guide to a director it names, and from a director's page to their story.
    func testNamesLeadToTheirStory() {
        let app = signedIn()
        openTab("Discover", in: app)
        let guide = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Lighthouse noir'")).firstMatch
        XCTAssertTrue(guide.waitForExistence(timeout: 10), app.debugDescription)
        reveal(guide, in: app)
        guide.tap()
        XCTAssertTrue(app.staticTexts["You have 1 of these 3 films"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Watched'")).firstMatch.exists)
        attach(app, "guide-count")
        let name = app.links["Ada Example"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5), app.debugDescription)
        scrollTo(name, in: app)
        name.tap()
        XCTAssertTrue(app.staticTexts["A Bear in London"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testADirectorsPageLeadsToTheirStory() {
        let app = signedIn()
        openPoster("Paddington 2", year: "2017", in: app)
        let director = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Paul King'")).firstMatch
        XCTAssertTrue(director.waitForExistence(timeout: 10), app.debugDescription)
        // The cast's row runs off the side of a phone.
        let actor = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Hawkins'")).firstMatch
        scrollTo(actor, in: app)
        // An actor can be partly hittable while its center is under the tab bar.
        for _ in 0..<3 where actor.frame.maxY > app.frame.maxY - 110 {
            app.swipeUp(velocity: .slow)
        }
        if director.frame.maxX > app.frame.maxX {
            XCTAssertLessThan(actor.frame.midY, app.frame.maxY - 90)
            actor.swipeLeft()
        }
        XCTAssertTrue(director.wait(for: \.isHittable, toEqual: true, timeout: 5))
        director.tap()
        let story = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Lighthouses, and the people'")).firstMatch
        XCTAssertTrue(story.waitForExistence(timeout: 10), app.debugDescription)
        attach(app, "person-story")
        story.tap()
        XCTAssertTrue(app.staticTexts["A Bear in London"].waitForExistence(timeout: 10), app.debugDescription)
    }

    /// Slips are forgiven: the library's own title is shown, another is offered.
    func testAMisspeltSearchStillFindsIt() {
        let app = signedIn()
        openTab("Search", in: app)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("padington")
        XCTAssertTrue(app.staticTexts["Closest in Your Library"].waitForExistence(timeout: 10))
        attach(app, "search-closest")
    }

    func testAMisspeltSearchOffersACorrection() {
        let app = signedIn()
        openTab("Search", in: app)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("severence")
        let offer = app.buttons["Did you mean Severance?"]
        XCTAssertTrue(offer.waitForExistence(timeout: 10))
        attach(app, "search-did-you-mean")
        offer.tap()
        XCTAssertEqual(field.value as? String, "Severance")
        XCTAssertTrue(app.staticTexts["Get Something New"].waitForExistence(timeout: 10))
        XCTAssertFalse(offer.exists)
    }

    /// A name finds the person, then what they were in, the library's first.
    func testSearchingForSomeoneShowsWhatTheyWereIn() {
        let app = signedIn()
        openTab("Search", in: app)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("villeneuve")
        XCTAssertTrue(app.staticTexts["People"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Denis Villeneuve in Your Library"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["More from Denis Villeneuve"].exists)
        attach(app, "search-person")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Denis Villeneuve'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Denis Villeneuve"].waitForExistence(timeout: 10))
    }

    /// The whole way through: find a movie, get it, and see it coming.
    func testGettingAMovieShowsItOnItsWay() {
        let app = signedIn()
        openTab("Search", in: app)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("dune")
        let result = app.staticTexts.matching(NSPredicate(format: "label == 'Dune: Part Two'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        result.tap()
        let download = app.buttons["Download"].firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 10))
        download.tap()
        XCTAssertTrue(download.waitForNonExistence(timeout: 10), "Download stayed on offer after it was tapped.")

        openTab("Downloads", in: app)
        app.segmentedControls.firstMatch.buttons["On Its Way"].tap()
        let coming = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Dune: Part Two'")).firstMatch
        XCTAssertTrue(coming.waitForExistence(timeout: 15), "The movie isn't in On Its Way:\n\(app.debugDescription)")
        attach(app, "on-its-way")
    }

    /// Finds a movie Churn can get and opens its page.
    private func openDune(in app: XCUIApplication) {
        openTab("Search", in: app)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("dune")
        let result = app.staticTexts.matching(NSPredicate(format: "label == 'Dune: Part Two'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        result.tap()
    }

    /// Get a movie, find it in On Its Way, and stop it from its page.
    func testAMovieOnItsWayCanBeStopped() {
        let app = signedIn()
        openDune(in: app)
        let download = app.buttons["Download"].firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 10))
        download.tap()
        XCTAssertTrue(app.buttons["Stop Download"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)

        openTab("Downloads", in: app)
        app.segmentedControls.firstMatch.buttons["On Its Way"].tap()
        let tile = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Dune: Part Two'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 15), app.debugDescription)
        tile.tap()
        let stop = app.buttons["Stop Download"].firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 10), "The tile didn't open the movie.")
        attach(app, "movie-downloading")
        stop.tap()
        XCTAssertTrue(app.staticTexts["It stops for everyone in your household."].waitForExistence(timeout: 5), app.debugDescription)
        attach(app, "movie-stop")
        // The question's own button comes after the page's.
        let buttons = app.buttons.matching(identifier: "Stop Download")
        buttons.element(boundBy: buttons.count - 1).tap()
        XCTAssertTrue(app.buttons["Try Again"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(stop.waitForNonExistence(timeout: 5))
        attach(app, "movie-stopped")
    }

    /// When all there is was filmed in a cinema, nothing downloads until someone says so.
    func testACinemaCopyIsAskedAboutFirst() {
        let app = signedIn(.portrait, ["CHURN_DEMO_CINEMA": "1"])
        openDune(in: app)
        let download = app.buttons["Download"].firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 10))
        download.tap()
        let anyway = app.buttons["Download Anyway"].firstMatch
        XCTAssertTrue(anyway.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.buttons["Look Again"].exists)
        XCTAssertFalse(app.buttons["Stop Download"].exists)
        attach(app, "cinema-copy")
        anyway.tap()
        XCTAssertTrue(app.buttons["Stop Download"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
    }

    /// Opening a show from search adds it, with nothing downloading. Its tile
    /// has to lead back to where its seasons are got.
    func testAShowOnItsWayOpensItsSeasons() {
        let app = signedIn()
        let getSeason = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Get Season 1'")).firstMatch
        openTab("Search", in: app)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("severance")
        let result = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Severance'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        result.tap()
        XCTAssertTrue(getSeason.waitForExistence(timeout: 10))

        openTab("Downloads", in: app)
        app.segmentedControls.firstMatch.buttons["On Its Way"].tap()
        let tile = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Severance' AND label CONTAINS 'Choose seasons'")).firstMatch
        // Churn is asked for newly added shows every few minutes, or when the list is pulled down.
        if !tile.exists {
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            top.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)))
            _ = tile.waitForExistence(timeout: 8)
        }
        XCTAssertTrue(tile.exists, "The show isn't in On Its Way:\n\(app.debugDescription)")
        attach(app, "choose-seasons")
        tile.tap()
        XCTAssertTrue(getSeason.waitForExistence(timeout: 10), "The tile didn't open the show.")
        attach(app, "choose-seasons-page")

        // The widget's link shows the list, not the show left open there.
        XCUIDevice.shared.system.open(URL(string: "churn://on-its-way")!)
        XCTAssertTrue(tile.waitForExistence(timeout: 10), "The link landed on the show:\n\(app.debugDescription)")
        XCTAssertTrue(tile.isHittable)
    }

    // MARK: Helpers

    /// Launches the demo and signs in. The intro animates the sign-in button
    /// in and swallows taps until it settles, so the tap is retried.
    private func signedIn(_ orientation: UIDeviceOrientation = .portrait, _ environment: [String: String] = [:]) -> XCUIApplication {
        XCUIDevice.shared.orientation = orientation
        let app = XCUIApplication()
        app.launchEnvironment["CHURN_DEMO"] = "1"
        // The demo's real artwork comes from the internet; tests stay offline.
        app.launchEnvironment["CHURN_DEMO_IMAGES"] = "0"
        app.launchEnvironment.merge(environment) { $1 }
        app.launch()
        let signIn = app.buttons["Sign In with Passkey"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 20))
        let home = app.staticTexts["Continue Watching"]
        for _ in 0..<10 where !home.exists {
            if signIn.exists, signIn.isHittable { signIn.tap() }
            _ = home.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(home.waitForExistence(timeout: 15), "Signing in to the demo Churn didn't reach Home")
        return app
    }

    /// Continue Watching has the same film title, but its value is remaining time
    /// and tapping it plays immediately. The poster opens the details page.
    private func openPoster(_ title: String, year: String, in app: XCUIApplication) {
        let poster = app.buttons.matching(NSPredicate(format: "label == %@ AND value == %@", title, year)).firstMatch
        XCTAssertTrue(poster.waitForExistence(timeout: 10), app.debugDescription)
        poster.tap()
    }

    private func closePlayer(in app: XCUIApplication) {
        let close = app.buttons["Close"].firstMatch
        for _ in 0..<4 where !close.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
            _ = close.waitForExistence(timeout: 2)
        }
        close.tap()
    }

    /// A tab, from the tab bar on a phone or in iPad portrait, or the sidebar.
    private func openTab(_ name: String, in app: XCUIApplication) {
        // The iPad's floating tab buttons aren't inside an accessibility tab bar.
        let tab = isPad ? app.buttons[name].firstMatch : app.tabBars.buttons[name]
        if tab.exists, tab.isHittable { tab.tap() } else { app.cells[name].tap() }
    }
}

// MARK: - Queued downloads

extension PhoneUITests {
	private func openLocalDownloads(_ app: XCUIApplication) {
		openTab("Downloads", in: app)
		let local = app.segmentedControls.firstMatch.buttons["On This iPhone"]
		XCTAssertTrue(local.waitForExistence(timeout: 10))
		if !local.isSelected { local.tap() }
	}

	func testMovieFromMacWaitsForWiFiAndCanBeCancelled() throws {
		try XCTSkipIf(isPad, "Only an iPhone accepts a queue from the Mac.")
		let app = signedIn(.portrait, ["CHURN_DEMO_INBOX": "1"])
		openLocalDownloads(app)
		XCTAssertTrue(app.staticTexts["Waiting for Wi-Fi"].waitForExistence(timeout: 10))
		XCTAssertTrue(app.staticTexts["Arrival (2016)"].exists)
		app.buttons["Cancel, Arrival (2016)"].firstMatch.tap()
		XCTAssertTrue(app.staticTexts["No Downloads"].waitForExistence(timeout: 10))
	}

	private func missingEpisode(_ mode: String) throws -> (XCUIApplication, XCUIElement) {
		try XCTSkipIf(isPad, "Only iPhone queues a local copy.")
		let app = signedIn(.portrait, ["CHURN_DEMO_MISSING": mode])
		app.buttons["The Bear"].firstMatch.tap()
		let get = app.buttons["Get Episode 1"].firstMatch
		XCTAssertTrue(get.waitForExistence(timeout: 10))
		scrollTo(get, in: app)
		return (app, get)
	}

	func testMissingEpisode() throws {
		let (app, get) = try missingEpisode("1")
		attach(app, "missing-before")
		get.tap()
		XCTAssertTrue(app.buttons["Stop Downloading"].firstMatch.waitForExistence(timeout: 10))
		attach(app, "missing-result")
		openLocalDownloads(app)
		let cancel = app.buttons["Cancel iPhone Download, The Bear, season 3, episode 1"].firstMatch
		guard cancel.waitForExistence(timeout: 5) else { return XCTFail("No pending episode") }
		attach(app, "waiting")
		cancel.tap()
		XCTAssertTrue(app.staticTexts["No Downloads"].waitForExistence(timeout: 5))
	}

	func testRejectedEpisodeShowsWhy() throws {
		let (app, get) = try missingEpisode("reject")
		get.tap()
		let notice = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Check Downloads")).firstMatch
		XCTAssertTrue(notice.waitForExistence(timeout: 10))
		XCTAssertTrue(get.exists)
		attach(app, "rejected")
	}
}
