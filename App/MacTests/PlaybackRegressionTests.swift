import AppKit
import AVKit
import ChurnAPI
import Testing
@testable import Churn

/// Exercise the native controls with a private player, window, event handler
/// and notification center. No window is ordered on screen or made key.
@MainActor
@Suite struct PlaybackRegressionTests {
    @Test func windowedResumeAndSpaceAfterSeeking() async throws {
        try await resumeSeekAndToggleSpace(fullScreen: false)
    }

    @Test func fullScreenResumeAndSpaceAfterSeeking() async throws {
        try await resumeSeekAndToggleSpace(fullScreen: true)
    }

    private func resumeSeekAndToggleSpace(fullScreen: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "movie.mp4")
        try await makeVideo(url)

        let playback = MacPlayback()
        let player = playback.player
        player.isMuted = true
        let window = TestPlayerWindow()
        var handler: ((NSEvent) -> NSEvent?)?
        let host = PlayerHost(player: player, notifications: NotificationCenter()) {
            handler = $0
            return nil
        }
        window.contentView = host
        defer {
            player.pause()
            player.replaceCurrentItem(with: nil)
            window.contentView = nil
        }
        let handle = try #require(handler)
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        try await playback.resume(item, requested: nil, saved: Ticks.ticks(4187), runtimeTicks: Ticks.ticks(8006))

        // The timeline and Churn's seek bubble could both be right while
        // AVKit's actual elapsed label still said 00:00. Check before input.
        try await expectClock(host.video, seconds: 4187)
        if fullScreen { window.simulateFullScreen = true }

        func press(_ key: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: key))
            let unhandled = handle(event)
            #expect(unhandled == nil)
        }

        // AVKit can drop focus back onto the window during a paused seek.
        window.makeFirstResponder(nil)
        for (delta, target) in [(10, 4197), (-10, 4187), (30, 4217), (-30, 4187)] {
            var flags: NSEvent.ModifierFlags = [.function, .numericPad]
            if abs(delta) == 30 { flags.insert(.shift) }
            try press(delta > 0 ? 124 : 123, delta > 0 ? "\u{f703}" : "\u{f702}", flags)
            try await expectClock(host.video, seconds: target)
            #expect(player.timeControlStatus == .paused)
        }
        #expect(window.firstResponder === window)
        try press(49, " ")
        try await waitFor { player.currentTime().seconds >= 4188 }
        try press(49, " ")
        #expect(player.timeControlStatus == .paused)
        let paused = player.currentTime()
        try await expectClock(host.video, seconds: Int(paused.seconds.rounded()))
        #expect(player.currentTime() == paused)

        // A timeline scrub while paused must update the same clock.
        await player.seek(to: CMTime(value: 4211, timescale: 1), toleranceBefore: .zero, toleranceAfter: .zero)
        try await expectClock(host.video, seconds: 4211)
        #expect(player.timeControlStatus == .paused)
    }

    @Test func pointerIdleDuringFullScreenExit() async throws {
        let center = NotificationCenter()
        let controls = PlayerControls()
        let window = TestPlayerWindow()
        let host = PlayerHost(player: AVPlayer(), notifications: center, installMonitor: { _ in nil })
        window.contentView = host
        defer {
            controls.stop()
            window.contentView = nil
        }
        let buttons = try [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].map { kind in
            try #require(window.standardWindowButton(kind))
        }
        #expect(buttons.allSatisfy { $0.isHidden })
        let first = controls.pointerMoved { _ in }
        let last = controls.pointerMoved { delay in
            #expect(delay == .seconds(2))
            await first.value
            #expect(controls.visible)
        }
        host.showControls = controls.visible
        #expect(first.isCancelled)
        #expect(buttons.allSatisfy { !$0.isHidden })

        window.simulateFullScreen = true
        window.setContentSize(NSSize(width: 1470, height: 923))
        window.layoutIfNeeded()
        #expect(host.video.frame == host.bounds)
        #expect(host.video.frame.size == NSSize(width: 1470, height: 923))
        #expect(window.titlebarSeparatorStyle == .none)
        #expect(!host.video.showsFullScreenToggleButton)
        await last.value
        host.showControls = controls.visible
        #expect(!controls.visible)
        #expect(buttons.allSatisfy { !$0.isHidden }) // AppKit still owns them

        center.post(name: NSWindow.willExitFullScreenNotification, object: window)
        #expect(buttons.allSatisfy { $0.isHidden })
        window.simulateFullScreen = false
        for button in buttons { button.isHidden = false } // AppKit restores window state
        center.post(name: NSWindow.didExitFullScreenNotification, object: window)
        #expect(buttons.allSatisfy { $0.isHidden })
        controls.pointerMoved { _ in }
        host.showControls = controls.visible
        #expect(buttons.allSatisfy { !$0.isHidden })
    }

    private func expectClock(_ view: AVPlayerView, seconds: Int) async throws {
        let expected = Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond(padHourToLength: 2)))
        func displaysTime(_ node: NSView) -> Bool {
            guard !node.isHidden else { return false }
            if let field = node as? NSTextField, field.stringValue == expected { return true }
            return node.subviews.contains { displaysTime($0) }
        }
        try await waitFor("Expected native elapsed time \(expected)") {
            guard let time = view.player?.currentTime().seconds else { return false }
            return time.rounded() == Double(seconds) && displaysTime(view)
        }
    }

    private func waitFor(_ message: Comment = "Playback did not advance", _ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        try #require(ready(), message)
    }
}

private final class TestPlayerWindow: NSWindow {
    // AVKit builds its controls only for a visible window. Keep the entire
    // transition local, without entering a Space or sending global events.
    override var isVisible: Bool { true }
    override var isKeyWindow: Bool { true }
    override var occlusionState: NSWindow.OcclusionState { [.visible] }
    var simulateFullScreen = false
    override var styleMask: NSWindow.StyleMask {
        get { simulateFullScreen ? super.styleMask.union(.fullScreen) : super.styleMask }
        set { super.styleMask = newValue }
    }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
    }
}

/// A silent, synthetic movie with sparse frames outside the seek range.
private func makeVideo(_ url: URL) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 90,
    ])
    let frames = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
    try writer.start()
    writer.startSession(atSourceTime: .zero)
    var buffer = try CVMutablePixelBuffer(.init(pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
                                                size: .init(width: 160, height: 90)))
    buffer.accessUnsafeMutableRawPlaneBytes { planes in
        for plane in planes { plane.bytes.initializeMemory(as: UInt8.self, repeating: 0) }
    }
    let black = CVReadOnlyPixelBuffer(buffer)
    for second in [0] + Array(4140...4240) + [8005] {
        try await frames.append(black, with: CMTime(value: Int64(second), timescale: 1))
    }
    frames.finish()
    writer.endSession(atSourceTime: CMTime(value: 8006, timescale: 1))
    await writer.finishWriting()
    if let error = writer.error { throw error }
}
