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
	@Test func explicitDestinationForMultiplePhonesAndBatchLimits() throws {
		let phones = try JSONDecoder().decode([DownloadPhone].self, from: Data(#"[{"id":"a","name":"iPhone"},{"id":"b","name":"iPhone"}]"#.utf8))
		#expect(SendMovies.initialPhone(phones).isEmpty)
		#expect(SendMovies.initialPhone([phones[0]]) == "a")
		#expect(!SendMovies.canSend(to: "", selected: ["movie"]))
		#expect(!SendMovies.canSend(to: "b", selected: []))
		#expect(SendMovies.canSend(to: "b", selected: Set((0..<50).map { String($0) })))
		#expect(!SendMovies.canSend(to: "b", selected: Set((0..<51).map { String($0) })))
	}

	@Test func onlyTheSendingWindowPresentsConfirmation() {
		let first = MacNavigator(), second = MacNavigator()
		first.phoneConfirmation = .init(session:0, text: "Queued")
		#expect([first, second].compactMap { $0.phoneConfirmation?.text } == ["Queued"])
		#expect(second.phoneConfirmation == nil)
	}

	@Test func lockedKeychainCanRetry() async {
		let api=StubChurn(), route="GET auth/session"
		let store = MemoryPairingStore(household())
		store.pairingTemporarilyUnavailable = true
		let model = PhoneModel(services: PhoneServices(
			transport: api, store: store, defaults: freshDefaults(),
			cookies: MemoryCookieJar(), notices: FakeNotices(), activity: FakeActivity(),
			offline: OfflineLibrary(directory: freshFolder(), sessions: nil, artwork: StubChurn()),
			builtInServer: nil, demo: false, wait: { _ in try Task.checkCancellation() }))
		await model.start()
		#expect(model.waitingForUnlock)
		store.pairingTemporarilyUnavailable = false
		api.answer(route,["authenticated":true])
		await model.start()
		#expect(model.retryLaunch)
		api.answer(route,["authenticated":true,"user":StubChurn.sam])
		await model.start()
		#expect(!model.waitingForUnlock)
		#expect(model.phase == .ready)
		#expect(store.deletes == 0)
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
