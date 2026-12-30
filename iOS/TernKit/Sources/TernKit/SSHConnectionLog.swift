import Foundation
import NIOCore
import NIOSSH
import NIOPosix
#if canImport(Network)
import Network
#endif

/// What the server announced before encryption started: its version line and the algorithms
/// in its first KEXINIT packet. Both are sent in the clear, so reading them changes nothing.
public struct SSHServerOffer: Equatable, Sendable {
    public var version: String?
    public var keyExchange: [String] = []
    public var hostKeys: [String] = []
    public var ciphersClientToServer: [String] = []
    public var ciphersServerToClient: [String] = []
    public var macsClientToServer: [String] = []
    public var compressionClientToServer: [String] = []

    public init(version: String? = nil) { self.version = version }
}

/// The algorithms Tern can use (those built into SwiftNIO SSH), in the order it prefers them.
public enum SSHSupportedAlgorithms {
    public static let keyExchange = ["ecdh-sha2-nistp384", "ecdh-sha2-nistp256", "ecdh-sha2-nistp521",
                                     "curve25519-sha256", "curve25519-sha256@libssh.org"]
    public static let hostKeys = ["ssh-ed25519", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp521"]
    public static let ciphers = ["aes256-gcm@openssh.com", "aes128-gcm@openssh.com"]

    /// What the connection will use: the client's first choice that the server also offers
    /// (RFC 4253 §7.1). Nil when any category has no match.
    public static func agreed(with offer: SSHServerOffer) -> (keyExchange: String, hostKey: String, cipher: String)? {
        guard let kex = keyExchange.first(where: offer.keyExchange.contains),
              let hostKey = hostKeys.first(where: offer.hostKeys.contains),
              let cipher = ciphers.first(where: offer.ciphersServerToClient.contains),
              ciphers.contains(where: offer.ciphersClientToServer.contains) else { return nil }
        return (kex, hostKey, cipher)
    }

    /// A plain explanation when the server shares no algorithm with Tern in some category, else nil.
    public static func mismatch(in offer: SSHServerOffer) -> String? {
        func none(_ offered: [String], _ ours: [String]) -> Bool { !offered.isEmpty && !offered.contains(where: ours.contains) }
        if none(offer.hostKeys, hostKeys) {
            let rsaOnly = offer.hostKeys.allSatisfy { $0.contains("rsa") }
            return rsaOnly
                ? "This server only offers RSA host keys (\(offer.hostKeys.joined(separator: ", "))), which Tern doesn't support yet. Adding an Ed25519 or ECDSA host key on the server fixes this."
                : "This server's host key types (\(offer.hostKeys.joined(separator: ", "))) aren't supported by Tern, which accepts \(hostKeys.joined(separator: ", "))."
        }
        if none(offer.keyExchange, keyExchange) {
            return "This server's key exchange methods (\(offer.keyExchange.joined(separator: ", "))) aren't supported by Tern, which uses Curve25519 or NIST ECDH."
        }
        if none(offer.ciphersClientToServer, ciphers) || none(offer.ciphersServerToClient, ciphers) {
            let list = offer.ciphersClientToServer.isEmpty ? offer.ciphersServerToClient : offer.ciphersClientToServer
            return "This server doesn't offer AES-GCM encryption, which Tern needs. It offers: \(list.joined(separator: ", "))."
        }
        return nil
    }
}

/// Reads the server's identification line and its first (unencrypted) binary packet.
/// Feed it inbound bytes; it stops collecting once it has seen KEXINIT or 64 KB.
public struct SSHGreetingParser: Sendable {
    public enum Event: Equatable, Sendable {
        /// A line sent before the version line (RFC 4253 §4.2 allows these).
        case preamble(String)
        case version(String)
        case offer(SSHServerOffer)
    }

    private var buffer: [UInt8] = []
    private var sawVersion = false
    private var version: String?
    public private(set) var isDone = false

    public init() {}

    public mutating func consume<Bytes: Sequence>(_ bytes: Bytes) -> [Event] where Bytes.Element == UInt8 {
        guard !isDone else { return [] }
        buffer.append(contentsOf: bytes)
        var events: [Event] = []
        while !sawVersion, let nl = buffer.firstIndex(of: 0x0A) {
            var line = Array(buffer[..<nl])
            buffer.removeSubrange(...nl)
            if line.last == 0x0D { line.removeLast() }
            let text = String(decoding: line, as: UTF8.self)
            if text.hasPrefix("SSH-") {
                sawVersion = true
                version = text
                events.append(.version(text))
            } else if !text.isEmpty {
                events.append(.preamble(String(text.prefix(200))))
            }
        }
        if sawVersion, buffer.count >= 5 {
            let length = Int(buffer[0]) << 24 | Int(buffer[1]) << 16 | Int(buffer[2]) << 8 | Int(buffer[3])
            if length > 0, length <= 35_000, buffer.count >= 4 + length {
                let padding = Int(buffer[4])
                let payloadEnd = 4 + length - padding
                if payloadEnd > 5, buffer[5] == 20, let offer = Self.parseKexInit(Array(buffer[5..<payloadEnd]), version: version) {
                    events.append(.offer(offer))
                }
                isDone = true
            } else if length > 35_000 || length == 0 {
                isDone = true
            }
        }
        if buffer.count > 65_536 { isDone = true }
        if isDone { buffer = [] }
        return events
    }

    /// KEXINIT: byte 20, 16-byte cookie, then ten name-lists (RFC 4253 §7.1).
    static func parseKexInit(_ payload: [UInt8], version: String?) -> SSHServerOffer? {
        var i = 17
        var lists: [[String]] = []
        for _ in 0..<10 {
            guard i + 4 <= payload.count else { return nil }
            let n = Int(payload[i]) << 24 | Int(payload[i + 1]) << 16 | Int(payload[i + 2]) << 8 | Int(payload[i + 3])
            i += 4
            guard n >= 0, i + n <= payload.count else { return nil }
            let text = String(decoding: payload[i..<(i + n)], as: UTF8.self)
            lists.append(text.isEmpty ? [] : text.split(separator: ",").map(String.init))
            i += n
        }
        var offer = SSHServerOffer(version: version)
        offer.keyExchange = lists[0].filter { !$0.hasPrefix("ext-info-") && !$0.hasPrefix("kex-strict-") }
        offer.hostKeys = lists[1]
        offer.ciphersClientToServer = lists[2]
        offer.ciphersServerToClient = lists[3]
        offer.macsClientToServer = lists[4]
        offer.compressionClientToServer = lists[6]
        return offer
    }
}

/// Turns the errors that can end a connection into sentences a person can act on.
public enum SSHErrorExplainer {
    /// `reachedServer` is whether the TCP connection was ever made; before that, a reset
    /// means the same as a refusal (macOS reports either for a closed port).
    public static func message(for error: Error, host: String, port: Int, offer: SSHServerOffer?, connected: Bool,
                               reachedServer: Bool = true) -> String {
        if let error = error as? SSHSessionError { return error.errorDescription ?? "\(error)" }
        // Before the session is up, an algorithm mismatch explains most abrupt closes.
        if !connected, let offer, let mismatch = SSHSupportedAlgorithms.mismatch(in: offer) { return mismatch }
        if let error = error as? NIOSSHError {
            switch error.type {
            case .keyExchangeNegotiationFailure:
                return "Tern and the server have no encryption method in common."
            case .unsupportedVersion:
                return "\(host):\(port) didn't answer as an SSH-2 server."
            case .tcpShutdown:
                return "The server closed the connection."
            case .invalidHostKeyForKeyExchange, .invalidExchangeHashSignature:
                return "The server's host key signature didn't verify."
            case .channelSetupRejected:
                return "The server refused to open a session."
            default:
                return "SSH error: \(error)"
            }
        }
        if let error = error as? ChannelError {
            switch error {
            case .connectTimeout:
                return "Timed out connecting to \(host):\(port). Check the address, and that the server is reachable from this network."
            case .eof, .ioOnClosedChannel, .alreadyClosed, .outputClosed, .inputClosed:
                return "The server closed the connection."
            default:
                return "Connection error: \(error)"
            }
        }
        #if canImport(Network)
        if let error = error as? NWError {
            switch error {
            case .posix(let code):
                let errno = !reachedServer && code.rawValue == ECONNRESET ? ECONNREFUSED : code.rawValue
                return posixMessage(errno, host: host, port: port) ?? error.localizedDescription
            case .dns: return "Couldn't find \(host). Check the host name, or your network's DNS."
            default: return error.localizedDescription
            }
        }
        #endif
        if let error = error as? NIOConnectionError {
            if let first = error.connectionErrors.first {
                return message(for: first.error, host: host, port: port, offer: offer, connected: connected,
                               reachedServer: reachedServer)
            }
            if error.dnsAError != nil || error.dnsAAAAError != nil {
                return "Couldn't find \(host). Check the host name, or your network's DNS."
            }
        }
        if let error = error as? IOError {
            let errno = !reachedServer && error.errnoCode == ECONNRESET ? ECONNREFUSED : error.errnoCode
            if let message = posixMessage(errno, host: host, port: port) { return message }
        }
        return (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }

    static func posixMessage(_ code: Int32, host: String, port: Int) -> String? {
        switch code {
        case ECONNREFUSED: return "Connection refused: nothing is accepting SSH connections on \(host) port \(port)."
        case ETIMEDOUT: return "Timed out connecting to \(host):\(port). Check the address, and that the server is reachable from this network."
        case EHOSTUNREACH, EHOSTDOWN: return "\(host) can't be reached from this network."
        case ENETUNREACH, ENETDOWN: return "No network connection."
        case ECONNRESET: return "The server reset the connection."
        case EPIPE: return "The connection was lost."
        default: return nil
        }
    }
}

/// Passes every byte straight through, showing the greeting to a parser on the way.
final class GreetingProbeHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer

    private var parser = SSHGreetingParser()
    private let onEvent: (SSHGreetingParser.Event) -> Void

    init(onEvent: @escaping (SSHGreetingParser.Event) -> Void) { self.onEvent = onEvent }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if !parser.isDone {
            let buffer = unwrapInboundIn(data)
            for event in parser.consume(buffer.readableBytesView) { onEvent(event) }
        }
        context.fireChannelRead(data)
    }
}
