#if DEBUG && os(iOS)
import ChurnAPI
import Foundation

/// Everything the app keeps, in places of one UI test's own, for a test with a
/// server of its own (`CHURN_TEST_HOME`, a UUID the test makes up). Nothing
/// from before, no way to a household's real Churn, and the app can be closed
/// and opened again. Started with `CHURN_TEST_OVER` as well, it removes it all.
@MainActor
struct TestHome {
    private let name: String
    private let over: Bool
    private var suite: String { "churn-test-\(name)" }
    private var folder: URL { .applicationSupportDirectory.appending(path: suite, directoryHint: .isDirectory) }

    init?() {
        let environment = ProcessInfo.processInfo.environment
        guard let given = environment["CHURN_TEST_HOME"] else { return nil }
        // It names a folder that gets removed. Going on without one would reach a real Churn.
        guard let id = UUID(uuidString: given) else { preconditionFailure("CHURN_TEST_HOME isn't a UUID: \(given)") }
        (name, over) = (id.uuidString, environment["CHURN_TEST_OVER"] != nil)
    }

    /// What the pages themselves remember, such as the sidebar.
    static var settings: UserDefaults { TestHome()?.defaults ?? .standard }

    /// Never the app's own instead.
    private var defaults: UserDefaults {
        guard let defaults = UserDefaults(suiteName: suite) else { preconditionFailure("No settings for \(suite)") }
        return defaults
    }

    func services() -> PhoneServices {
        let defaults = defaults
        if over {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let network = URLSessionConfiguration.ephemeral
        let transport = URLSessionTransport(session: URLSession(configuration: network))
        return PhoneServices(transport: transport, store: FilePairingStore(folder: folder), defaults: defaults,
                             cookies: network.httpCookieStorage ?? HTTPCookieStorage(), notices: NoNotices(),
                             activity: NoLiveActivity(),
                             offline: OfflineLibrary(directory: folder.appending(path: "Offline", directoryHint: .isDirectory),
                                                     sessions: suite, artwork: transport, defaults: defaults))
    }
}

/// The pairing in a file of the test's, where the real app uses the Keychain.
private final class FilePairingStore: PhonePairingStore {
    private let folder: URL
    private var file: URL { folder.appending(path: "pairing.json") }

    init(folder: URL) { self.folder = folder }

    func lookupPairing() throws -> Household? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(Household.self, from: Data(contentsOf: file))
    }

    func load() -> Household? { try? lookupPairing() }

    func save(_ household: Household) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(household).write(to: file, options: .atomic)
    }

    func delete() { try? FileManager.default.removeItem(at: file) }
}

private final class NoNotices: ReadyNoticing {
    func askIfNeeded() async {}
    func post(_ arrivals: [Arrival], valid: () -> Bool, image: (String?) -> URL?) async -> Set<String> { [] }
    func clear() {}
    func scheduleCheck(waiting: Bool) {}
}
#endif
