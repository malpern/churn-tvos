import AppKit
import Testing
@testable import Churn

@Suite struct PlayerSeekTests {
    @Test func arrowKeysUseTenSecondSteps() {
        // AppKit adds function and numericPad flags to arrow events.
        #expect(PlayerSeek.offset(key: .leftArrow, modifiers: [.function, .numericPad]) == -10)
        #expect(PlayerSeek.offset(key: .rightArrow, modifiers: []) == 10)
        #expect(PlayerSeek.offset(key: .upArrow, modifiers: []) == nil)
        #expect(PlayerSeek.offset(key: nil, modifiers: []) == nil)
    }

    @Test func shiftArrowsUseThirtySecondSteps() {
        #expect(PlayerSeek.offset(key: .leftArrow, modifiers: [.shift, .function, .numericPad]) == -30)
        #expect(PlayerSeek.offset(key: .rightArrow, modifiers: .shift) == 30)
        #expect(PlayerSeek.offset(key: .downArrow, modifiers: .shift) == nil)
    }

    @Test func otherShortcutsStayWithTheSystem() {
        for flag in [NSEvent.ModifierFlags.command, .option, .control] {
            #expect(PlayerSeek.offset(key: .rightArrow, modifiers: flag) == nil)
            #expect(PlayerSeek.offset(key: .leftArrow, modifiers: flag) == nil)
            #expect(PlayerSeek.offset(key: .rightArrow, modifiers: [flag, .shift]) == nil)
        }
    }

    @Test func doubleClickLeavesControlsAndLetterboxingAlone() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 400)
        let video = bounds.insetBy(dx: 60, dy: 0)
        #expect(PlayerSeek.isVideoPoint(CGPoint(x: 400, y: 200), bounds: bounds, video: video))
        #expect(!PlayerSeek.isVideoPoint(CGPoint(x: 40, y: 200), bounds: bounds, video: video))
        #expect(!PlayerSeek.isVideoPoint(CGPoint(x: 400, y: 20), bounds: bounds, video: video))
        #expect(!PlayerSeek.isVideoPoint(CGPoint(x: 710, y: 380), bounds: bounds, video: video))
    }

    @Test func timestampsUseActualPlaybackSeconds() {
        #expect(PlayerSeek.clock(0) == "0:00")
        #expect(PlayerSeek.clock(156.57) == "2:37")
        #expect(PlayerSeek.clock(3602.1) == "1:00:02")
        #expect(PlayerSeek.clock(-1) == nil)
        #expect(PlayerSeek.clock(.nan) == nil)
        #expect(PlayerSeek.clock(.infinity) == nil)
    }

    @Test func seekingRespectsMediaBounds() {
        #expect(PlayerSeek.target(position: 5, offset: -10, duration: 90) == 0)
        #expect(PlayerSeek.target(position: 83, offset: 10, duration: 90) == 90)
        #expect(PlayerSeek.target(position: 42.5, offset: -10, duration: 90) == 32.5)
        #expect(PlayerSeek.target(position: 42.5, offset: 10, duration: .nan) == 52.5)
        #expect(PlayerSeek.target(position: .nan, offset: 10, duration: 90) == nil)
    }
}
