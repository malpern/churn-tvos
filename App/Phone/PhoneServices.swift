import ChurnAPI
import Foundation

/// "Ready to watch" notices and the background check (`ReadyNotifications`).
@MainActor
protocol ReadyNoticing: AnyObject {
    func askIfNeeded() async
    func post(_ arrivals: [Arrival], image: (String?) -> URL?) async
    func clear()
    func scheduleCheck(waiting: Bool)
}

extension ReadyNotifications: ReadyNoticing {}

/// The On Its Way Live Activity (`OnItsWayActivity`).
@MainActor
protocol LiveActivityShowing: AnyObject {
    var tokenChanged: @Sendable (Data) async -> Void { get set }
    func show(_ moving: OnItsWaySummary?, arrived: OnItsWaySummary?) async
    func endAll() async
}

extension OnItsWayActivity: LiveActivityShowing {}

extension PhoneKeychain: PairingStore {}

/// Churn's approve page, where the person signing in approves this device (`WebApproval`).
@MainActor
protocol ApprovalPage: AnyObject, Sendable {
    /// Returns or throws when the page is closed.
    func present(_ url: URL) async throws
}

extension WebApproval: ApprovalPage {}

/// Everything `PhoneModel` reaches outside itself. The app uses `live()`;
/// unit tests pass their own, so no test touches the Keychain, the real
/// preferences, the network, notifications or the Live Activity.
@MainActor
struct PhoneServices {
    var transport: any HTTPTransport
    var store: any PairingStore
    var defaults: UserDefaults
    var cookies: any CookieJar
    var notices: any ReadyNoticing
    var activity: any LiveActivityShowing
    var offline: OfflineLibrary
    /// An address to try first when looking for Churn (Info.plist's ChurnServer).
    var builtInServer: String?
    /// The made-up Churn in memory (CHURN_DEMO=1, Debug builds only).
    var demo = false
    /// How long to wait between asks whether a pairing was approved.
    var wait: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    static func live() -> PhoneServices {
        #if DEBUG
        // A Debug build launched with CHURN_DEMO=1 talks to a made-up Churn in
        // memory, so the simulator can show every screen without touching a
        // real server or requesting anything.
        let demo = ProcessInfo.processInfo.environment["CHURN_DEMO"] == "1"
        let transport: any HTTPTransport = demo ? DemoServer() : URLSessionTransport()
        #else
        let demo = false
        let transport: any HTTPTransport = URLSessionTransport()
        #endif
        let builtIn = Bundle.main.object(forInfoDictionaryKey: "ChurnServer") as? String
        // The demo keeps its sign-in and preferences in places of its own,
        // so a demo launch leaves the real sign-in as it was.
        return PhoneServices(transport: transport, store: demo ? InMemoryPairingStore() : PhoneKeychain(),
                             defaults: demo ? DemoStorage.defaults() : .standard,
                             cookies: HTTPCookieStorage.shared, notices: ReadyNotifications.shared,
                             activity: OnItsWayActivity.shared,
                             offline: OfflineLibrary(name: demo ? "Offline-demo" : "Offline"),
                             builtInServer: builtIn?.isEmpty == false ? builtIn : nil, demo: demo)
    }
}
