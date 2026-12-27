import Foundation
import Testing
import UserNotifications
@testable import Churn

/// Tapping a notice crashed Churn: iOS stops an app that says it has handled
/// a tap from anywhere but the main thread, and an `async` delegate method
/// did exactly that.
@MainActor
struct NoticeTapTests {
    @Test(arguments: [
        ["churnReady": ["key": "movie:329865"]],
        [:],
    ] as [[String: [String: String]]])
    func aTapIsAnsweredOnTheMainThread(userInfo: [String: [String: String]]) async throws {
        let response = try Self.tap(userInfo)
        let notices = ReadyNotifications()
        let onMain = await withCheckedContinuation { done in
            (notices as any UNUserNotificationCenterDelegate).userNotificationCenter?(
                .current(), didReceive: response) { done.resume(returning: Thread.isMainThread) }
        }
        #expect(onMain)
        #expect(notices.opened == userInfo["churnReady"]?["key"])
    }

    /// iOS alone makes these, so the test asks its own makers.
    private static func tap(_ userInfo: [String: [String: String]]) throws -> UNNotificationResponse {
        let content = UNMutableNotificationContent()
        content.userInfo = userInfo
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        let notice = try make(UNNotification.self, "notificationWithRequest:date:", request, Date.now as NSDate)
        return try make(UNNotificationResponse.self, "responseWithNotification:actionIdentifier:", notice,
                        UNNotificationDefaultActionIdentifier as NSString)
    }

    private static func make<Made: NSObject>(_ type: Made.Type, _ name: String, _ first: Any, _ second: Any) throws -> Made {
        let maker = NSSelectorFromString(name)
        try #require(type.responds(to: maker))
        let made = type.perform(maker, with: first, with: second)?.takeUnretainedValue()
        return try #require(made as? Made)
    }
}
