import Foundation
import Security

/// A single Keychain item makes profile changes atomic. The iPhone never exports this library.
struct Keychain {
    var account = "local-viewers-v1"

    private var key: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "tv.luma.player.ios") + ".library",
         kSecAttrAccount as String: account]
    }

    func read() throws -> Library {
        var query = key
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return Library() }
        guard status == errSecSuccess, let data = value as? Data,
              let library = try? JSONDecoder().decode(Library.self, from: data)
        else { throw ServiceError.storage }
        return library
    }

    func write(_ library: Library) throws {
        let values: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(library),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemUpdate(key as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            let payload = key.merging(values) { _, new in new }
            guard SecItemAdd(payload as CFDictionary, nil) == errSecSuccess else { throw ServiceError.storage }
        } else if status != errSecSuccess { throw ServiceError.storage }
    }
}
