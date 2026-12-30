import ChurnAPI
import Foundation
import Security

/// The phone's own pairing: Churn's address and this person's device token,
/// as a `Household` of one, in the Keychain. It never leaves this iPhone
/// (`ThisDeviceOnly`), so a backup restored elsewhere has to pair again.
///
/// On the Mac it lives in the data protection keychain, where the app's team
/// signature decides access, so macOS never asks for Keychain access. The
/// older login keychain ties each item to the exact copy of the app that made
/// it, and asks for the login password whenever another copy reads it. So a
/// sign-in an earlier build left there is never read: doing so would put that
/// password prompt in front of the app at launch. The person signs in once
/// more instead. The Mac app that updates itself, and ad hoc Debug builds,
/// can't use the data protection keychain (no provisioning profile), so they
/// use the login keychain, where an item belongs to whoever signed the app.
struct PhoneKeychain {
    #if SHARES_FILMS
    /// The Mac app that updates itself keeps its sign-in apart from the App
    /// Store's, which it can't read without macOS asking for a password.
    static var appService: String { (Bundle.main.bundleIdentifier ?? "com.malpern.churn.mac") + ".sign-in" }
    #else
    static let appService = "com.malpern.churn.phone"
    #endif
    var service = PhoneKeychain.appService
    var account = "default"
    var system = KeychainCalls()

    private var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    /// Where items go: the data protection keychain on the Mac when this
    /// build may use it; the iPhone and iPad have only that one.
    private var query: [String: Any] {
        var query = base
        #if os(macOS)
        if isProtected { query[kSecUseDataProtectionKeychain as String] = true }
        #endif
        return query
    }

    #if os(macOS)
    /// Whether this build may use the data protection keychain. Reading can't
    /// tell: without the entitlement macOS says "not found", as if nothing had
    /// been saved. Deleting says so, and here there is nothing to delete.
    private var isProtected: Bool {
        system.delete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.malpern.churn.nothing-is-kept-here",
            kSecUseDataProtectionKeychain as String: true,
        ]) != errSecMissingEntitlement
    }
    #endif

    func loadData() -> Data? { read(query) }

    /// Nil only when nothing is kept. Throws when the Keychain wouldn't say,
    /// which isn't the same: saving then would replace what is there.
    func find() throws -> Data? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, data) = system.copy(lookup)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        return data
    }

    func lookupPairing() throws -> Household? {
        let data: Data
        do {
            guard let saved = try find() else { return nil }
            data = saved
        } catch {
            let status = OSStatus((error as NSError).code)
            if status == errSecInteractionNotAllowed || status == errSecNotAvailable {
                throw PairingAccessError.locked
            }
            throw PairingAccessError.unreadable(status)
        }
        do { return try JSONDecoder().decode(Household.self, from: data) }
        catch { throw PairingAccessError.damaged }
    }

    /// Best-effort display only. For startup and recovery use lookupPairing().
    func load() -> Household? { loadData().flatMap(decode) }

    func save(_ household: Household) throws { try save(data: JSONEncoder().encode(household)) }

    func save(data: Data) throws { try write(data, query) }

    func delete() { _ = system.delete(query) }

    // MARK: Reading and writing

    private func read(_ query: [String: Any]) -> Data? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, data) = system.copy(lookup)
        return status == errSecSuccess ? data : nil
    }

    private func write(_ data: Data, _ query: [String: Any]) throws {
        _ = system.delete(query)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = system.add(add)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "Couldn't save the sign-in in the Keychain (\(status))."])
        }
    }

    private func decode(_ data: Data) -> Household? { try? JSONDecoder().decode(Household.self, from: data) }
}

/// The Keychain itself, which tests replace.
struct KeychainCalls {
    var copy: ([String: Any]) -> (OSStatus, Data?) = {
        var result: CFTypeRef?
        let status = SecItemCopyMatching($0 as CFDictionary, &result)
        return (status, result as? Data)
    }
    var add: ([String: Any]) -> OSStatus = { SecItemAdd($0 as CFDictionary, nil) }
    var delete: ([String: Any]) -> OSStatus = { SecItemDelete($0 as CFDictionary) }
}

/// The key this iPhone signs its requests to Apple TVs with (PlayOnTV.swift).
struct PhoneSigningKey: SigningKeyStore {
    private let keychain = PhoneKeychain(account: "play-on-tv")
    func loadKey() -> Data? { keychain.loadData() }
    func saveKey(_ key: Data) throws { try keychain.save(data: key) }
    func deleteKey() { keychain.delete() }
}

/// For tests and the demo.
final class InMemoryKeyStore: SigningKeyStore {
    private var key: Data?
    func loadKey() -> Data? { key }
    func saveKey(_ key: Data) throws { self.key = key }
    func deleteKey() { key = nil }
}
