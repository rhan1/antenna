import Foundation
import Security

/// Username/password read from the macOS Keychain. Never prints its contents.
public struct KeychainCredentials: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let username: String
    public let password: String
    public init(username: String, password: String) { self.username = username; self.password = password }

    public var description: String { "KeychainCredentials(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }

    /// Reads the first generic password for `service`: account = username, data = password.
    public static func read(service: String, keychain: SecKeychain? = nil) -> KeychainCredentials? {
        // An inaccessible legacy entry must fail silently, including after a rebuild.
        SecKeychainSetUserInteractionAllowed(false)
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if let keychain { q[kSecMatchSearchList as String] = [keychain] }
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let d = out as? [String: Any],
              let account = d[kSecAttrAccount as String] as? String,
              let data = d[kSecValueData as String] as? Data,
              let pw = String(data: data, encoding: .utf8) else { return nil }
        return KeychainCredentials(username: account, password: pw)
    }

    /// Creates (or replaces) the generic-password item. With `openAccess` the item's access list trusts any application
    /// by explicitly opening its decrypt ACL, so a rebuilt, re-signed app can read it without a prompt.
    @discardableResult
    public static func save(service: String, username: String, password: String, openAccess: Bool = false, keychain: SecKeychain? = nil) -> Bool {
        SecKeychainSetUserInteractionAllowed(false)
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: username,
            kSecValueData as String: Data(password.utf8),
        ]
        if openAccess {
            var access: SecAccess?
            guard SecAccessCreate(service as CFString, nil, &access) == errSecSuccess, let access else { return false }
            // SecAccessCreate(nil) trusts only the creator. Opening the decrypt ACL
            // explicitly is necessary for rebuilt ad-hoc signatures and other apps.
            guard let acls = SecAccessCopyMatchingACLList(access, kSecACLAuthorizationDecrypt) as? [SecACL],
                  !acls.isEmpty else { return false }
            for acl in acls {
                guard SecACLSetContents(acl, nil, service as CFString, SecKeychainPromptSelector()) == errSecSuccess else { return false }
            }
            q[kSecAttrAccess as String] = access
        }
        if let keychain { q[kSecUseKeychain as String] = keychain }
        var deletion: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if let keychain { deletion[kSecMatchSearchList as String] = [keychain] }
        let deleted = SecItemDelete(deletion as CFDictionary)
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else { return false }
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    public static func delete(service: String, keychain: SecKeychain? = nil) -> Bool {
        SecKeychainSetUserInteractionAllowed(false)
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if let keychain { q[kSecMatchSearchList as String] = [keychain] }
        let r = SecItemDelete(q as CFDictionary)
        return r == errSecSuccess
    }

    /// True when an item exists, without reading the secret.
    public static func exists(service: String, keychain: SecKeychain? = nil) -> Bool {
        SecKeychainSetUserInteractionAllowed(false)
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecMatchLimit as String: kSecMatchLimitOne]
        if let keychain { q[kSecMatchSearchList as String] = [keychain] }
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }
}

/// `ProxyConfig` carries a password, so it must never print it.
extension ProxyConfig: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "ProxyConfig(\(scheme.rawValue)://\(host):\(port), auth: \(username == nil ? "none" : "<redacted>"))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["host": host, "port": port, "scheme": scheme.rawValue]) }
}
