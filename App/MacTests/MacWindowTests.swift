import AppKit
import ChurnAPI
import SwiftUI
import Testing
@testable import Churn

/// The signed-in window as a person meets it, against the demo Churn, in a
/// window of its own that is never on screen.
@MainActor
@Suite struct MacWindowTests {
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

    /// Home, signed in to the demo Churn in memory.
    private func signedInWindow(_ navigator: MacNavigator) async throws -> NSWindow {
        let model = PhoneModel(services: PhoneServices(
            transport: DemoServer(artwork: false), store: MemoryPairingStore(), defaults: freshDefaults(),
            cookies: MemoryCookieJar(), notices: FakeNotices(), activity: FakeActivity(),
            offline: OfflineLibrary(directory: freshFolder(), sessions: nil, artwork: StubChurn()),
            builtInServer: nil, demo: true, wait: { _ in try Task.checkCancellation() }))
        await model.start()
        model.signIn(presenting: FakeApprovalPage())
        try #require(await eventually(.seconds(30)) { model.phase == .ready })

        let window = OffscreenWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                                     styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                     backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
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
    var searchField: NSSearchField? {
        contentView?.superview.flatMap(Self.searchField(in:))
    }

    static func searchField(in view: NSView) -> NSSearchField? {
        (view as? NSSearchField) ?? view.subviews.lazy.compactMap(searchField(in:)).first
    }
}
