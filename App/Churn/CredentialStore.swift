import ChurnAPI
import Foundation
import Security

/// Everyone paired on this Apple TV, with their device tokens, kept in the Keychain.
///
/// To do once the app is signed with the team: add the user-management
/// entitlement and `kSecUseUserIndependentKeychain`, so the household pairs
/// once rather than once per Apple TV user (PLAN.md, section 5).
/// How a pairing was saved before the app kept one per person.
private struct LegacyCredential: Codable {
    let baseURL: URL
    let token: String
}

struct CredentialStore {
    var service = "com.malpern.churn.device"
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
        // Pairings saved before the item stayed on this device: move them.
        SecItemUpdate(query as CFDictionary,
                      [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly] as CFDictionary)
        if let household = try? JSONDecoder().decode(Household.self, from: data) { return household }
        // Named from the session at the next launch (Household.identify).
        guard let old = try? JSONDecoder().decode(LegacyCredential.self, from: data) else { return nil }
        return Household(baseURL: old.baseURL, people: [PairedPerson(userId: "", name: "", token: old.token)])
    }

    func save(_ household: Household) throws {
        let data = try JSONEncoder().encode(household)
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        // ThisDeviceOnly: the pairing token never travels in a backup to another device.
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "Couldn't save the pairing in the Keychain (\(status))."])
        }
    }

    func delete() { SecItemDelete(query as CFDictionary) }
}
