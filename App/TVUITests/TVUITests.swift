import UIKit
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

    func testPairingShowsHome() {
        let app = launched()
        for tab in ["Home", "Movies", "Shows", "Search"] {
            XCTAssertTrue(app.tabBars.buttons[tab].exists || app.buttons[tab].exists, "\(tab) tab is missing")
        }
        // What was being watched leads Home, ready to resume.
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume'")).firstMatch.exists)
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
        let focused = arrival.screenshot()
        let focusedAttachment = XCTAttachment(screenshot: focused)
        focusedAttachment.name = "Arrival poster focused"
        add(focusedAttachment)
        XCTAssertTrue(try hasPosterOutline(focused))

        remote.press(.right)
        XCTAssertTrue(paddington.wait(for: \.hasFocus, toEqual: true, timeout: 5))
        XCTAssertFalse(arrival.hasFocus)
        let unfocused = arrival.screenshot()
        let unfocusedAttachment = XCTAttachment(screenshot: unfocused)
        unfocusedAttachment.name = "Arrival poster unfocused"
        add(unfocusedAttachment)
        XCTAssertFalse(try hasPosterOutline(unfocused))
        XCTAssertTrue(try hasPosterOutline(paddington.screenshot()))
    }

    /// Look for the bright vertical stroke and its dark backing on the same
    /// card before and after focus moves. The demo disables remote poster art.
    private func hasPosterOutline(_ screenshot: XCUIScreenshot) throws -> Bool {
        let image = try XCTUnwrap(screenshot.image.cgImage)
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

    // MARK: Helpers

    private func launched() -> XCUIApplication {
        let app = XCUIApplication()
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
    private func moveToTab(_ name: String, in app: XCUIApplication) {
        remote.press(.up)
        let tab = app.tabBars.buttons[name]
        for _ in 0..<8 where !tab.hasFocus {
            remote.press(.right)
        }
        XCTAssertTrue(tab.hasFocus, "Couldn't move focus to \(name)")
    }
}
