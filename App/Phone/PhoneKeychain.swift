import ChurnAPI
import Foundation
import Security

/// The phone's own pairing: Churn's address and this person's device token,
/// as a `Household` of one, in the Keychain. It never leaves this iPhone
/// (`ThisDeviceOnly`), so a backup restored elsewhere has to pair again.
struct PhoneKeychain {
    var service = "com.malpern.churn.phone"
    var account = "default"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func load() -> Household? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Household.self, from: data)
    }

    func save(_ household: Household) throws {
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = try JSONEncoder().encode(household)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "Couldn't save the sign-in in the Keychain (\(status))."])
        }
    }

    func delete() { SecItemDelete(query as CFDictionary) }
}
