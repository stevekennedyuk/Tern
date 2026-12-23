#if canImport(Security) && canImport(Combine)
import Combine
import Foundation
import Security

/// A table of records in iCloud Keychain: one synchronizable generic-password item per record.
///
/// iCloud Keychain is end-to-end encrypted: Apple can't read it, and a new device only gets it
/// after the user approves it with another device's passcode or their Apple Account password.
/// With iCloud Keychain off, the items simply stay on this device.
public enum KeychainRecords {
    private static func base(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrSynchronizable as String: kSecAttrSynchronizableAny]
    }

    /// Every record for `service`. Throws (rather than returning nothing) when the keychain
    /// can't be read, for example while the device is locked, so callers never mistake an
    /// unreadable keychain for an empty one.
    public static func all(service: String) throws -> [String: Data] {
        var q = base(service)
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        q[kSecReturnAttributes as String] = true
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return [:] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { throw KeychainError.status(status) }
        var out: [String: Data] = [:]
        for item in items {
            if let account = item[kSecAttrAccount as String] as? String, let data = item[kSecValueData as String] as? Data {
                out[account] = data
            }
        }
        return out
    }

    public static func set(_ data: Data, account: String, service: String, label: String) throws {
        var q = base(service)
        q[kSecAttrAccount as String] = account
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(q as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = base(service)
            item[kSecAttrAccount as String] = account
            item[kSecAttrSynchronizable as String] = true
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            item[kSecAttrLabel as String] = label
            item[kSecValueData as String] = data
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError.status(status) }
    }

    public static func delete(account: String, service: String) throws {
        var q = base(service)
        q[kSecAttrAccount as String] = account
        let status = SecItemDelete(q as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError.status(status) }
    }
}

/// A value kept in iCloud Keychain as a set of records, published for SwiftUI.
///
/// Setting `value` writes only the records that changed. `reload()` reads the keychain again
/// to pick up changes from the user's other devices (the keychain sends no notifications, so
/// the app calls it when it becomes active and every so often while it's open).
@MainActor
public final class KeychainSyncedValue<Value: Equatable>: ObservableObject {
    @Published public var value: Value {
        didSet { if !applyingStored, value != oldValue { persist() } }
    }
    @Published public private(set) var lastError: String?

    private let service: String
    private let label: String
    private let toRecords: (Value) -> [String: Data]
    private let fromRecords: ([String: Data]) -> Value
    private let legacy: Legacy?
    /// The records as last read from or written to the keychain.
    private var stored: [String: Data] = [:]
    private var applyingStored = false

    /// Where this value used to live (iCloud key-value storage, mirrored to UserDefaults).
    public struct Legacy {
        public let key: String
        public let decode: (Data) -> Value?
        public init(key: String, decode: @escaping (Data) -> Value?) {
            self.key = key
            self.decode = decode
        }
    }

    public init(service: String, label: String, empty: Value,
                toRecords: @escaping (Value) -> [String: Data],
                fromRecords: @escaping ([String: Data]) -> Value,
                legacy: Legacy? = nil) {
        self.service = service
        self.label = label
        self.toRecords = toRecords
        self.fromRecords = fromRecords
        self.legacy = legacy
        self.value = empty
        reload()
    }

    /// Reads the keychain and publishes any change. If the keychain can't be read, the current
    /// value is kept and nothing is written.
    public func reload() {
        do {
            var records = try KeychainRecords.all(service: service)
            records = try migrateLegacy(into: records)
            lastError = nil
            guard records != stored || value != fromRecords(records) else { return }
            stored = records
            applyingStored = true
            value = fromRecords(records)
            applyingStored = false
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func persist() {
        let target = toRecords(value)
        let (upserts, deletions) = SyncRecords.changes(from: stored, to: target)
        do {
            for (account, data) in upserts {
                try KeychainRecords.set(data, account: account, service: service, label: label)
                stored[account] = data
            }
            for account in deletions {
                try KeychainRecords.delete(account: account, service: service)
                stored[account] = nil
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Moves data from the old iCloud key-value store into the keychain, once per device and
    /// again if older data turns up later, then removes the old copies.
    private func migrateLegacy(into records: [String: Data]) throws -> [String: Data] {
        guard let legacy else { return records }
        let cloud = NSUbiquitousKeyValueStore.default
        let local = UserDefaults.standard
        let blobs = [cloud.data(forKey: legacy.key), local.data(forKey: legacy.key)].compactMap { $0 }
        guard !blobs.isEmpty else { return records }
        var merged = records
        for blob in blobs {
            guard let old = legacy.decode(blob) else { continue }
            for (account, data) in SyncRecords.missing(from: merged, in: toRecords(old)) {
                try KeychainRecords.set(data, account: account, service: service, label: label)
                merged[account] = data
            }
        }
        cloud.removeObject(forKey: legacy.key)
        local.removeObject(forKey: legacy.key)
        return merged
    }
}
#endif
