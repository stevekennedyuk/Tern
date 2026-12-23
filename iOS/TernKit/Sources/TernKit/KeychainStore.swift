#if canImport(Security)
import Foundation
import Security

/// Metadata kept alongside each private key (stored in the item's `kSecAttrGeneric`).
public struct StoredKey: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var algorithm: KeyAlgorithm
    public var createdAt: Date
    public var publicKeyLine: String
    public var fingerprint: String
    /// True when the item lives in iCloud Keychain and is available on all the user's devices.
    public var synced: Bool
}

public enum KeychainError: LocalizedError {
    case status(OSStatus)
    case notFound

    public var errorDescription: String? {
        switch self {
        case .status(let s): return (SecCopyErrorMessageString(s, nil) as String?) ?? "Keychain error \(s)"
        case .notFound: return "Key not found in the keychain."
        }
    }
}

/// Private keys live in the keychain. Exportable keys are marked synchronizable, so iCloud
/// Keychain carries them (end-to-end encrypted) to every iPhone/iPad/Mac on the same Apple ID —
/// no CloudKit container or server of our own involved. Secure Enclave keys stay on-device.
public enum KeychainKeyStore {
    static let service = "uk.nettek.Tern.sshkey"

    public static func all() throws -> [StoredKey] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { throw KeychainError.status(status) }
        let decoder = JSONDecoder()
        return items
            .compactMap { ($0[kSecAttrGeneric as String] as? Data).flatMap { try? decoder.decode(StoredKey.self, from: $0) } }
            .sorted { $0.createdAt < $1.createdAt }
    }

    @discardableResult
    public static func save(_ pair: SSHKeyPair, name: String) throws -> StoredKey {
        let meta = StoredKey(id: UUID(), name: name, algorithm: pair.algorithm, createdAt: Date(),
                             publicKeyLine: try pair.authorizedKeysLine(), fingerprint: try pair.fingerprint(),
                             synced: pair.algorithm.isExportable)
        var item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: meta.id.uuidString,
            kSecAttrLabel as String: "Tern SSH key: \(name)",
            kSecAttrGeneric as String: try JSONEncoder().encode(meta),
            kSecValueData as String: pair.privateKeyData,
            kSecAttrSynchronizable as String: meta.synced,
            // Readable only while the device is unlocked; never in a device backup for on-device keys.
            kSecAttrAccessible as String: meta.synced ? kSecAttrAccessibleWhenUnlocked : kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        if !meta.synced { item[kSecAttrSynchronizable as String] = false }
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.status(status) }
        return meta
    }

    public static func keyPair(for id: UUID) throws -> SSHKeyPair {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { throw KeychainError.notFound }
        guard status == errSecSuccess,
              let dict = result as? [String: Any],
              let data = dict[kSecValueData as String] as? Data,
              let metaData = dict[kSecAttrGeneric as String] as? Data,
              let meta = try? JSONDecoder().decode(StoredKey.self, from: metaData)
        else { throw KeychainError.status(status) }
        let comment = meta.publicKeyLine.split(separator: " ").dropFirst(2).joined(separator: " ")
        return SSHKeyPair(algorithm: meta.algorithm, privateKeyData: data, comment: comment)
    }

    public static func rename(_ key: StoredKey, to name: String) throws {
        var meta = key
        meta.name = name
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.id.uuidString,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
        let update: [String: Any] = [
            kSecAttrGeneric as String: try JSONEncoder().encode(meta),
            kSecAttrLabel as String: "Tern SSH key: \(name)",
        ]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        guard status == errSecSuccess else { throw KeychainError.status(status) }
    }

    /// Deleting a synced key removes it from every device.
    public static func delete(_ id: UUID) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError.status(status) }
    }
}

/// Optional saved host passwords, also via iCloud Keychain.
public enum PasswordVault {
    static let service = "uk.nettek.Tern.password"

    private static func base(_ hostID: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: hostID.uuidString,
         kSecAttrSynchronizable as String: kSecAttrSynchronizableAny]
    }

    public static func password(for hostID: UUID) -> String? {
        var q = base(hostID)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func set(_ password: String?, for hostID: UUID) {
        SecItemDelete(base(hostID) as CFDictionary)
        guard let password, !password.isEmpty else { return }
        var item = base(hostID)
        item[kSecAttrSynchronizable as String] = true
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        item[kSecValueData as String] = Data(password.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }
}
#endif
