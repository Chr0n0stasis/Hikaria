// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Security

enum BridgeKeychain {
    private static let service = "im.yunluo7.hikaria.ios.bridge-signing-key"
    enum KeychainError: LocalizedError {
        case failed
        var errorDescription: String? { "无法访问此设备上的 Bridge 密钥。请确认设备已解锁后重试。" }
    }

    private static func query(endpoint: URL) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: endpoint.absoluteString,
         kSecAttrSynchronizable as String: false]
    }

    static func read(endpoint: URL) throws -> Data? {
        var query = query(endpoint: endpoint)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, data.count == 32
        else { throw KeychainError.failed }
        return data
    }

    static func save(_ seed: Data, endpoint: URL) throws {
        let query = query(endpoint: endpoint)
        let attrs: [String: Any] = [kSecValueData as String: seed,
                                    kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let update = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound,
              SecItemAdd(query.merging(attrs) { _, new in new } as CFDictionary, nil) == errSecSuccess
        else { throw KeychainError.failed }
    }

    static func remove(endpoint: URL) throws {
        let status = SecItemDelete(query(endpoint: endpoint) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError.failed }
    }
}
