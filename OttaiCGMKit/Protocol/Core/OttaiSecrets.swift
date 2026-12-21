//
//  OttaiSecrets.swift
//  OttaiCGMKit
//
//  WS-3 (ported from ReXdripswift 0817cb4b): Keychain-protected copy of the
//  account secrets.
//
//  User decision (P14 = dual write): every secret lives in BOTH UserDefaults
//  (mirror for rollback compatibility — an old build can still read it) and the
//  Keychain (protected copy, service "org.loopkit.OttaiCGMKit" — kit-local
//  service name). Reads stay UserDefaults-first so runtime behaviour is
//  byte-identical to the pre-WS-3 accessors; the Keychain copy is backfilled
//  lazily from UserDefaults on first read (migration for existing installs)
//  and kept in sync on every write via the registry accessors. Deletion removes
//  both copies.
//
//  The bridge is generic over the UserDefaults key: the Keychain account name
//  IS the UserDefaults key, which keeps the mapping auditable. P15 scope:
//  accessToken, refreshToken, glucoseSecret, userId, accountLogin.
//

import Foundation
import Security

enum OttaiSecrets {
    private static let service = "org.loopkit.OttaiCGMKit"

    // MARK: - Registry-facing API

    /// Dual write: UserDefaults mirror + Keychain protected copy.
    /// nil/empty removes both copies (same semantics as the old setOrRemove).
    static func save(udKey: String, value: String?) {
        let defaults = UserDefaults.standard
        if let value, !value.isEmpty { defaults.set(value, forKey: udKey) } else { defaults.removeObject(forKey: udKey) }
        setKeychain(account: udKey, value: value)
    }

    /// UserDefaults-first read — identical to the plain UserDefaults accessor
    /// the registry used before WS-3. When UserDefaults holds a value but the
    /// Keychain does not (pre-WS-3 install), the Keychain copy is backfilled.
    static func load(udKey: String) -> String {
        let stored = UserDefaults.standard.string(forKey: udKey)
        if let stored, !stored.isEmpty {
            ensureKeychain(account: udKey, value: stored)
            return stored
        }
        // Kit-local migration guard: the kit's earlier bridge was
        // Keychain-as-store-of-record and PURGED the UserDefaults copies, so
        // those installs hold a secret only in the Keychain. Serve it and
        // backfill the UserDefaults mirror so dual write stays consistent
        // (no logout when updating past that bridge).
        if let kc = keychainValue(account: udKey), !kc.isEmpty {
            UserDefaults.standard.set(kc, forKey: udKey)
            return kc
        }
        return ""
    }

    /// Remove the Keychain copies for these accounts. The UserDefaults side is
    /// the caller's responsibility (clearAccountSession removes its own mirror).
    static func deleteKeychain(accounts: [String]) {
        for account in accounts { deleteKeychain(account: account) }
    }

    // MARK: - Keychain

    /// Internal for tests: read one protected value back.
    static func keychainValue(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        guard status == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func setKeychain(account: String, value: String?) {
        deleteKeychain(account: account)
        guard let value, !value.isEmpty else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    private static func deleteKeychain(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    private static func ensureKeychain(account: String, value: String) {
        guard keychainValue(account: account) == nil else { return }
        setKeychain(account: account, value: value)
    }
}