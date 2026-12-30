import Foundation

/// A saved connection. Synced between devices as JSON (see docs/SYNC-FORMAT.md).
public struct HostProfile: Codable, Identifiable, Hashable, Sendable {
    public enum AuthMethod: String, Codable, CaseIterable, Sendable {
        case key, password
    }

    public var id: UUID
    public var name: String
    public var hostname: String
    public var port: Int
    public var username: String
    public var authMethod: AuthMethod
    /// Identifier of a key in the key store when `authMethod == .key`.
    public var keyID: UUID?
    /// Optional command typed into the shell once it starts (e.g. `tmux new -A -s main`).
    public var startupCommand: String?
    /// Theme override; nil uses the app default.
    public var themeID: String?
    public var lastConnected: Date?
    /// Show each connection step in the terminal, like `ssh -v`. Missing (older data) means off.
    public var verboseLog: Bool?
    /// Seconds between keep-alive checks; 0 turns them off. Missing means the default.
    public var keepAliveSeconds: Int?
    /// Another saved host to connect through (ProxyJump). Missing means connect directly.
    public var jumpHostID: UUID?
    /// Local port forwards opened while a session to this host is connected.
    public var forwards: [PortForward]?

    public init(id: UUID = UUID(), name: String = "", hostname: String = "", port: Int = 22,
                username: String = "", authMethod: AuthMethod = .key, keyID: UUID? = nil,
                startupCommand: String? = nil, themeID: String? = nil, lastConnected: Date? = nil,
                verboseLog: Bool? = nil, keepAliveSeconds: Int? = nil, jumpHostID: UUID? = nil,
                forwards: [PortForward]? = nil) {
        self.id = id
        self.name = name
        self.hostname = hostname
        self.port = port
        self.username = username
        self.authMethod = authMethod
        self.keyID = keyID
        self.startupCommand = startupCommand
        self.themeID = themeID
        self.lastConnected = lastConnected
        self.verboseLog = verboseLog
        self.keepAliveSeconds = keepAliveSeconds
        self.jumpHostID = jumpHostID
        self.forwards = forwards
    }

    public var isVerbose: Bool { verboseLog ?? false }

    /// The keep-alive choices offered in the host editor, in seconds (0 = off).
    public static let keepAliveChoices = [0, 15, 30, 60, 120]
    public static let defaultKeepAliveSeconds = 30
    /// Seconds between keep-alives, or 0 for off. Unknown values fall back to the default.
    public var effectiveKeepAliveSeconds: Int {
        guard let keepAliveSeconds else { return Self.defaultKeepAliveSeconds }
        return Self.keepAliveChoices.contains(keepAliveSeconds) ? keepAliveSeconds : Self.defaultKeepAliveSeconds
    }
    public var portForwards: [PortForward] { forwards ?? [] }
    public var displayName: String { name.isEmpty ? hostname : name }
    public var address: String { port == 22 ? "\(username)@\(hostname)" : "\(username)@\(hostname):\(port)" }
    public var isValid: Bool { !hostname.trimmingCharacters(in: .whitespaces).isEmpty && !username.isEmpty && (1...65535).contains(port) }
}

/// Trust-on-first-use host key database, keyed by `host:port`.
public struct KnownHostsDatabase: Codable, Equatable, Sendable {
    public enum Verdict: Equatable, Sendable {
        case trusted
        case unknown
        /// The server presented a different key from the one(s) on record — possible MITM.
        case changed(previous: [String])
    }

    /// `host:port` → OpenSSH public key lines (`type base64`).
    public var entries: [String: [String]] = [:]

    public init() {}

    static func entryKey(_ host: String, _ port: Int) -> String { "\(host.lowercased()):\(port)" }

    /// `type base64` without any comment, for comparison.
    static func normalise(_ keyLine: String) -> String {
        keyLine.split(separator: " ").prefix(2).joined(separator: " ")
    }

    public func verdict(host: String, port: Int, keyLine: String) -> Verdict {
        guard let known = entries[Self.entryKey(host, port)], !known.isEmpty else { return .unknown }
        let key = Self.normalise(keyLine)
        if known.contains(key) { return .trusted }
        // A different key *type* from an already-known host is still suspicious; treat as changed.
        return .changed(previous: known)
    }

    public mutating func trust(host: String, port: Int, keyLine: String, replacingExisting: Bool = false) {
        let k = Self.entryKey(host, port)
        let key = Self.normalise(keyLine)
        if replacingExisting { entries[k] = [key] } else if !(entries[k]?.contains(key) ?? false) { entries[k, default: []].append(key) }
    }

    public mutating func forget(host: String, port: Int) {
        entries[Self.entryKey(host, port)] = nil
    }
}
