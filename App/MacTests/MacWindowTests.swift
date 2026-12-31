import AppKit
import AVKit
import ChurnAPI
import SwiftUI
import Testing
@testable import Churn

/// The signed-in window as a person meets it, against the demo Churn, in a
/// window of its own that is never on screen.
@MainActor
@Suite struct MacWindowTests {
    @Test(.timeLimit(.minutes(1))) func activeWindowsShareDownloadUpdates() async throws {
        let rig = await PhoneRig.ready()
        let tick = AsyncStream<Void>.makeStream()
        rig.model.downloadPause = { _ in
            for await _ in tick.stream { break }
        }
        defer {
            for id in rig.model.downloadWatchers { rig.model.watchDownloads(id, active: false) }
            tick.continuation.finish()
        }
        let before = rig.churn.requests.count
        rig.churn.answer("GET activity", ["items": [Fixture.downloading()]])
        let release = AsyncStream<Void>.makeStream()
        let started = rig.churn.suspend("GET activity", until: release.stream)
        defer { release.continuation.finish() }
        let windows = [offscreenWindow(), offscreenWindow()]
        defer { for window in windows { window.close() } }
        for (index, window) in windows.enumerated() {
            let page = Color.clear.watchesDownloads().environment(rig.model).environment(\.scenePhase, .active)
            window.contentViewController = NSHostingController(rootView: page)
            window.layoutIfNeeded()
            if index == 0 { for await _ in started { break } }
        }
        try await waitFor { rig.model.downloadWatchers.count == 2 }
        release.continuation.finish()
        try await waitFor { rig.model.downloads.items.count == 1 }
        let requests = rig.churn.requests.dropFirst(before)
        #expect(requests.filter { $0 == "GET activity" }.count == 1)
    }

    /// ⌘F asked for the cursor and nothing gave it, so typing moved the
    /// sidebar's selection instead of searching.
    @Test func findPutsTheCursorInTheSearchField() async throws {
        let navigator = MacNavigator()
        let window = try await signedInWindow(navigator)
        defer { window.close() }
        #expect(!isSearching(window))

        navigator.show(.find)
        try await waitFor { isSearching(window) }

        // Again from another section, with the search field left.
        navigator.show(.movies)
        window.makeFirstResponder(nil)
        #expect(!isSearching(window))
        navigator.show(.find)
        try await waitFor { isSearching(window) }
    }

    @Test func findShowsAHiddenToolbar() async throws {
        let navigator = MacNavigator()
        let window = try await signedInWindow(navigator)
        defer { window.close() }
        window.toolbar?.isVisible = false
        #expect(window.toolbar?.isVisible == false)

        navigator.show(.find)
        try await waitFor { window.toolbar?.isVisible == true && isSearching(window) }
    }

    /// What to Notice is with the controls while a film is paused, and never over one that is playing.
    @Test func pausingAFilmOffersWhatToNotice() async throws {
        let clip = try #require(Bundle(for: OffscreenWindow.self).url(forResource: "PlaybackClock", withExtension: "mp4"))
        let model = try await signedInModel(movie: clip.absoluteString)
        let window = offscreenWindow()
        window.contentViewController = NSHostingController(
            rootView: MacPlayerWindow(request: PlayRequest(itemId: "j2", title: "Paddington 2")).environment(model))
        window.setContentSize(NSSize(width: 1000, height: 600))
        defer { window.close() }
        try await waitFor { window.playerView?.player?.timeControlStatus == .playing }
        let player = try #require(window.playerView?.player)
        player.isMuted = true
        #expect(!offersNotes(in: window))

        player.pause()
        try await waitFor { offersNotes(in: window) }
        player.play()
        try await waitFor { !offersNotes(in: window) }
        player.pause()
    }

    /// Whether a click at the bottom left, above the player's bar, is for What to Notice rather than
    /// the film. A picture taken off screen would do, but has none of the window's glass.
    private func offersNotes(in window: NSWindow) -> Bool {
        window.layoutIfNeeded()
        guard let view = window.contentView, let player = window.playerView else { return false }
        let point = NSPoint(x: 77, y: view.isFlipped ? view.bounds.height - 88 : 88)
        guard let hit = view.hitTest(view.convert(point, to: view.superview)) else { return false }
        return !hit.isDescendant(of: player)
    }

    /// Signed in to the demo Churn in memory.
    private func signedInModel(movie: String? = nil) async throws -> PhoneModel {
        let model = PhoneModel(services: PhoneServices(
            transport: DemoServer(artwork: false, movie: movie), store: MemoryPairingStore(), defaults: freshDefaults(),
            cookies: MemoryCookieJar(), notices: FakeNotices(), activity: FakeActivity(),
            offline: OfflineLibrary(directory: freshFolder(), sessions: nil, artwork: StubChurn()),
            builtInServer: nil, demo: true, wait: { _ in try Task.checkCancellation() }))
        await model.start()
        model.signIn(presenting: FakeApprovalPage())
        try #require(await eventually(.seconds(30)) { model.phase == .ready })
        return model
    }

    private func offscreenWindow() -> NSWindow {
        let window = OffscreenWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                                     styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                     backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    /// Home, signed in.
    private func signedInWindow(_ navigator: MacNavigator) async throws -> NSWindow {
        let model = try await signedInModel()
        let window = offscreenWindow()
        window.contentViewController = NSHostingController(rootView: MacMainView(navigator: navigator).environment(model))
        // The search field arrives with the toolbar.
        try await waitFor { window.toolbar != nil && window.searchField != nil }
        return window
    }

    private func waitFor(_ ready: () -> Bool) async throws {
        try #require(await eventually(.seconds(10), ready))
    }

    /// Typing goes to a search field's shared editor, whose delegate is the field.
    private func isSearching(_ window: NSWindow) -> Bool {
        (window.firstResponder as? NSTextView)?.delegate is NSSearchField
    }
}

/// Takes the keyboard's focus as the front window would, without being on
/// screen or taking it from whoever is using this Mac.
private final class OffscreenWindow: NSWindow {
    override var isVisible: Bool { true }
    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}

private extension NSWindow {
    var playerView: AVPlayerView? { contentView.flatMap(Self.playerView(in:)) }

    private static func playerView(in view: NSView) -> AVPlayerView? {
        (view as? AVPlayerView) ?? view.subviews.lazy.compactMap(playerView(in:)).first
    }

    var searchField: NSSearchField? {
        contentView?.superview.flatMap(Self.searchField(in:))
    }

    static func searchField(in view: NSView) -> NSSearchField? {
        (view as? NSSearchField) ?? view.subviews.lazy.compactMap(searchField(in:)).first
    }
}
