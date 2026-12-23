import Foundation
import Security

/// Keeps API keys in the user's macOS Keychain, and is the only file that uses
/// `SecItem`. Items are generic passwords, one per provider, marked as not
/// synced to iCloud and not migrated to another device. The accessibility
/// attribute is set, but the file based login keychain that an unsigned or
/// unentitled app uses may not enforce it; `kSecUseDataProtectionKeychain`
/// would, and needs a signed build, so it is left to the app's signing step.
public struct KeychainKeyStore: APIKeyStore {
    private let service: String

    public init(service: String = "StorageCouncil.AdvisorAPIKey") {
        self.service = service
    }

    private func query(for provider: ProviderID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
        ]
    }

    public func key(for provider: ProviderID) throws(KeyStoreError) -> APIKey? {
        var request = query(for: provider)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        switch status {
        case errSecItemNotFound:
            return nil
        case errSecSuccess:
            guard let data = result as? Data, let text = String(data: data, encoding: .utf8), let key = APIKey(text) else {
                throw .unreadableItem
            }
            return key
        default:
            throw .unavailable(status: status)
        }
    }

    public func save(_ key: APIKey, for provider: ProviderID) throws(KeyStoreError) {
        let data = key.withValue { Data($0.utf8) }
        var item = query(for: provider)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecAttrSynchronizable as String] = false
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let update: [String: Any] = [kSecValueData as String: data]
            status = SecItemUpdate(query(for: provider) as CFDictionary, update as CFDictionary)
        }
        guard status == errSecSuccess else { throw .unavailable(status: status) }
    }

    public func deleteKey(for provider: ProviderID) throws(KeyStoreError) {
        let status = SecItemDelete(query(for: provider) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw .unavailable(status: status) }
    }
}
