import ChurnAPI
import Foundation
import LocalAuthentication
import WidgetKit

/// "Ready to watch" notices and the background check (`ReadyNotifications`).
@MainActor
protocol ReadyNoticing: AnyObject {
    func askIfNeeded() async
	func post(_ arrivals: [Arrival], valid: () -> Bool, image: (String?) -> URL?) async -> Set<String>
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

#if os(iOS)
extension OnItsWayActivity: LiveActivityShowing {}
#endif

/// A Mac has no Live Activities of its own; macOS shows the iPhone's On Its
/// Way in the menu bar by itself, and the app has its own menu bar extra.
/// UI tests on iPhone and iPad go without one too.
@MainActor
final class NoLiveActivity: LiveActivityShowing {
    var tokenChanged: @Sendable (Data) async -> Void = { _ in }
    func show(_ moving: OnItsWaySummary?, arrived: OnItsWaySummary?) async {}
    func endAll() async {}
}

/// The app's push token and Churn's "Sign in Living Room TV?" alerts (`RemotePush`).
@MainActor
protocol RemotePushing: AnyObject {
    /// Called with the token whenever iOS hands it over.
    var tokenChanged: @MainActor (Data) async -> Void { get set }
    /// Called when a sign-in alert arrives while the app is open, or is tapped.
    var signInAlert: @MainActor () -> Void { get set }
    /// Sign In (true) or Don't Allow (false), chosen on the alert itself.
    var answered: @MainActor (WaitingDevice, Bool) async -> Void { get set }
    func register()
}

/// For tests and the demo: no token, no alerts.
@MainActor
final class NoRemotePush: RemotePushing {
    var tokenChanged: @MainActor (Data) async -> Void = { _ in }
    var signInAlert: @MainActor () -> Void = {}
    var answered: @MainActor (WaitingDevice, Bool) async -> Void = { _, _ in }
    private(set) var registered = 0
    func register() { registered += 1 }
}

extension PhoneKeychain: PhonePairingStore {}

/// Spotlight's copy of the library (`SpotlightLibrary`, in Intents.swift).
@MainActor
protocol LibraryIndexing: AnyObject {
    func update(_ library: [ChurnAPI.LibraryItem]) async
    func removeAll() async
}

extension SpotlightLibrary: LibraryIndexing {}

/// Churn's approve page, where the person signing in approves this device (`WebApproval`).
@MainActor
protocol ApprovalPage: AnyObject, Sendable {
    /// Returns or throws when the page is closed.
    func present(_ url: URL) async throws
}

extension WebApproval: ApprovalPage {}

/// Everything `PhoneModel` reaches outside itself, on iPhone, iPad and Mac. The app uses `live()`;
/// unit tests pass their own, so no test touches the Keychain, the real
/// preferences, the network, notifications or the Live Activity.
@MainActor
struct PhoneServices {
    var transport: any HTTPTransport
    var store: any PhonePairingStore
    var defaults: UserDefaults
    /// iCloud's key-value store, which shares the server address and the
    /// captions choice with the person's other devices. Nil keeps them here.
    var cloud: (any CloudValues)? = nil
    var cookies: any CookieJar
    var notices: any ReadyNoticing
    var activity: any LiveActivityShowing
    var offline: OfflineLibrary
    /// Spotlight. Nil puts nothing there, as for the demo.
    var spotlight: (any LibraryIndexing)?
    /// Where the widgets read Continue Watching and On Its Way. Nil without
    /// the App Group (the Mac's Debug builds).
    var widgets: TopShelfStore? = nil
    /// Asks WidgetKit to redraw the widgets.
    var reloadWidgets: @MainActor () -> Void = {}
    /// An address to try first when looking for Churn (Info.plist's ChurnServer).
    var builtInServer: String?
    /// The made-up Churn in memory (CHURN_DEMO=1, Debug builds only).
    var demo = false
    /// Sleeps between pairing polls and during the grace period after the page closes.
    var wait: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// Face ID, Touch ID or the passcode, before this app signs in another
    /// device. Says no unless the app passes the real check.
    var confirmOwner: @MainActor (String) async -> Bool = { _ in false }
    /// Churn's alerts when a TV starts signing in. Hears none unless given.
    var push: any RemotePushing = NoRemotePush()
    /// TVs signing in on this Wi-Fi. Finds none unless given.
    var nearby: any NearbyFinding = NoNearbyTVs()
    /// A Mac at home running Churn's server. Finds none unless given.
    var home: any HomeFinding = NoHomeFinder()
    /// Apple TVs on this Wi-Fi with Churn open. Finds none unless given.
    var tvs: any TVPlaying = NoTVs()

    static func live() -> PhoneServices {
        #if DEBUG
        // A Debug build in the simulator, or launched with CHURN_DEMO=1, talks to a made-up Churn in
        // memory, so the simulator can show every screen without touching a
        // real server or requesting anything.
        let demo = Demo.isOn()
        // A UI test with a server of its own gets everything else of its own
        // too: no sign-in from before, nothing left for the next test, and no
        // way to a household's real Churn.
        let test = demo ? nil : ProcessInfo.processInfo.environment["CHURN_TEST_HOME"]
        let transport: any HTTPTransport = demo ? DemoServer(artwork: ProcessInfo.processInfo.environment["CHURN_DEMO_IMAGES"] != "0") : URLSessionTransport()
        #else
        let demo = false
        let test: String? = nil
        let transport: any HTTPTransport = URLSessionTransport()
        #endif
        let builtIn = Bundle.main.object(forInfoDictionaryKey: "ChurnServer") as? String
        // The demo fills the widgets too, so the simulator can show them; it
        // only runs in Debug builds, never beside a real sign-in on a phone.
        // A Mac's Debug build has no App Group, so no widgets.
        let widgets = TopShelfStore.shared(TopShelfStore.widgetsFolder)
        let reloadWidgets: @MainActor () -> Void = { WidgetCenter.shared.reloadAllTimelines() }
        #if os(iOS)
        let pushes: any RemotePushing = RemotePush.shared
        // A UI test's Live Activity would outlive it, and iOS would keep
        // starting the app to update it, in the middle of the next test.
        let testing = demo && ProcessInfo.processInfo.environment["CHURN_DEMO_IMAGES"] == "0"
        let activity: any LiveActivityShowing = testing ? NoLiveActivity() : OnItsWayActivity.shared
        // A UI test with its own movie gets a shelf of its own too, so a
        // download it leaves behind can't reach the next test.
        let ownMovie = demo && ProcessInfo.processInfo.environment["CHURN_DEMO_MOVIE"] != nil
        let offline = OfflineLibrary(name: test.map { "Offline-\($0)" } ?? (ownMovie ? "Offline-\(UUID().uuidString)" : demo ? "Offline-demo" : "Offline"))
        #else
        #if DEBUG
        let pushes: any RemotePushing = NoRemotePush()
        #else
        let pushes: any RemotePushing = RemotePush.shared
        #endif
        let activity: any LiveActivityShowing = NoLiveActivity()
        // The Mac streams from Churn; saving titles for offline is iPhone and iPad's.
        #if SHARES_FILMS
        // Outside the App Store's sandbox, Application Support is everyone's.
        let support = URL.applicationSupportDirectory.appending(path: "Churn")
        #else
        let support = URL.applicationSupportDirectory
        #endif
        let offline = OfflineLibrary(directory: support.appending(path: "Offline-mac"),
                                     sessions: nil, artwork: transport)
        #endif
        #if os(iOS)
        let tvs: any TVPlaying
        if demo, !PlayOnTV.demoUsesWiFi {
            let living = NoTVs(PlayOnTV.demoHouseTV ? [] : ["Living Room"])
            living.answers = [.asking, .playing]
            living.pause = .seconds(2)
            tvs = living
        } else {
            tvs = TVPlayer(keys: demo ? InMemoryKeyStore() : PhoneSigningKey())
        }
        #else
        let tvs: any TVPlaying = NoTVs()
        #endif
        // The demo keeps its sign-in and preferences in places of its own,
        // so a demo launch leaves the real sign-in as it was.
        #if DEBUG
        if let test {
            return PhoneServices(transport: transport, store: PhoneKeychain(service: "\(PhoneKeychain.appService).\(test)"),
                                 defaults: UserDefaults(suiteName: "churn-test-\(test)")!, cookies: HTTPCookieStorage.shared,
                                 notices: ReadyNotifications.shared, activity: NoLiveActivity(), offline: offline)
        }
        #endif
        return PhoneServices(transport: transport, store: demo ? InMemoryPairingStore() : PhoneKeychain(service: PhoneKeychain.appService),
                             defaults: demo ? DemoStorage.defaults() : .standard,
                             cloud: demo ? nil : CloudSettings.store,
                             cookies: HTTPCookieStorage.shared, notices: ReadyNotifications.shared,
                             activity: activity, offline: offline,
                             spotlight: demo ? nil : SpotlightLibrary(),
                             widgets: widgets, reloadWidgets: reloadWidgets,
                             builtInServer: builtIn?.isEmpty == false ? builtIn : nil, demo: demo,
                             confirmOwner: { await OwnerCheck.confirm($0) },
                             push: demo ? NoRemotePush() : pushes,
                             nearby: demo ? NoNearbyTVs() : NearbyBrowser(),
                             home: demo ? NoHomeFinder() : HomeFinder(), tvs: tvs)
    }
}

/// Face ID, Touch ID or the passcode: the person holding this device is its owner.
enum OwnerCheck {
    @MainActor
    static func confirm(_ reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No passcode set: there is nothing stronger to ask for.
            return (error as? LAError)?.code == .passcodeNotSet
        }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}

extension LiveActivityRegistration.Environment {
    /// For the Live Activity's push token: builds from Xcode get development
    /// push tokens; TestFlight and the App Store get production ones.
    static var thisBuild: Self {
        #if DEBUG
        .development
        #else
        .production
        #endif
    }
}
