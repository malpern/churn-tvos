import UIKit
import Vision
import XCTest

/// The Apple TV app, driven with the Siri Remote against its demo Churn in
/// memory (CHURN_DEMO=1 in a Debug build). Each launch pairs afresh, so the
/// tests share nothing and run in any order.
@MainActor
final class TVUITests: XCTestCase {
    private let remote = XCUIRemote.shared

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func testHouseholdDownloadQuality() {
        let app = launched()
        moveToTab("Settings", in: app)
        let picker = app.cells["Download Quality"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<5 where !picker.hasFocus {
            remote.press(.down)
            _ = picker.wait(for: \.hasFocus, toEqual: true, timeout: 1)
        }
        captureScreen(named: "quality-tv")
        XCTAssertTrue(picker.hasFocus, app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(seesOnScreen("Save Space"))
        captureScreen(named: "quality-tv-options")
    }

    func testPairingShowsHome() {
        let app = launched()
        for tab in ["Home", "Movies", "Shows", "Search"] {
            XCTAssertTrue(app.tabBars.buttons[tab].exists || app.buttons[tab].exists, "\(tab) tab is missing")
        }
        // What was being watched leads Home, ready to resume.
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume'")).firstMatch.exists)
    }

    func testHomeLibraryLinkReturnsToHome() {
        let app = launched()
        let movies = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Movies,'")).firstMatch
        step(.down, atMost: 7, toReach: movies)
        let poster = app.buttons.matching(NSPredicate(format: "label == 'Arrival' AND value == '2016'")).firstMatch
        XCTAssertTrue(poster.waitForExistence(timeout: 5))
        remote.press(.select)
        XCTAssertTrue(app.buttons["Search & Filter"].waitForExistence(timeout: 10))
        goBack(to: movies, in: app)
    }

    func testLibraryFiltersOpenWithRemote() {
        let app = launched()
        moveToTab("Movies", in: app)
        let filter = app.buttons["Search & Filter"].firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 10))
        remote.press(.down)
        for _ in 0..<3 where !filter.hasFocus { remote.press(.right) }
        XCTAssertTrue(filter.hasFocus, app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["Added by Me"].firstMatch.waitForExistence(timeout: 5))
    }

    func testTheMoviesTabShowsTheLibrary() {
        let app = launched()
        moveToTab("Movies", in: app)
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Paddington 2'")).firstMatch.waitForExistence(timeout: 10))
    }

    func testPosterOutlineMovesWithRemoteFocus() throws {
        let app = launched()
        moveToTab("Movies", in: app)
        let arrival = app.buttons["Arrival"]
        let paddington = app.buttons["Paddington 2"]
        XCTAssertTrue(arrival.waitForExistence(timeout: 10))
        XCTAssertTrue(paddington.waitForExistence(timeout: 10))

        remote.press(.down)
        // The tab bar can enter the grid on the second poster, depending on
        // its horizontal position relative to the grid.
        if !arrival.hasFocus {
            XCTAssertTrue(paddington.wait(for: \.hasFocus, toEqual: true, timeout: 5))
            remote.press(.left)
        }
        XCTAssertTrue(arrival.wait(for: \.hasFocus, toEqual: true, timeout: 5))
        let focused = captureScreen(named: "Arrival poster focused")
        let cardSpacing = abs(paddington.frame.midX - arrival.frame.midX)
        XCTAssertGreaterThan(cardSpacing, 0)
        XCTAssertTrue(try hasPosterOutline(in: focused, around: arrival, app: app, cardSpacing: cardSpacing))

        remote.press(.right)
        XCTAssertTrue(paddington.wait(for: \.hasFocus, toEqual: true, timeout: 5))
        XCTAssertFalse(arrival.hasFocus)
        let moved = captureScreen(named: "Paddington 2 poster focused")
        XCTAssertFalse(try hasPosterOutline(in: moved, around: arrival, app: app, cardSpacing: cardSpacing))
        XCTAssertTrue(try hasPosterOutline(in: moved, around: paddington, app: app, cardSpacing: cardSpacing))
    }

    @discardableResult private func captureScreen(named name: String) -> XCUIScreenshot {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        return screenshot
    }

    /// The demo button's accessibility frame can enclose just the placeholder
    /// icon. Use its center and the poster spacing to crop the full screen.
    private func hasPosterOutline(in screenshot: XCUIScreenshot, around poster: XCUIElement,
                                  app: XCUIApplication, cardSpacing: CGFloat) throws -> Bool {
        let screen = try XCTUnwrap(screenshot.image.cgImage)
        let appFrame = app.frame
        let posterFrame = poster.frame
        let scaleX = CGFloat(screen.width) / appFrame.width
        let scaleY = CGFloat(screen.height) / appFrame.height
        let crop = CGRect(
            x: (posterFrame.midX - appFrame.minX - cardSpacing * 0.48) * scaleX,
            y: (posterFrame.midY - appFrame.minY - cardSpacing * 0.25) * scaleY,
            width: cardSpacing * 0.96 * scaleX,
            height: cardSpacing * 0.5 * scaleY
        ).integral
        let image = try XCTUnwrap(screen.cropping(to: crop))
        let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let rows = (image.height / 3)..<(image.height * 2 / 3)

        // Stay near the left and right edges where the vertical outline is
        // straight. The center can include the placeholder's white icon.
        func hasWhiteStroke(nextToDarkPixels columns: Range<Int>, towardCenter: Int) -> Bool {
            columns.contains { x in
                let offset = max(3, image.width / 65) * towardCenter
                return rows.allSatisfy { y in
                    let row = y * image.width
                    return pixels[row + x] > 225 && pixels[row + x + offset] < 50
                }
            }
        }

        return hasWhiteStroke(nextToDarkPixels: 0..<(image.width / 5), towardCenter: 1)
            && hasWhiteStroke(nextToDarkPixels: (image.width * 4 / 5)..<image.width, towardCenter: -1)
    }

    func testDiscoveryBrowseOpensWithTheRemote() {
        let app = launched()
        moveToTab("Discover", in: app)
        let genres = app.buttons["Genres"]
        XCTAssertTrue(genres.waitForExistence(timeout: 10))
        remote.press(.down)
        press(.left, atMost: 4, toReach: genres)
        XCTAssertTrue(genres.hasFocus)
        remote.press(.select)
        let featured = app.buttons["discovery-feature"]
        XCTAssertTrue(featured.waitForExistence(timeout: 10))
        XCTAssertTrue(featured.wait(for: \.hasFocus, toEqual: true, timeout: 5))
        remote.press(.down)
        XCTAssertFalse(featured.hasFocus)
        XCTAssertTrue(app.buttons["Science Fiction"].waitForExistence(timeout: 10))
        captureScreen(named: "genres")
        remote.press(.menu)
        XCTAssertTrue(genres.waitForExistence(timeout: 10))
        captureScreen(named: "browse-cards")
        press(.right, atMost: 3, toReach: app.buttons["Cult Classics"])
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Start Here"].waitForExistence(timeout: 10), app.debugDescription)
        captureScreen(named: "cult-films")
    }

    /// Little is typed: a slip is forgiven, a name finds the person, and what
    /// was opened is offered next time without typing anything.
    func testSearchForgivesAndRemembers() {
        let app = launched()
        moveToTab("Search", in: app)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        remote.press(.down)
        field.typeText("severence")
        XCTAssertTrue(app.buttons["Did you mean Severance?"].waitForExistence(timeout: 10))
        captureScreen(named: "search-did-you-mean")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 9) + "villeneuve")
        XCTAssertTrue(app.staticTexts["Denis Villeneuve in your library"].waitForExistence(timeout: 10))
        captureScreen(named: "search-person")
        let arrival = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Arrival'")).firstMatch
        press(.down, atMost: 8, toReach: arrival)
        XCTAssertTrue(arrival.hasFocus, app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(arrival.waitForNonExistence(timeout: 10))
        remote.press(.menu)
        XCTAssertTrue(arrival.waitForExistence(timeout: 10))
        // Back returns to the poster. Up to the tab bar, then down one to the keyboard.
        let tab = app.tabBars.buttons["Search"]
        for _ in 0..<8 where !tab.hasFocus { remote.press(.up) }
        XCTAssertTrue(tab.wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
        // A press while the page is still moving can be lost.
        for _ in 0..<3 where tab.hasFocus {
            remote.press(.down)
            _ = tab.wait(for: \.hasFocus, toEqual: false, timeout: 2)
        }
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 10))
        XCTAssertTrue(app.buttons["Clear Recent Searches"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Arrival'")).firstMatch.exists,
                      app.debugDescription)
        captureScreen(named: "search-recent")
    }

    /// The row's end opens every subject, and the remote gets from the groups to one of them.
    func testGuidesAreBrowsedWithTheRemote() {
        let app = launched()
        moveToTab("Discover", in: app)
        let finished = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Lighthouse noir'")).firstMatch
        XCTAssertTrue(finished.waitForExistence(timeout: 10))
        // Down lands on whichever card is nearest.
        let subject = app.buttons.matching(NSPredicate(format: "label IN %@ AND hasFocus == true",
                                                    ["Lighthouse noir", "Film noir", "Long takes", "French New Wave", "Japanese cinema",
                                                     "Dogme 95", "Italian neorealism"])).firstMatch
        for _ in 0..<8 where !subject.exists {
            remote.press(.down)
            _ = subject.waitForExistence(timeout: 1)
        }
        XCTAssertTrue(subject.exists, app.debugDescription)
        captureScreen(named: "guides-row")
        let all = app.buttons["See All Guides"]
        press(.right, atMost: 10, toReach: all)
        XCTAssertTrue(all.hasFocus, app.debugDescription)
        captureScreen(named: "guides-row-end")
        remote.press(.select)
        XCTAssertTrue(app.buttons["Genres"].waitForExistence(timeout: 10))
        captureScreen(named: "guides-page")
        press(.down, atMost: 3, toReach: app.buttons["Genres"])
        // One press, then wait: the group changes once the remote rests on it,
        // and only then is it said to have focus.
        remote.press(.right)
        let dogme = app.buttons["Dogme 95"]
        XCTAssertTrue(dogme.waitForExistence(timeout: 5), app.debugDescription)
        // Down lands under the group's name, not always on the first.
        for _ in 0..<3 where !subject.waitForExistence(timeout: 1) { remote.press(.down) }
        press(.left, atMost: 3, toReach: dogme)
        captureScreen(named: "guides-movements")
        XCTAssertTrue(dogme.hasFocus, app.debugDescription)
        remote.press(.select)
        let write = app.buttons["Write the Guide"]
        XCTAssertTrue(write.waitForExistence(timeout: 10), app.debugDescription)
        captureScreen(named: "subject")
        step(.down, atMost: 6, toReach: write)
        captureScreen(named: "subject-write")
        // Never a dead end.
        remote.press(.down)
        let next = app.buttons.matching(NSPredicate(format: "label IN %@ AND hasFocus == true", ["Giallo", "French New Wave", "Long takes", "Heist films"])).firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 5), app.debugDescription)
        captureScreen(named: "subject-end")
    }

    /// From a movie here to its guide, on to one that isn't, and to the guide again.
    func testAMoviePageLeadsToItsGuides() {
        let app = launched()
        openPaddington(in: app)
        let guide = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Lighthouse noir'")).firstMatch
        XCTAssertTrue(guide.waitForExistence(timeout: 10), app.debugDescription)
        step(.down, atMost: 8, toReach: guide)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Ada Example'")).firstMatch.exists)
        captureScreen(named: "film-guides")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Trouble After Dark"].waitForExistence(timeout: 10), app.debugDescription)
        let dune = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Dune: Part Two'")).firstMatch
        XCTAssertTrue(dune.waitForExistence(timeout: 10), app.debugDescription)
        // Its row is reached from the text above, on whichever card is nearest.
        let film = app.buttons.matching(NSPredicate(format: "label MATCHES %@ AND hasFocus == true", "(Oppenheimer|Dune: Part Two).*")).firstMatch
        for _ in 0..<12 where !film.waitForExistence(timeout: 1) { remote.press(.down) }
        if !dune.hasFocus { remote.press(.left) }
        if !dune.wait(for: \.hasFocus, toEqual: true, timeout: 2) { remote.press(.right) }
        XCTAssertTrue(dune.wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(app.buttons["Download"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        step(.down, atMost: 8, toReach: guide)
        captureScreen(named: "film-guides-preview")
    }

    /// Links in text can't be followed here, so the directors it names have a row.
    func testAGuideAndADirectorsPageLeadToTheirStory() {
        let app = launched()
        openPaddington(in: app)
        let guide = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Lighthouse noir'")).firstMatch
        XCTAssertTrue(guide.waitForExistence(timeout: 10), app.debugDescription)
        step(.down, atMost: 8, toReach: guide)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Directors Mentioned"].waitForExistence(timeout: 10), app.debugDescription)
        captureScreen(named: "guide-count")
        let named = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Ada Example'")).firstMatch
        step(.down, atMost: 20, toReach: named)
        captureScreen(named: "guide-directors")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["A Bear in London"].waitForExistence(timeout: 10), app.debugDescription)
        goBack(to: named, in: app)
        goBack(to: guide, in: app)

        let cast = app.buttons.matching(NSPredicate(format: "label MATCHES %@ AND hasFocus == true",
                                                    ".*(Whishaw|Hawkins|Bonneville|Harris|Paul King).*")).firstMatch
        for _ in 0..<4 where !cast.waitForExistence(timeout: 1) { remote.press(.down) }
        step(.right, atMost: 6, toReach: app.buttons.matching(NSPredicate(format: "label CONTAINS 'Paul King'")).firstMatch)
        remote.press(.select)
        let story = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Lighthouses, and the people'")).firstMatch
        XCTAssertTrue(story.waitForExistence(timeout: 10), app.debugDescription)
        step(.down, atMost: 3, toReach: story)
        captureScreen(named: "person-story")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["A Bear in London"].waitForExistence(timeout: 10), app.debugDescription)
    }

    /// What is being read keeps the focus when the films arrive.
    func testAGuideIsWrittenWhileTheRemoteReadsIt() {
        let app = launched()
        moveToTab("Search", in: app)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        remote.press(.down)
        field.typeText("film noir")
        let offer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Film noir, Everybody'")).firstMatch
        XCTAssertTrue(offer.waitForExistence(timeout: 10), app.debugDescription)
        press(.down, atMost: 8, toReach: offer)
        XCTAssertTrue(offer.hasFocus, app.debugDescription)
        captureScreen(named: "guide-offer")
        remote.press(.select)
        let write = app.buttons["Write the Guide"]
        XCTAssertTrue(write.waitForExistence(timeout: 10), app.debugDescription)
        step(.down, atMost: 6, toReach: write)
        remote.press(.select)
        let lamp = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Watch where the lamp is'")).firstMatch
        XCTAssertTrue(lamp.waitForExistence(timeout: 15))
        captureScreen(named: "guide-writing")
        press(.down, atMost: 6, toReach: lamp)
        XCTAssertTrue(lamp.hasFocus, app.debugDescription)
        XCTAssertTrue(app.staticTexts["Read More"].waitForExistence(timeout: 20))
        XCTAssertTrue(lamp.hasFocus, app.debugDescription)
        captureScreen(named: "guide-finished")
    }

    func testAStoryScrollsWithTheRemoteToItsMovies() {
        let app = launched()
        moveToTab("Discover", in: app)
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Films Worth Staying In For'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        press(.down, atMost: 6, toReach: card)
        XCTAssertTrue(card.hasFocus)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["A Bear in London"].waitForExistence(timeout: 10))
        captureScreen(named: "story")
        // Down through the text, a paragraph at a time, to the last movie.
        let last = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Arrival'")).firstMatch
        press(.down, atMost: 12, toReach: last)
        XCTAssertTrue(last.hasFocus)
        captureScreen(named: "story-end")
        remote.press(.select)
        XCTAssertTrue(last.waitForNonExistence(timeout: 10))
    }

    func testADirectorsStoryOpensFromDiscoverAndThePage() {
        let app = launched()
        moveToTab("Discover", in: app)
        let face = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'Ada Example'")).firstMatch
        XCTAssertTrue(face.waitForExistence(timeout: 10))
        // Down lands on the nearest card, not always the first.
        let focused = app.buttons.matching(NSPredicate(
            format: "label MATCHES %@ AND hasFocus == true", ".*(Ada Example|Bo Sample|Cleo Placeholder|Dev Specimen)")).firstMatch
        for _ in 0..<5 where !focused.waitForExistence(timeout: 1) { remote.press(.down) }
        press(.left, atMost: 7, toReach: face)
        XCTAssertTrue(face.hasFocus, app.debugDescription)
        captureScreen(named: "directors-row")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["A Bear in London"].waitForExistence(timeout: 10))
        goBack(to: face, in: app)

        let all = app.buttons["See All Directors"].firstMatch
        press(.right, atMost: 9, toReach: all)
        XCTAssertTrue(all.hasFocus)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Every color but green"].firstMatch.waitForExistence(timeout: 10))
        captureScreen(named: "directors-page")
    }

    /// A TV can't open a review, so it shows a code for the phone.
    func testAReviewOffersACodeForThePhone() {
        let app = launched()
        moveToTab("Movies", in: app)
        XCTAssertTrue(app.buttons["Arrival"].waitForExistence(timeout: 10))
        remote.press(.down)
        if !app.buttons["Arrival"].hasFocus { remote.press(.left) }
        remote.press(.select)
        let review = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Robin Vale'")).firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 10), app.debugDescription)
        press(.down, atMost: 4, toReach: review)
        XCTAssertTrue(review.hasFocus, app.debugDescription)
        captureScreen(named: "critics")
        remote.press(.select)
        XCTAssertTrue(app.images["QR code that opens the review"].waitForExistence(timeout: 5), app.debugDescription)
        captureScreen(named: "review")
        goBack(to: review, in: app)
        let ask = app.buttons["Ask Claude"]
        press(.down, atMost: 8, toReach: ask)
        XCTAssertTrue(ask.hasFocus, app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Suggested by Claude, which can be wrong"].waitForExistence(timeout: 10), app.debugDescription)
        // Focus goes to the first film, not back to the top of the page.
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume'")).firstMatch
        _ = resume.wait(for: \.hasFocus, toEqual: true, timeout: 2)
        XCTAssertFalse(resume.hasFocus)
        captureScreen(named: "where-to-go-next")
    }

    /// Written only when asked for; the remote stays with it, and goes on to the films it names.
    func testAMoviePageIntroducesTheFilmWhenAsked() {
        let app = launched()
        moveToTab("Movies", in: app)
        XCTAssertTrue(app.buttons["Arrival"].waitForExistence(timeout: 10))
        remote.press(.down)
        if !app.buttons["Arrival"].hasFocus { remote.press(.left) }
        remote.press(.select)
        let about = app.buttons["About This Film"]
        XCTAssertTrue(about.waitForExistence(timeout: 10), app.debugDescription)
        press(.down, atMost: 6, toReach: about)
        XCTAssertTrue(about.hasFocus, app.debugDescription)
        captureScreen(named: "notes-before")
        remote.press(.select)
        let film = app.buttons.matching(NSPredicate(format: "label CONTAINS 'borrowed for the opening'")).firstMatch
        XCTAssertTrue(film.waitForExistence(timeout: 15), app.debugDescription)
        // Focus stays with the notes, not back at the top of the page.
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume'")).firstMatch.hasFocus)
        captureScreen(named: "notes-done")
        // All of it can be read without pressing anything.
        let notes = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'It can be wrong'")).firstMatch
        XCTAssertTrue(notes.exists, app.debugDescription)
        XCTAssertLessThanOrEqual(notes.frame.maxY, app.frame.maxY)
        remote.press(.down)
        XCTAssertTrue(film.wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
        captureScreen(named: "notes-films")
    }

    func testAShowPageListsItsEpisodes() {
        let app = launched()
        moveToTab("Shows", in: app)
        let bear = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'The Bear'")).firstMatch
        XCTAssertTrue(bear.waitForExistence(timeout: 10))
        remote.press(.down)
        remote.press(.select)
        let episode = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Pasta'")).firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 10))
    }

    /// Holding Right winds on with the picture, another press goes faster, Back
    /// goes back to where it was, and the centre plays from there.
    func testHoldingWindsTheFilm() throws {
        let movie = try TestMovie()
        defer { movie.server.stop() }
        let app = launched(["CHURN_DEMO_MOVIE": movie.address, "CHURN_DEMO_POSITION": "300"])
        openPaddington(in: app)
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume from 5:'")).firstMatch
        XCTAssertTrue(resume.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(movie.isOnScreen(), "The movie's picture never appeared.")

        let winding = app.descendants(matching: .any)["winding"]
        remote.press(.right, forDuration: 1.5)
        XCTAssertTrue(winding.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(winding.label, "Fast-forwarding")
        captureScreen(named: "winding")
        remote.press(.right)
        RunLoop.current.run(until: .now + 1)
        captureScreen(named: "winding-faster")
        remote.press(.menu)
        XCTAssertTrue(winding.waitForNonExistence(timeout: 5))
        XCTAssertTrue(movie.isOnScreen(), "Back left the film as well as the winding.")

        remote.press(.left, forDuration: 1)
        XCTAssertTrue(winding.waitForExistence(timeout: 5), "It never wound a second time.")
        XCTAssertEqual(winding.label, "Rewinding")
        remote.press(.right)
        remote.press(.select)
        XCTAssertTrue(winding.waitForNonExistence(timeout: 5))
        XCTAssertTrue(movie.isOnScreen())
        // Apple's controls have the remote again.
        closePlayer(showing: movie)
    }

    /// Play shows the picture, and Back offers to go on from there.
    func testPlayingAMovieThenGoingOnFromThere() throws {
        let movie = try TestMovie()
        defer { movie.server.stop() }
        let app = launched(["CHURN_DEMO_MOVIE": movie.address])
        openPaddington(in: app)
        let play = app.buttons["Play"].firstMatch
        XCTAssertTrue(play.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
        XCTAssertFalse(movie.isOnScreen(timeout: 0))
        remote.press(.select)
        XCTAssertTrue(movie.isOnScreen(), "The movie's picture never appeared.")
        captureScreen(named: "playing")
        // Long enough to have somewhere to go on from.
        RunLoop.current.run(until: .now + 3)

        closePlayer(showing: movie)
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume'")).firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 8), app.debugDescription)
    }

    /// Swiping down while a film plays has What to Notice beside the film's information.
    func testAFilmsInformationHasWhatToNotice() throws {
        let movie = try TestMovie()
        defer { movie.server.stop() }
        let app = launched(["CHURN_DEMO_MOVIE": movie.address])
        openPaddington(in: app)
        XCTAssertTrue(app.buttons["Play"].firstMatch.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(movie.isOnScreen(), "The movie's picture never appeared.")
        // Down opens the first tab, the film's own information.
        // The panel dismisses itself. Read both labels in one frame and
        // move immediately, before spending any time looking for the next tab.
        remote.press(.down)
        XCTAssertTrue(seesOnScreen("odd jobs", "What to Notice"), "Missing film information or notice tab.")
        captureScreen(named: "notice-tabs")
        remote.press(.right)
        XCTAssertTrue(seesOnScreen("Ask Claude"))
        XCTAssertTrue(movie.isOnScreen(timeout: 1), "The film should carry on behind it.")
        remote.press(.down)
        captureScreen(named: "notice-ask")
        remote.press(.select)
        // The last line of it, so all of it fits.
        let read = seesOnScreen("It can be wrong", timeout: 25)
        captureScreen(named: "notice-reading")
        XCTAssertTrue(read)
    }

    /// Reads the picture for words: the player doesn't list its panels' elements for tests.
    private func seesOnScreen(_ words: String..., timeout: TimeInterval = 10) -> Bool {
        let end = Date.now + timeout
        repeat {
            if let screen = XCUIScreen.main.screenshot().image.cgImage {
                let request = VNRecognizeTextRequest()
                request.usesLanguageCorrection = false
                try? VNImageRequestHandler(cgImage: screen).perform([request])
                let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                if words.allSatisfy({ word in lines.contains { $0.localizedCaseInsensitiveContains(word) } }) { return true }
            }
            RunLoop.current.run(until: .now + 0.25)
        } while Date.now < end
        return false
    }

    /// A film with commentaries says so, and choosing one plays the film.
    func testAMovieIsPlayedWithACommentary() throws {
        let movie = try TestMovie()
        defer { movie.server.stop() }
        let app = launched(["CHURN_DEMO_MOVIE": movie.address])
        openPaddington(in: app)
        XCTAssertTrue(app.buttons["Play"].firstMatch.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
        let commentary = app.buttons["Commentary"].firstMatch
        XCTAssertTrue(commentary.waitForExistence(timeout: 10), app.debugDescription)
        // Past Trailer, which is beside Play.
        remote.press(.right)
        remote.press(.right)
        // A menu's focus is on something inside its button.
        let focused = commentary.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        XCTAssertTrue(focused.waitForExistence(timeout: 5), app.debugDescription)
        captureScreen(named: "commentary")
        remote.press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["Director's Commentary"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        captureScreen(named: "commentary menu")
        remote.press(.select)
        XCTAssertTrue(movie.isOnScreen(), "The movie's picture never appeared.")
    }

    /// An extra track nobody named can still be chosen.
    func testAMovieIsPlayedWithAnUnnamedTrack() throws {
        let movie = try TestMovie()
        defer { movie.server.stop() }
        let app = launched(["CHURN_DEMO_MOVIE": movie.address, "CHURN_DEMO_COMMENTARY": "0"])
        openPaddington(in: app)
        XCTAssertTrue(app.buttons["Play"].firstMatch.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
        let other = app.buttons["Other Audio"].firstMatch
        XCTAssertTrue(other.waitForExistence(timeout: 10), app.debugDescription)
        captureScreen(named: "movie page")
        // Past Trailer, which is beside Play.
        remote.press(.right)
        remote.press(.right)
        let focused = other.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        XCTAssertTrue(focused.waitForExistence(timeout: 5), app.debugDescription)
        captureScreen(named: "other audio")
        remote.press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["Track 4: English, stereo"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        captureScreen(named: "other audio menu")
        remote.press(.select)
        XCTAssertTrue(movie.isOnScreen(), "The movie's picture never appeared.")
    }

    /// The trailer plays in the app, and Back returns to the movie's page.
    func testATrailerPlaysAndBackReturnsToThePage() throws {
        let movie = try TestMovie()
        defer { movie.server.stop() }
        let app = launched(["CHURN_DEMO_MOVIE": movie.address])
        openPaddington(in: app)
        XCTAssertTrue(app.buttons["Play"].firstMatch.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
        let trailer = app.buttons["Trailer"].firstMatch
        XCTAssertTrue(trailer.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<3 where !trailer.hasFocus {
            remote.press(.right)
            _ = trailer.wait(for: \.hasFocus, toEqual: true, timeout: 2)
        }
        captureScreen(named: "trailer button")
        remote.press(.select)
        XCTAssertTrue(movie.isOnScreen(), "The trailer's picture never appeared.")
        captureScreen(named: "trailer")
        closePlayer(showing: movie)
        XCTAssertTrue(trailer.wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
    }

    /// While Churn gets a trailer the movie's name is there, and Back gives up on it.
    func testATrailerOnItsWayCanBeLeft() {
        let app = launched(["CHURN_DEMO_TRAILER_WAIT": "600"])
        openPaddington(in: app)
        XCTAssertTrue(app.buttons["Play"].firstMatch.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
        let trailer = app.buttons["Trailer"].firstMatch
        XCTAssertTrue(trailer.waitForExistence(timeout: 10), app.debugDescription)
        remote.press(.right)
        XCTAssertTrue(trailer.wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
        remote.press(.select)
        let slow = app.staticTexts["The first time takes a few seconds."].firstMatch
        XCTAssertTrue(slow.waitForExistence(timeout: 15), app.debugDescription)
        captureScreen(named: "trailer wait")
        remote.press(.menu)
        XCTAssertTrue(trailer.wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
    }

    /// The bookmark beside Play saves a movie, and Home has it in a row.
    func testAMovieIsSavedForLaterFromItsPage() throws {
        let app = launched(["CHURN_DEMO_SAVED": "1"])
        openPaddington(in: app)
        XCTAssertTrue(app.buttons["Play"].firstMatch.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
        let save = app.buttons["Watch Later"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<4 where !save.hasFocus {
            remote.press(.right)
            _ = save.wait(for: \.hasFocus, toEqual: true, timeout: 2)
        }
        remote.press(.select)
        XCTAssertTrue(save.wait(for: \.isSelected, toEqual: true, timeout: 5), app.debugDescription)
        captureScreen(named: "saved")
        goBack(to: app.buttons["Paddington 2"].firstMatch, in: app)
        moveToTab("Home", going: .left, in: app)
        XCTAssertTrue(app.staticTexts["Watch Later"].waitForExistence(timeout: 10), app.debugDescription)
        let saved = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Perfect Days'")).firstMatch
        for _ in 0..<6 where !saved.isHittable { remote.press(.down) }
        captureScreen(named: "watch later at home")
        XCTAssertTrue(saved.exists, app.debugDescription)
    }

    /// Closed near its end, a movie is asked about, and one press answers.
    func testAFinishedMovieIsAskedAboutWithOnePress() throws {
        let movie = try TestMovie()
        defer { movie.server.stop() }
        let app = launched(["CHURN_DEMO_MOVIE": movie.address, "CHURN_DEMO_POSITION": "560"])
        openPaddington(in: app)
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume from 9:'")).firstMatch
        XCTAssertTrue(resume.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
        captureScreen(named: "thumbs")
        remote.press(.select)
        XCTAssertTrue(movie.isOnScreen(), "The movie's picture never appeared.")
        closePlayer(showing: movie)

        let question = app.staticTexts["What did you think of Paddington 2?"]
        XCTAssertTrue(question.waitForExistence(timeout: 10), app.debugDescription)
        captureScreen(named: "question")
        // A press before the question has the focus is lost.
        func answer(_ label: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label == %@ AND hasFocus == true", label)).firstMatch
        }
        XCTAssertTrue(answer("I Liked It").waitForExistence(timeout: 5), app.debugDescription)
        remote.press(.right)
        XCTAssertTrue(answer("I Loved It").waitForExistence(timeout: 5), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(question.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["I Loved It"].wait(for: \.isSelected, toEqual: true, timeout: 5), app.debugDescription)
        captureScreen(named: "rated")
    }

    // MARK: Helpers

    private func openPaddington(in app: XCUIApplication) {
        moveToTab("Movies", in: app)
        let paddington = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Paddington 2'")).firstMatch
        XCTAssertTrue(paddington.waitForExistence(timeout: 10))
        remote.press(.down)
        press(.right, atMost: 4, toReach: paddington)
        XCTAssertTrue(paddington.hasFocus, app.debugDescription)
        remote.press(.select)
    }

    /// The first Back may only hide the player's controls. Once the player
    /// has closed, another would leave the page.
    private func closePlayer(showing movie: TestMovie) {
        var closed = false
        for _ in 0..<2 where !closed {
            remote.press(.menu)
            closed = movie.isOnScreen(false, timeout: 4)
        }
        XCTAssertTrue(closed, "The player is still on the screen.")
    }

    func testAnIPhoneIsAllowedToPlay() {
        let app = launched(["CHURN_DEMO_PHONE": "1"])
        let allow = app.buttons["Allow"].firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout: 20), app.debugDescription)
        captureScreen(named: "phone-question")
        for _ in 0..<3 where !allow.wait(for: \.hasFocus, toEqual: true, timeout: 2) { remote.press(.right) }
        XCTAssertTrue(allow.hasFocus)
        remote.press(.select)
        XCTAssertTrue(allow.waitForNonExistence(timeout: 10))
        // The player covers Home.
        let covered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == false"),
                                                object: app.tabBars.buttons["Home"])
        XCTAssertEqual(XCTWaiter.wait(for: [covered], timeout: 15), .completed)
    }

    /// A show with nothing downloading was a dead end here: pressing it did nothing.
    func testAShowOnItsWayOpensItsSeasons() {
        let app = launched(["CHURN_DEMO_ARRIVALS": "1"])
        let tile = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Severance' AND label CONTAINS 'Choose seasons'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 20), app.debugDescription)
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Arrival, Ready to watch'")).firstMatch
        step(.down, atMost: 12, toReach: first)
        step(.right, atMost: 6, toReach: tile)
        picture("choose-seasons")
        remote.press(.select)
        XCTAssertTrue(app.buttons["Get All Seasons"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        picture("choose-seasons-page")
    }

    /// Each button goes away once pressed: the remote must still have somewhere to be.
    func testACinemaCopyIsAskedAboutAndItsDownloadStopped() {
        let app = launched(["CHURN_DEMO_CINEMA": "1"])
        moveToTab("Search", in: app)
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10))
        remote.press(.down)
        app.searchFields.firstMatch.typeText("dune")
        // Discover, which was here before the results, has posters of it too.
        XCTAssertTrue(app.buttons["Genres"].firstMatch.waitForNonExistence(timeout: 10), app.debugDescription)
        let dune = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Dune'")).firstMatch
        XCTAssertTrue(dune.waitForExistence(timeout: 10), app.debugDescription)
        press(.down, atMost: 8, toReach: dune)
        remote.press(.select)
        choose("Download", in: app)
        picture("download question")
        choose("Download", in: app)
        XCTAssertTrue(app.buttons["Cinema copy only"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        picture("cinema copy only")
        choose("Cinema copy only", in: app)
        XCTAssertTrue(app.buttons["Look Again"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        picture("cinema question")
        choose("Download Anyway", in: app)
        XCTAssertTrue(app.buttons["Stop Download"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        picture("downloading")
        choose("Stop Download", in: app)
        XCTAssertTrue(app.staticTexts["It stops for everyone in your household."].waitForExistence(timeout: 10), app.debugDescription)
        picture("stop question")
        choose("Stop Download", in: app)
        XCTAssertTrue(app.buttons["Try again"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(app.buttons["Stop Download"].exists)
        picture("stopped")
        reach("Try again", in: app)
    }

    /// Moves to a button, whichever way it lies, and presses it.
    private func choose(_ label: String, in app: XCUIApplication) {
        reach(label, in: app)
        remote.press(.select)
    }

    private func reach(_ label: String, in app: XCUIApplication) {
        let focused = app.buttons.matching(NSPredicate(format: "label == %@ AND hasFocus == true", label)).firstMatch
        for direction in [XCUIRemote.Button.left, .up, .up, .left, .down, .down, .down] where !focused.waitForExistence(timeout: 2) {
            remote.press(direction)
        }
        XCTAssertTrue(focused.waitForExistence(timeout: 2), app.debugDescription)
    }

    private func picture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Presses until the element has focus, looking before each press so as
    /// not to pass it. The caller says what should have focus at the end.
    private func press(_ button: XCUIRemote.Button, atMost presses: Int, toReach element: XCUIElement) {
        for _ in 0..<presses where !(element.exists && element.hasFocus) { remote.press(button) }
    }

    /// One press at a time, waiting for each: pressed too fast, a TV loses some.
    private func step(_ button: XCUIRemote.Button, atMost presses: Int, toReach element: XCUIElement) {
        for _ in 0..<presses where !element.wait(for: \.hasFocus, toEqual: true, timeout: 1) { remote.press(button) }
        XCTAssertTrue(element.wait(for: \.hasFocus, toEqual: true, timeout: 2), XCUIApplication().debugDescription)
    }

    /// Back, and wait for the page underneath to have focus again: a press
    /// while the old one is still closing is lost.
    private func goBack(to element: XCUIElement, in app: XCUIApplication) {
        remote.press(.menu)
        XCTAssertTrue(element.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
    }

    private func launched(_ extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment.merge(extra) { $1 }
        app.launchEnvironment["CHURN_DEMO"] = "1"
        // The demo's real artwork comes from the internet; tests stay offline.
        app.launchEnvironment["CHURN_DEMO_IMAGES"] = "0"
        app.launch()
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume'")).firstMatch
        if !resume.waitForExistence(timeout: 20) {
            // The intro may still be playing: the remote's select skips it.
            remote.press(.select)
        }
        XCTAssertTrue(resume.waitForExistence(timeout: 20), "Pairing with the demo Churn didn't reach Home")
        return app
    }

    /// Up to the tab bar, then across until the tab has focus (a tvOS tab
    /// opens as it takes focus).
    private func moveToTab(_ name: String, going direction: XCUIRemote.Button = .right, in app: XCUIApplication) {
        remote.press(.up)
        let tab = app.tabBars.buttons[name]
        for _ in 0..<8 where !tab.hasFocus {
            remote.press(direction)
        }
        XCTAssertTrue(tab.hasFocus, "Couldn't move focus to \(name)")
    }
}
