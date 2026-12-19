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

    @Test func modifiedArrowsStayWithTheSystem() {
        for flag in [NSEvent.ModifierFlags.command, .shift, .option, .control] {
            #expect(PlayerSeek.offset(key: .rightArrow, modifiers: flag) == nil)
            #expect(PlayerSeek.offset(key: .leftArrow, modifiers: flag) == nil)
        }
    }

    @Test func seekingRespectsMediaBounds() {
        #expect(PlayerSeek.target(position: 5, offset: -10, duration: 90) == 0)
        #expect(PlayerSeek.target(position: 83, offset: 10, duration: 90) == 90)
        #expect(PlayerSeek.target(position: 42.5, offset: -10, duration: 90) == 32.5)
        #expect(PlayerSeek.target(position: 42.5, offset: 10, duration: .nan) == 52.5)
        #expect(PlayerSeek.target(position: .nan, offset: 10, duration: 90) == nil)
    }
}
