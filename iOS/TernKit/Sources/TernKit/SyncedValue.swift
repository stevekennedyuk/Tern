#if canImport(Combine) && canImport(Darwin)
import Combine
import Foundation

/// A small Codable value synced through iCloud key-value storage (NSUbiquitousKeyValueStore),
/// mirrored to UserDefaults so it still works with iCloud off or before the first sync.
///
/// Used for host profiles and known hosts — tiny JSON blobs, well under the 1 MB KVS limit.
/// Secrets never go here; they live in the keychain.
@MainActor
public final class SyncedValue<Value: Codable & Equatable>: ObservableObject {
    @Published public var value: Value {
        didSet { if value != oldValue { persist() } }
    }

    private let key: String
    private let cloud = NSUbiquitousKeyValueStore.default
    private let local = UserDefaults.standard
    private var observer: NSObjectProtocol?

    public init(key: String, default defaultValue: Value) {
        self.key = key
        self.value = Self.decode(NSUbiquitousKeyValueStore.default.data(forKey: key))
            ?? Self.decode(UserDefaults.standard.data(forKey: key))
            ?? defaultValue
        observer = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: cloud, queue: .main
        ) { [weak self] note in
            let keys = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String] ?? []
            guard keys.contains(key) else { return }
            MainActor.assumeIsolated { self?.reloadFromCloud() }
        }
        cloud.synchronize()
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    private func reloadFromCloud() {
        guard let fresh = Self.decode(cloud.data(forKey: key)), fresh != value else { return }
        value = fresh
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(value) else { return }
        cloud.set(data, forKey: key)
        local.set(data, forKey: key)
    }

    private static func decode(_ data: Data?) -> Value? {
        data.flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }
}
#endif
