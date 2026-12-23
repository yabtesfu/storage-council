import Foundation

/// Why the key store could not do what was asked. It never holds a key.
public enum KeyStoreError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The system keychain refused or failed, with its status code.
    case unavailable(status: Int32)
    /// A stored item was not a usable key.
    case unreadableItem

    public var description: String {
        switch self {
        case .unavailable(let status): "the keychain returned status \(status)"
        case .unreadableItem: "the stored item is not a key"
        }
    }
}

/// Where API keys live. Production uses `KeychainKeyStore`; tests use a fake.
public protocol APIKeyStore: Sendable {
    func key(for provider: ProviderID) throws(KeyStoreError) -> APIKey?
    func save(_ key: APIKey, for provider: ProviderID) throws(KeyStoreError)
    func deleteKey(for provider: ProviderID) throws(KeyStoreError)
}
