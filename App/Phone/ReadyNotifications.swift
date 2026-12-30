import ChurnAPI
import Observation
import UserNotifications
#if os(iOS)
import BackgroundTasks
import UIKit
#else
import AppKit
#endif

/// "Ready to watch" notifications: one per title that arrives, with its
/// poster. Permission is asked the first time someone gets a title, when the
/// reason is plain. While the app is closed, Churn pushes the same notice, and
/// a background refresh looks now and then (iOS decides when) as long as
/// something is on its way, for a Churn that can't push.
@MainActor @Observable
final class ReadyNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ReadyNotifications()
    /// The background refresh's identifier, also listed in Info.plist.
    static let refreshTask = "com.malpern.churn.ready"

    /// The arrival a tapped notice asked to open.
    var opened: String?

	@ObservationIgnored private var generation = 0
    private var center: UNUserNotificationCenter { .current() }

    /// Asks once, the first time it matters.
    func askIfNeeded() async {
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

	static func submit(_ add: () async throws -> Void, valid: () -> Bool = { true }) async throws -> Bool {
		try await add()
		// A successful submission may have sounded already, even at expiry.
		return valid()
	}

	func post(_ arrivals: [Arrival], valid: () -> Bool, image: (String?) -> URL?) async -> Set<String> {
		guard !arrivals.isEmpty, !Task.isCancelled else { return [] }
		let current = generation
		let status = await center.notificationSettings().authorizationStatus
		guard !Task.isCancelled, current == generation else { return [] }
		var permitted = status == .authorized || status == .provisional
		#if os(iOS)
		if status == .ephemeral { permitted = true }
		#endif
		guard permitted else {
			return status == .denied ? Set(arrivals.map(\.key)) : []
		}
		// One short artwork budget for the batch. Text delivery takes priority.
		let artworkDeadline = ContinuousClock.now.advanced(by: .milliseconds(650))
		var delivered = Set<String>()
        for arrival in arrivals {
			if Task.isCancelled || generation != current || !valid() { break }
            let notice = ReadyNotice(arrival)
            let content = Self.content(notice)
			if ContinuousClock.now < artworkDeadline, let url = image(notice.imageUrl), let poster = await Self.poster(url, id: notice.id, until: artworkDeadline) {
                content.attachments = [poster]
            }
			if Task.isCancelled || generation != current || !valid() { break }
			do {
				let accepted = try await Self.submit({
					try await center.add(UNNotificationRequest(identifier: notice.id, content: content, trigger: nil))
				}, valid: { generation == current && valid() })
				if !accepted {
					center.removePendingNotificationRequests(withIdentifiers: [notice.id])
					center.removeDeliveredNotifications(withIdentifiers: [notice.id])
					break
				}
				delivered.insert(arrival.key)
			} catch { continue }
        }
		return delivered
    }

    /// Arrivals respect Focus. Reserve Time Sensitive delivery for VPN warnings.
    static func content(_ notice: ReadyNotice) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = .default
        content.threadIdentifier = ReadyNotice.thread
        content.interruptionLevel = .active
        return content
    }

    /// Clears notices already seen in On Its Way, or after signing out.
    func clear() {
		generation += 1
        center.getDeliveredNotifications { delivered in
            let ids = delivered.map(\.request)
                .filter { ReadyNotice.key(id: $0.identifier, userInfo: $0.content.userInfo) != nil }
                .map(\.identifier)
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
        }
    }

    /// The poster, saved where the notification can take it (it moves the file).
	static func posterBytes(load: @escaping @Sendable () async -> Data?,
							expire: @escaping @Sendable () async -> Void) async -> Data? {
		await withTaskGroup(of: Data?.self) { group in
			group.addTask { await load() }
			group.addTask { await expire(); return nil }
			defer { group.cancelAll() }
			return await group.next() ?? nil
		}
	}

	private static func poster(_ url: URL, id: String, until deadline: ContinuousClock.Instant) async -> UNNotificationAttachment? {
		let bytes = await posterBytes {
			guard let (data, response) = try? await URLSession.shared.data(from: url),
				  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
			return data
		} expire: {
			try? await Task.sleep(until:deadline, clock:.continuous)
		}
		guard let data = bytes, !Task.isCancelled, Self.isImage(data) else { return nil }
        let file = FileManager.default.temporaryDirectory
            .appending(path: "\(id.replacingOccurrences(of: ":", with: "-"))-\(UUID().uuidString).jpg")
        guard (try? data.write(to: file)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: "poster", url: file)
    }

    private static func isImage(_ data: Data) -> Bool {
        #if os(iOS)
        UIImage(data: data) != nil
        #else
        NSImage(data: data) != nil
        #endif
    }

    // MARK: Background checks

    /// Asks iOS for a look in a while; nothing is asked while nothing is on
    /// its way. A Mac app keeps looking for as long as it runs (the menu bar's
    /// On Its Way), so there is nothing to schedule there.
    func scheduleCheck(waiting: Bool) {
        #if os(iOS)
        guard waiting else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshTask)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTask)
        request.earliestBeginDate = .now.addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }

    // MARK: UNUserNotificationCenterDelegate

    /// While the app is open, still show it: the title may be on another tab.
    /// A "Sign in Living Room TV?" alert isn't shown: the app asks itself.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        if RemotePush.isSignInAlert(notification.request.content.userInfo) {
            await MainActor.run { RemotePush.shared.signInAlert() }
            return []
        }
        return [.banner, .list, .sound]
    }

    /// Not the `async` form of this: that one tells iOS it has finished from a
    /// background thread, and iOS stops the app for it.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler finished: @escaping @Sendable () -> Void) {
        let request = response.notification.request
        let userInfo = request.content.userInfo
        let key = ReadyNotice.key(id: request.identifier, userInfo: userInfo)
        let isSignIn = RemotePush.isSignInAlert(userInfo)
        let allow = RemotePush.answer(response.actionIdentifier)
        let device = RemotePush.device(userInfo)
        Task { @MainActor in
            if isSignIn {
                // Sign In or Don't Allow on the alert: iOS has already had the
                // phone unlocked. A plain tap opens the app's own prompt.
                if let allow, let device {
                    await RemotePush.handle(device, allow: allow)
                } else {
                    RemotePush.shared.signInAlert()
                }
            } else if let key {
                opened = key
            }
            finished()
        }
    }
}

/// Churn uses the app token for VPN alerts and, on iOS, TV sign-in prompts.
@MainActor
final class RemotePush: RemotePushing {
    static let shared = RemotePush()

    var tokenChanged: @MainActor (Data) async -> Void = { _ in }
    var signInAlert: @MainActor () -> Void = {}
    var answered: @MainActor (WaitingDevice, Bool) async -> Void = { _, _ in }

    /// Churn's sign-in alerts name this category.
    nonisolated static let category = "CHURN_SIGN_IN"
    nonisolated static let allowAction = "CHURN_SIGN_IN_ALLOW"
    nonisolated static let denyAction = "CHURN_SIGN_IN_DENY"

    /// Sign In and Don't Allow on the alert. Both need the phone unlocked
    /// (Face ID, Touch ID or the passcode) before the app hears them.
    static func registerCategories() {
        let allow = UNNotificationAction(identifier: allowAction, title: String(localized: "Sign In"),
                                         options: [.authenticationRequired])
        let deny = UNNotificationAction(identifier: denyAction, title: String(localized: "Don't Allow"),
                                        options: [.authenticationRequired, .destructive])
        let signIn = UNNotificationCategory(identifier: category, actions: [allow, deny], intentIdentifiers: [])
        UNUserNotificationCenter.current().setNotificationCategories([signIn])
    }

    static func handle(_ device: WaitingDevice, allow: Bool) async {
        await shared.answered(device, allow)
    }

    /// true for Sign In, false for Don't Allow, nil for anything else (a tap).
    nonisolated static func answer(_ actionIdentifier: String) -> Bool? {
        switch actionIdentifier {
        case allowAction: true
        case denyAction: false
        default: nil
        }
    }

    /// The device an alert is about, from Churn's `churnSignIn`.
    nonisolated static func device(_ userInfo: [AnyHashable: Any]) -> WaitingDevice? {
        guard let info = userInfo["churnSignIn"] as? [String: Any], let code = info["code"] as? String,
              !code.isEmpty else { return nil }
        let name = info["deviceName"] as? String
        return WaitingDevice(code: code, deviceName: name?.isEmpty == false ? name! : String(localized: "the TV"),
                             expiresAt: "", alertUserId: info["userId"] as? String)
    }

    func register() {
        #if os(iOS)
        // iOS answers through the app delegate, every launch.
        UIApplication.shared.registerForRemoteNotifications()
        #elseif os(macOS) && !DEBUG
        NSApplication.shared.registerForRemoteNotifications()
        #endif
    }

    func received(_ token: Data) {
        Task { await tokenChanged(token) }
    }

    /// Churn marks its sign-in alerts with the code they're about.
    nonisolated static func isSignInAlert(_ userInfo: [AnyHashable: Any]) -> Bool {
        userInfo["churnSignIn"] != nil
    }
}

#if os(iOS)
/// Sets the notification delegate before launch finishes, so a tap that
/// launches the app is heard.
final class PhoneAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = ReadyNotifications.shared
        RemotePush.registerCategories()
        return true
    }

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        RemotePush.shared.received(deviceToken)
    }
}
#endif
