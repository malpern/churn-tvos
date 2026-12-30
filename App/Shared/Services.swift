import ChurnAPI
import Foundation

/// Where an app keeps its pairing. The apps use the Keychain (`PhoneKeychain`,
/// `CredentialStore`); unit tests keep it in memory.
protocol PairingStore {
    func load() -> Household?
    func save(_ household: Household) throws
    func delete()
}

enum PairingAccessError: Error, Equatable {
    case locked, unreadable(Int32), damaged
}

/// Phone and Mac startup must distinguish a missing pairing from a failed read.
/// The TV has a separate store and migration path.
protocol PhonePairingStore: PairingStore {
    /// Only a missing item returns nil. Do not replace data after a failed read.
    func lookupPairing() throws -> Household?
}

/// Churn's session cookie, which posters and streams need. The apps use
/// `HTTPCookieStorage.shared`; unit tests a jar of their own.
protocol CookieJar: AnyObject {
    func setCookie(_ cookie: HTTPCookie)
    func deleteCookie(_ cookie: HTTPCookie)
    func cookies(for url: URL) -> [HTTPCookie]?
}

extension HTTPCookieStorage: CookieJar {}

enum UnitTests {
    /// The app was launched to host unit tests: it shows nothing and starts
    /// nothing, so the tests own every model they make.
    static var running: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}

/// A pairing kept in memory only: the demo's, so a demo launch never
/// touches the real pairing in the Keychain.
final class InMemoryPairingStore: PhonePairingStore {
    func lookupPairing() -> Household? { household }
    private var household: Household?

    func load() -> Household? { household }
    func save(_ household: Household) throws { self.household = household }
    func delete() { household = nil }
}

enum DemoStorage {
    /// Preferences of the demo's own, emptied at each demo launch, so it
    /// never reads or writes the real ones (the saved address, On Its Way).
    static func defaults() -> UserDefaults {
        let name = "com.malpern.churn.demo"
        let defaults = UserDefaults(suiteName: name) ?? .standard
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}
