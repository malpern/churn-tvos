import ActivityKit
import ChurnAPI
import UIKit

/// Starts, updates and ends the On Its Way Live Activity from what the app
/// knows. A Live Activity can only start while the app is open; after that
/// the app updates it whenever it looks (open, or in a background check).
@MainActor
final class OnItsWayActivity {
    static let shared = OnItsWayActivity()

    private var shown: OnItsWaySummary?

    private var running: Bool { !Activity<OnItsWayAttributes>.activities.isEmpty }

    /// - Parameters:
    ///   - moving: what is on its way now; nil ends the activity.
    ///   - arrived: what just arrived, shown for a while after the end.
    func show(_ moving: OnItsWaySummary?, arrived: OnItsWaySummary?) async {
        guard let moving else {
            shown = nil
            guard running else { return }
            if let arrived {
                await Self.end(ActivityContent(state: arrived, staleDate: nil),
                               .after(.now.addingTimeInterval(3600)))
            } else {
                await Self.end(nil, .immediate)
            }
            return
        }
        if let shown, Self.close(shown, moving) { return }
        // Shown as out of date if no update comes for a while after it should have finished.
        let stale = (moving.lead?.finishes ?? .now).addingTimeInterval(30 * 60)
        let content = ActivityContent(state: moving, staleDate: max(stale, .now.addingTimeInterval(30 * 60)))
        if running {
            await Self.update(content)
            shown = moving
        } else if ActivityAuthorizationInfo().areActivitiesEnabled,
                  UIApplication.shared.applicationState == .active,
                  (try? Activity.request(attributes: OnItsWayAttributes(), content: content)) != nil {
            shown = moving
        }
    }

    func endAll() async {
        shown = nil
        await Self.end(nil, .immediate)
    }

    // Off the main actor: an Activity can't be handed across from it.
    private nonisolated static func update(_ content: ActivityContent<OnItsWaySummary>) async {
        for activity in Activity<OnItsWayAttributes>.activities { await activity.update(content) }
    }

    private nonisolated static func end(_ content: ActivityContent<OnItsWaySummary>?,
                                        _ policy: ActivityUIDismissalPolicy) async {
        for activity in Activity<OnItsWayAttributes>.activities { await activity.end(content, dismissalPolicy: policy) }
    }

    /// Not worth an update: same titles at the same stages, and estimates
    /// that moved by less than a minute (the bars move on their own).
    private static func close(_ a: OnItsWaySummary, _ b: OnItsWaySummary) -> Bool {
        guard a.more == b.more, a.items.count == b.items.count else { return false }
        return zip(a.items, b.items).allSatisfy { x, y in
            x.key == y.key && x.stage == y.stage
                && abs((x.progress ?? 0) - (y.progress ?? 0)) < 0.05
                && near(x.finishes, y.finishes) && near(x.started, y.started)
        }
    }

    private static func near(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): abs(a.timeIntervalSince(b)) < 60
        default: false
        }
    }
}
