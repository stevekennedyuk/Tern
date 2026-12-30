import Foundation

/// A local port forward (`ssh -L`): Tern listens on 127.0.0.1:`localPort` while the session
/// is open, and the server connects each accepted connection on to `remoteHost`:`remotePort`.
///
/// Tern only ever listens on the loopback address, so nothing else on the network can use
/// the tunnel.
public struct PortForward: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var localPort: Int
    /// As seen from the server: "localhost" means the server itself.
    public var remoteHost: String
    public var remotePort: Int
    public var isEnabled: Bool

    public init(id: UUID = UUID(), localPort: Int, remoteHost: String = "localhost", remotePort: Int, isEnabled: Bool = true) {
        self.id = id
        self.localPort = localPort
        self.remoteHost = remoteHost
        self.remotePort = remotePort
        self.isEnabled = isEnabled
    }

    /// Ports below 1024 are privileged on most systems, and ones a phone has no business
    /// listening on, so Tern only listens on 1024–65535.
    public static let localPortRange = 1024...65535
    public static let remotePortRange = 1...65535
    public static let maximumPerHost = 10

    /// "localhost:8080 → db.internal:5432"
    public var summary: String { "localhost:\(localPort) → \(remoteHost):\(remotePort)" }

    /// A local port to suggest for a remote one: the same number when it's 1024 or above,
    /// otherwise 8000 + the port for well-known ones (80 → 8080, 443 → 8443) or 10000 + port.
    public static func suggestedLocalPort(for remotePort: Int) -> Int {
        if localPortRange.contains(remotePort) { return remotePort }
        switch remotePort {
        case 80: return 8080
        case 443: return 8443
        default: return 10_000 + max(1, remotePort)
        }
    }

    /// Why this forward can't be used, or nil if it's fine. `others` are the host's other forwards.
    public func problem(among others: [PortForward]) -> String? {
        guard Self.localPortRange.contains(localPort) else {
            return "The local port must be between \(Self.localPortRange.lowerBound) and \(Self.localPortRange.upperBound)."
        }
        guard Self.remotePortRange.contains(remotePort) else {
            return "The remote port must be between 1 and 65535."
        }
        let host = remoteHost.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return "Enter the remote host, for example localhost." }
        guard host.count <= 253, !host.hasPrefix("-"),
              host.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || ".-_:[]".unicodeScalars.contains($0) })
        else { return "“\(host)” isn't a valid host name or address." }
        // The first forward on a port keeps it; later ones (or a new one being added) clash.
        let earlier = others.firstIndex(where: { $0.id == id }).map { others[..<$0] } ?? others[...]
        if isEnabled, earlier.contains(where: { $0.id != id && $0.isEnabled && $0.localPort == localPort }) {
            return "Another forward already uses local port \(localPort)."
        }
        return nil
    }

    /// Common services, to fill in the remote port.
    public struct Preset: Hashable, Sendable {
        public let name: String
        public let port: Int
    }

    public static let presets: [Preset] = [
        .init(name: "Web (HTTP)", port: 80), .init(name: "Web (HTTPS)", port: 443),
        .init(name: "Web app", port: 3000), .init(name: "Web app", port: 8000),
        .init(name: "PostgreSQL", port: 5432), .init(name: "MySQL / MariaDB", port: 3306),
        .init(name: "Redis", port: 6379), .init(name: "MongoDB", port: 27017),
        .init(name: "VNC", port: 5900), .init(name: "Home Assistant", port: 8123),
    ]
}

extension Array where Element == PortForward {
    /// The forwards that will actually be opened: enabled, valid, and at most the per-host limit.
    public var usable: [PortForward] {
        Array(filter { $0.isEnabled && $0.problem(among: self) == nil }.prefix(PortForward.maximumPerHost))
    }
}
