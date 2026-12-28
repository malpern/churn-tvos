import AppKit
import AVFoundation
import Testing
@testable import Churn

/// The arrow keys on a film 8006 seconds long, wound by hand, never on screen.
@MainActor
@Suite struct MacScanTests {
    private let player = AVPlayer()
    private let keyboard = Keyboard()
    private let scan: FilmScan
    private let keys: MacScanKeys

    init() async throws {
        scan = FilmScan(player: player)
        keys = MacScanKeys(scan) { [keyboard] in keyboard.down.contains($0) }
        let clip = try #require(Bundle(for: Anchor.self).url(forResource: "PlaybackClock", withExtension: "mp4"))
        let item = AVPlayerItem(url: clip)
        player.isMuted = true
        player.replaceCurrentItem(with: item)
        try await wait { item.status == .readyToPlay }
        await player.seek(to: CMTime(value: 4187, timescale: 1), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func wait(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !ready(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(ready())
    }

    private enum Key: UInt16 {
        case left = 123, right = 124, space = 49, escape = 53
        var text: String {
            switch self {
            case .left: "\u{f702}"
            case .right: "\u{f703}"
            case .space: " "
            case .escape: "\u{1b}"
            }
        }
    }

    @discardableResult
    private func press(_ key: Key, held: Bool = false, _ flags: NSEvent.ModifierFlags = []) throws -> Bool {
        keys.handle(try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: key.text, charactersIgnoringModifiers: key.text, isARepeat: held, keyCode: key.rawValue)))
    }

    private var at: Double { player.currentTime().seconds }

    /// A player window that counts as the one in front, without ever being shown.
    private final class FrontWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    /// Through the window's own listener, which is what decides who gets a key.
    @Test func theWindowLeavesArrowsAloneWhileSomeoneTypesOrNothingIsReady() throws {
        var listener: ((NSEvent) -> NSEvent?)?
        let host = PlayerHost(player: player, scan: scan, notifications: NotificationCenter(), installMonitor: {
            listener = $0
            return nil
        })
        let window = FrontWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
                                 styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            host.stopListening()
            window.contentView = nil
            window.close()
        }
        let right = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: Key.right.text,
            charactersIgnoringModifiers: Key.right.text, isARepeat: false, keyCode: Key.right.rawValue))
        #expect(right.window === window)
        let listen = try #require(listener)

        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        host.addSubview(text)
        #expect(window.makeFirstResponder(text))
        #expect(listen(right) === right)
        #expect(scan.skipped == nil)

        #expect(window.makeFirstResponder(nil))
        #expect(listen(right) == nil)
        #expect(scan.skipped == .init(seconds: 10, target: 4197))

        scan.stop()
        player.replaceCurrentItem(with: AVPlayerItem(url: URL(filePath: "/nonexistent.mp4")))
        #expect(listen(right) === right)
        #expect(scan.skipped == nil)
    }

    @Test func holdingAnArrowWithNothingToSkipInIsNotTaken() throws {
        player.replaceCurrentItem(with: nil)
        #expect(try !press(.right))
        #expect(try !press(.right, held: true))
        #expect(!scan.isOn)
    }

    @Test(arguments: [true, false]) func quickPressesAddUpAndShowAtOnce(playsAsItIs: Bool) async throws {
        scan.showsPicture = playsAsItIs
        for presses in 1...3 {
            try press(.right)
            // Nothing has been waited for: this is what the next frame shows.
            #expect(scan.skipped == .init(seconds: Double(presses * 10), target: Double(4187 + presses * 10)))
        }
        try await wait { at.rounded() == 4217 }
        try await Task.sleep(for: .milliseconds(600))
        #expect(!scan.isOn)
    }

    @Test func theOtherWayCountsAfreshFromWhereItWasGoing() async throws {
        try press(.right)
        try press(.right)
        try press(.left)
        #expect(scan.skipped == .init(seconds: -10, target: 4197))
        try await wait { at.rounded() == 4197 }
        try await wait { scan.skipped == nil }
        try press(.left)
        #expect(scan.skipped == .init(seconds: -10, target: 4187))
    }

    @Test(arguments: [true, false]) func aPlaceChosenWhileWindingGoesOnAsItWas(playing: Bool) async throws {
        if playing { player.play() }
        try #require(scan.begin(.forward, byItself: false))
        #expect(player.timeControlStatus == .paused)
        scan.go(to: 1000)
        #expect(!scan.isOn)
        #expect((player.rate > 0) == playing)
        try await wait { abs(at - 1000) < 5 }
    }

    @Test func windingTakesOverFromTheSkipItBeganWith() throws {
        try press(.right)
        scan.begin(.forward, byItself: false)
        #expect(scan.skipped == nil)
        #expect(scan.position == 4197)
    }

    @Test func holdingWindsOnAfterTheKeyIsLetGoUntilSpace() async throws {
        // The keyboard needn't repeat: some people turn that off.
        keyboard.down = [Key.right.rawValue]
        #expect(try press(.right))
        try await wait { scan.way == .forward }
        keyboard.down = []
        // Still held: the keyboard repeats, which is not another press.
        #expect(try press(.right, held: true))
        #expect(scan.speed == 1)
        try await wait { scan.position > 4200 }
        #expect(scan.place == 4187)
        #expect(player.timeControlStatus == .paused)
        let reached = scan.position
        #expect(try press(.space))
        #expect(!scan.isOn)
        try await wait { at >= reached - 1 }
        #expect(player.timeControlStatus != .paused)
        player.pause()
    }

    @Test func pressingAgainGoesFasterThenSlowAgainAndTheOtherArrowTurnsRound() throws {
        scan.begin(.forward, byItself: false)
        var travelled: [Double] = []
        for _ in 0..<4 {
            let before = scan.position
            scan.wind(for: 1)
            travelled.append((scan.position - before).rounded())
            try press(.right)
        }
        #expect(travelled == [10, 30, 60, 10])
        #expect(scan.speed == 2)
        try press(.left)
        #expect(scan.way == .back)
        #expect(scan.speed == 1)
    }

    @Test func escapeGoesBackToWhereItWas() async throws {
        scan.begin(.back, byItself: false)
        scan.wind(for: 60)
        #expect(scan.position == 3587)
        #expect(try press(.escape))
        #expect(!scan.isOn)
        try await wait { at.rounded() == 4187 }
        #expect(player.timeControlStatus == .paused)
        // Then Escape is the window's again, and Space the player's.
        #expect(try !press(.escape))
        #expect(try !press(.space))
    }

    @Test func itPlaysFromTheBeginningAndWaitsAtTheEnd() throws {
        scan.begin(.forward, byItself: false)
        scan.wind(for: 10_000)
        #expect(scan.isOn)
        #expect(scan.position == scan.duration - 1)
        try press(.left)
        scan.wind(for: 10_000)
        #expect(!scan.isOn)
        #expect(player.timeControlStatus != .paused)
        player.pause()
    }

    @Test func aFilmBeingConvertedKeepsItsPictureUntilItLands() async throws {
        scan.showsPicture = false
        scan.begin(.back, byItself: false)
        scan.wind(for: 3)
        #expect(scan.position == 4157)
        try await Task.sleep(for: .milliseconds(100))
        #expect(at == 4187)
        scan.finish(playing: false)
        try await wait { at == 4157 }
    }

    @Test func otherShortcutsStayWithTheSystem() throws {
        for flag in [NSEvent.ModifierFlags.command, .option, .control] {
            #expect(try !press(.right, held: true, flag))
        }
        #expect(!scan.isOn)
    }
}

private final class Anchor {}

@MainActor private final class Keyboard {
    var down: Set<UInt16> = []
}
