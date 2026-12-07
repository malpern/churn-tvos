import ChurnAPI
import Foundation

/// Where an app keeps its pairing. The apps use the Keychain (`PhoneKeychain`,
/// `CredentialStore`); unit tests keep it in memory.
protocol PairingStore {
    func load() -> Household?
    func save(_ household: Household) throws
    func delete()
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
