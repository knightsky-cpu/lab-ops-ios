import Foundation
import Security

/// Stores the dashboard address and access key in the Keychain: this device only,
/// readable after first unlock, never synchronized to iCloud Keychain.
struct KeychainStore: Sendable {
    enum Account: String, Sendable { case address, accessKey }

    struct Failure: Error, Equatable { let status: OSStatus }

    let service: String

    static let app = KeychainStore(service: (Bundle.main.bundleIdentifier ?? "labops") + ".server")

    private func query(_ account: Account) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account.rawValue,
         kSecAttrSynchronizable as String: false]
    }

    func read(_ account: Account) throws(Failure) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw Failure(status: status) }
        return String(decoding: data, as: UTF8.self)
    }

    func write(_ value: String, for account: Account) throws(Failure) {
        let data = Data(value.utf8)
        let update: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query(account) as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            let add = query(account).merging(update) { $1 }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func delete(_ account: Account) throws(Failure) {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}
