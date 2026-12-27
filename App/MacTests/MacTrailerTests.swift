import AppKit
import AVKit
import ChurnAPI
import SwiftUI
import Testing
@testable import Churn

/// The trailer's own sheet, from the button to closing it. No window is made key.
@MainActor
@Suite struct MacTrailerTests {
    private final class Marker {}

    @Test func aTrailerOpensPlaysAndCloses() async throws {
        let film = try #require(Bundle(for: Marker.self).url(forResource: "GreenMovie", withExtension: "mp4"))
        let client = ChurnClient(baseURL: Demo.baseURL, token: "demo-token", transport: DemoServer(movie: film.absoluteString))
        let title = TrailerOf(kind: .movie, title: "Arrival", tmdbId: 7)
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 1100, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: TrailerButton(trailer: try await client.trailer(of: title), title: title, art: nil, client: client)
                .frame(width: 1100, height: 700))
        window.orderBack(nil)
        defer { window.close() }

        try await Task.sleep(for: .milliseconds(200))
        try click(550, 350, in: window)
        try await wait("the sheet") { window.attachedSheet != nil }
        let sheet = try #require(window.attachedSheet)
        try await wait("the picture") { playerView(in: sheet.contentView)?.player?.currentItem?.status == .readyToPlay }
        let player = try #require(playerView(in: sheet.contentView)?.player)
        #expect(player.isMuted)
        try await wait("playback") { player.currentTime().seconds > 0 }

        try click(28, 28, in: sheet)
        try await wait("the page again") { window.attachedSheet == nil }
        try await wait("silence") { player.currentItem == nil }
    }

    private func wait(_ what: String, _ done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(15)
        while !done() {
            try #require(ContinuousClock.now < end, "Waited too long for \(what).")
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func playerView(in view: NSView?) -> AVPlayerView? {
        guard let view else { return nil }
        if let found = view as? AVPlayerView { return found }
        return view.subviews.lazy.compactMap { playerView(in: $0) }.first
    }

    /// Clicks a point measured from the window's top left, as a mouse would.
    private func click(_ x: CGFloat, _ y: CGFloat, in window: NSWindow) throws {
        window.layoutIfNeeded()
        let height = try #require(window.contentView).bounds.height
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: height - y), modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        // A button that tracks the mouse itself waits for the second event, so it goes first.
        NSApp.postEvent(try event(.leftMouseUp), atStart: false)
        window.sendEvent(try event(.leftMouseDown))
    }
}
