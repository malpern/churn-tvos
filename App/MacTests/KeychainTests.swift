@testable import Churn
import Foundation
import Security
import Testing

/// Where the Mac app keeps its sign-in, against a stand-in that answers as
/// macOS 27.3 did when asked, never the real Keychain.
struct KeychainTests {
    /// An app without a provisioning profile, like the one that updates
    /// itself: saving is refused, but reading says "not found".
    @Test func aSignInIsStillThereNextTime() throws {
        let mac = FakeKeychain(mayProtect: false)
        try PhoneKeychain(system: mac.calls).save(data: Data("signed in".utf8))
        #expect(PhoneKeychain(system: mac.calls).loadData() == Data("signed in".utf8))
        #expect(mac.login.count == 1 && mac.protected.isEmpty)
        PhoneKeychain(system: mac.calls).delete()
        #expect(PhoneKeychain(system: mac.calls).loadData() == nil)
    }

    /// The App Store's app never reads the login keychain: macOS would ask
    /// for a password.
    @Test func aProtectedSignInStaysProtected() throws {
        let mac = FakeKeychain(mayProtect: true)
        mac.login["com.malpern.churn.phone"] = Data("older".utf8)
        #expect(PhoneKeychain(service: "com.malpern.churn.phone", system: mac.calls).loadData() == nil)
        try PhoneKeychain(system: mac.calls).save(data: Data("signed in".utf8))
        #expect(PhoneKeychain(system: mac.calls).loadData() == Data("signed in".utf8))
        #expect(mac.protected.count == 1 && mac.login.count == 1)
    }

    @Test func pairingLookupSeparatesMissingLockedAndDamagedItems() throws {
        var calls = KeychainCalls(copy: { _ in (errSecItemNotFound,nil) },
                                  add: { _ in errSecSuccess }, delete: { _ in errSecItemNotFound })
        func store() -> any PhonePairingStore { PhoneKeychain(system:calls) }
        #expect(try store().lookupPairing() == nil)
        for status in [errSecInteractionNotAllowed,errSecNotAvailable] {
            calls.copy = { _ in (status,nil) }
            #expect(throws: PairingAccessError.locked) { try store().lookupPairing() }
        }
        for status in [errSecAuthFailed, errSecUserCanceled] {
            calls.copy = { _ in (status,nil) }
            #expect(throws: PairingAccessError.unreadable(status)) { try store().lookupPairing() }
        }
        calls.copy = { _ in (errSecSuccess,Data("[".utf8)) }
        #expect(throws: PairingAccessError.damaged) { try store().lookupPairing() }
        let data = try JSONEncoder().encode(household())
        calls.copy = { _ in (errSecSuccess,data) }
        #expect(try store().lookupPairing()?.current?.userId == "sam")
    }

    /// "Won't say" isn't "nothing there": saving then would replace a sign-in that works.
    @Test func aLockedKeychainIsntAnEmptyOne() throws {
        var calls = KeychainCalls(copy: { _ in (errSecItemNotFound, nil) }, add: { _ in errSecSuccess }, delete: { _ in errSecItemNotFound })
        #expect(try PhoneKeychain(system: calls).find() == nil)
        calls.copy = { _ in (errSecInteractionNotAllowed, nil) }
        #expect(throws: NSError.self) { try PhoneKeychain(system: calls).find() }
        calls.copy = { _ in (errSecSuccess, Data("signed in".utf8)) }
        #expect(try PhoneKeychain(system: calls).find() == Data("signed in".utf8))
    }
}

private final class FakeKeychain {
    var login: [String: Data] = [:]
    var protected: [String: Data] = [:]
    let mayProtect: Bool
    init(mayProtect: Bool) { self.mayProtect = mayProtect }

    var calls: KeychainCalls {
        KeychainCalls(
            copy: { [self] query in
                let kept = isProtected(query) ? protected : login
                guard let data = kept[service(query)] else { return (errSecItemNotFound, nil) }
                return (errSecSuccess, data)
            },
            add: { [self] query in
                if isProtected(query), !mayProtect { return errSecMissingEntitlement }
                let data = query[kSecValueData as String] as? Data
                if isProtected(query) { protected[service(query)] = data } else { login[service(query)] = data }
                return errSecSuccess
            },
            delete: { [self] query in
                if isProtected(query), !mayProtect { return errSecMissingEntitlement }
                let old = isProtected(query) ? protected.removeValue(forKey: service(query))
                    : login.removeValue(forKey: service(query))
                return old == nil ? errSecItemNotFound : errSecSuccess
            })
    }

    private func service(_ query: [String: Any]) -> String { query[kSecAttrService as String] as? String ?? "" }
    private func isProtected(_ query: [String: Any]) -> Bool { query[kSecUseDataProtectionKeychain as String] != nil }
}
