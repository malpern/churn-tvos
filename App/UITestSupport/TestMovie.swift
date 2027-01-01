import XCTest

/// Ten minutes of plain green, served from this machine by the test itself.
/// The demo plays and downloads it as Paddington 2, so nothing comes from the
/// internet and a test can see on the screen that the picture arrived.
@MainActor
final class TestMovie {
    let server: OfflineFixtureServer
    /// Goes to the demo as CHURN_DEMO_MOVIE.
    let address: String

    init(_ delivery: OfflineFixtureServer.Asset.Delivery = .immediate) throws {
        let file = try XCTUnwrap(Bundle(for: TestMovie.self).url(forResource: "GreenMovie", withExtension: "mp4"))
        server = try OfflineFixtureServer(assets: ["/movie.mp4": .init(bytes: Data(contentsOf: file), type: "video/mp4", delivery: delivery)])
        let end = Date.now + 5
        while server.baseURL == nil, server.failure == nil, Date.now < end { RunLoop.current.run(until: .now + 0.02) }
        address = try XCTUnwrap(server.baseURL, server.failure ?? "The test's server has no port").appending(path: "movie.mp4").absoluteString
        TapsWhilePlaying.dontWaitForAnimations(during: self)
    }

    /// Waits until the middle of the screen is the movie's green, or isn't.
    func isOnScreen(_ expected: Bool = true, timeout: TimeInterval = 20) -> Bool {
        Self.isOnScreen(expected, timeout: timeout)
    }

    /// The same, for a test whose own server has the movie.
    static func isOnScreen(_ expected: Bool = true, timeout: TimeInterval = 20) -> Bool {
        let end = Date.now + timeout
        repeat {
            if isGreen(XCUIScreen.main.screenshot()) == expected { return true }
            RunLoop.current.run(until: .now + 0.25)
        } while Date.now < end
        return false
    }

    /// Averages a patch above the middle, clear of a player's own buttons.
    private static func isGreen(_ screenshot: XCUIScreenshot) -> Bool {
        guard let screen = screenshot.image.cgImage else { return false }
        let size = CGFloat(min(screen.width, screen.height)) / 20
        let patch = CGRect(x: CGFloat(screen.width) * 0.3, y: CGFloat(screen.height) / 2 - size * 1.5, width: size, height: size)
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let image = screen.cropping(to: patch.integral),
              let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let (red, green, blue) = (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
        return green > 60 && green > red * 2 && green > blue + 30
    }
}
