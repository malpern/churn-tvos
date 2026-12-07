import BackgroundTasks
import ChurnAPI
import Observation
import UIKit
import UserNotifications

/// "Ready to watch" notifications: one per title that arrives, with its
/// poster. Permission is asked the first time someone gets a title, when the
/// reason is plain. While the app is closed, a background refresh looks now
/// and then (iOS decides when) as long as something is on its way.
@MainActor @Observable
final class ReadyNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ReadyNotifications()
    /// The background refresh's identifier, also listed in Info.plist.
    static let refreshTask = "com.malpern.churn.ready"

    /// The On Its Way entry a tapped notice asked to open.
    var opened: String?

    private var center: UNUserNotificationCenter { .current() }

    /// Asks once, the first time it matters.
    func askIfNeeded() async {
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    func post(_ arrivals: [Arrival], image: (String?) -> URL?) async {
        guard !arrivals.isEmpty,
              await center.notificationSettings().authorizationStatus == .authorized else { return }
        for arrival in arrivals {
            let notice = ReadyNotice(arrival)
            let content = UNMutableNotificationContent()
            content.title = notice.title
            content.body = notice.body
            content.sound = .default
            content.threadIdentifier = ReadyNotice.thread
            if let url = image(notice.imageUrl), let poster = await Self.poster(url, id: notice.id) {
                content.attachments = [poster]
            }
            try? await center.add(UNNotificationRequest(identifier: notice.id, content: content, trigger: nil))
        }
    }

    /// Clears notices already seen in On Its Way, or after signing out.
    func clear() {
        center.getDeliveredNotifications { delivered in
            let ids = delivered.map(\.request.identifier).filter { $0.hasPrefix(ReadyNotice.prefix) }
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
        }
    }

    /// The poster, saved where the notification can take it (it moves the file).
    private static func poster(_ url: URL, id: String) async -> UNNotificationAttachment? {
        // URLSession.shared sends Churn's session cookie, which signing in set.
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, UIImage(data: data) != nil else { return nil }
        let file = FileManager.default.temporaryDirectory
            .appending(path: "\(id.replacingOccurrences(of: ":", with: "-"))-\(UUID().uuidString).jpg")
        guard (try? data.write(to: file)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: "poster", url: file)
    }

    // MARK: Background checks

    /// Asks iOS for a look in a while; nothing is asked while nothing is on its way.
    func scheduleCheck(waiting: Bool) {
        guard waiting else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshTask)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTask)
        request.earliestBeginDate = .now.addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    // MARK: UNUserNotificationCenterDelegate

    /// While the app is open, still show it: the title may be on another tab.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard let key = ReadyNotice.key(fromId: response.notification.request.identifier) else { return }
        await MainActor.run { opened = key }
    }
}

/// Sets the notification delegate before launch finishes, so a tap that
/// launches the app is heard.
final class PhoneAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = ReadyNotifications.shared
        return true
    }
}
