import Foundation
import Security

/// The paired server and its device token, kept in the Keychain.
///
/// To do once the app is signed with the team: add the user-management
/// entitlement and `kSecUseUserIndependentKeychain`, so the household pairs
/// once rather than once per Apple TV user (PLAN.md, section 5).
struct Credential: Codable, Equatable {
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

    func load() -> Credential? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        // Pairings saved before the item stayed on this device: move them.
        SecItemUpdate(query as CFDictionary,
                      [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly] as CFDictionary)
        return try? JSONDecoder().decode(Credential.self, from: data)
    }

    func save(_ credential: Credential) throws {
        let data = try JSONEncoder().encode(credential)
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
