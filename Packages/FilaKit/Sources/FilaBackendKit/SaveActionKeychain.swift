#if os(iOS)
    import Foundation
    import Security

    /// iOS allows an App Group identifier as a keychain access group. Use a
    /// separate service so the app's existing private keychain stays readable.
    public struct SaveActionKeychain: Sendable {
        private let group: String

        public init(group: String) { self.group = group }

        public func secret(for key: String) throws -> String? {
            var query = base(key)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var object: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &object)
            if status == errSecItemNotFound { return nil }
            try check(status)
            return (object as? Data).flatMap { String(data: $0, encoding: .utf8) }
        }

        public func setSecret(_ secret: String?, for key: String) throws {
            let query = base(key)
            guard let secret else {
                let status = SecItemDelete(query as CFDictionary)
                if status != errSecItemNotFound { try check(status) }
                return
            }
            let value = Data(secret.utf8)
            let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: value] as CFDictionary)
            guard status == errSecItemNotFound else { try check(status); return }
            var attributes = query
            attributes[kSecValueData as String] = value
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            try check(SecItemAdd(attributes as CFDictionary, nil))
        }

        private func base(_ key: String) -> [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "wiki.qaq.fila.save-action.credentials",
                kSecAttrAccount as String: key,
                kSecAttrAccessGroup as String: group,
            ]
        }

        private func check(_ status: OSStatus) throws {
            guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        }
    }
#endif
