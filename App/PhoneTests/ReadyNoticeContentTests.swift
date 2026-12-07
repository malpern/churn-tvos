import ChurnAPI
import Foundation
import Testing
import UserNotifications
@testable import Churn

/// What a "ready to watch" notice says, and how loudly.
@MainActor
@Suite struct ReadyNoticeContentTests {
    private func dune() throws -> ReadyNotice {
        let result: SearchResult = try decode(Fixture.dune)
        return ReadyNotice(Arrival(result, at: Date(timeIntervalSince1970: 0)))
    }

    @Test func getsThroughAFocusThatAllowsTimeSensitiveNotices() throws {
        #expect(ReadyNotifications.content(try dune()).interruptionLevel == .timeSensitive)
    }

    @Test func saysWhatArrived() throws {
        let dune = try dune()
        let content = ReadyNotifications.content(dune)
        #expect(content.title == dune.title)
        #expect(content.body == dune.body)
        #expect(content.threadIdentifier == ReadyNotice.thread)
    }
}
