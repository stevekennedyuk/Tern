import Foundation

/// How synced data is split into keychain records: one record per host and one per
/// known-host entry. Separate records let two devices edit different hosts at the same
/// time without one overwriting the other, and let a deletion on one device reach the rest.
///
/// Pure functions, so they are tested on Linux as well as Apple platforms.
public enum SyncRecords {
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]      // stable bytes, so unchanged records compare equal
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()

    // MARK: Hosts: account = the host's UUID

    public static func records(for hosts: [HostProfile]) -> [String: Data] {
        var out: [String: Data] = [:]
        for host in hosts {
            if let data = try? encoder.encode(host) { out[host.id.uuidString] = data }
        }
        return out
    }

    public static func hosts(from records: [String: Data]) -> [HostProfile] {
        records.values
            .compactMap { try? decoder.decode(HostProfile.self, from: $0) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
    }

    // MARK: Known hosts: account = "host:port"

    public static func records(for db: KnownHostsDatabase) -> [String: Data] {
        var out: [String: Data] = [:]
        for (hostPort, keys) in db.entries where !keys.isEmpty {
            if let data = try? encoder.encode(keys) { out[hostPort] = data }
        }
        return out
    }

    public static func knownHosts(from records: [String: Data]) -> KnownHostsDatabase {
        var db = KnownHostsDatabase()
        for (hostPort, data) in records {
            if let keys = try? decoder.decode([String].self, from: data), !keys.isEmpty { db.entries[hostPort] = keys }
        }
        return db
    }

    // MARK: Changes

    /// What to write and delete to turn `old` into `new`.
    public static func changes(from old: [String: Data], to new: [String: Data]) -> (upserts: [String: Data], deletions: [String]) {
        let upserts = new.filter { old[$0.key] != $0.value }
        let deletions = old.keys.filter { new[$0] == nil }.sorted()
        return (upserts, deletions)
    }

    /// Records in `legacy` that the keychain doesn't have yet. The keychain wins for any
    /// record in both, because it is the newer store.
    public static func missing(from current: [String: Data], in legacy: [String: Data]) -> [String: Data] {
        legacy.filter { current[$0.key] == nil }
    }
}
