import Foundation
import NIOCore
import NIOSSH
#if canImport(Network)
import NIOTransportServices
#else
import NIOPosix
#endif

public enum SSHSessionState: Equatable, Sendable {
    case idle
    case connecting
    case connected
    case closed(reason: String?)

    public var isLive: Bool { self == .connecting || self == .connected }
}

public enum SSHSessionError: LocalizedError, Sendable {
    case hostKeyRejected
    case authenticationFailed
    case shellRejected
    case unexpectedChannelType

    public var errorDescription: String? {
        switch self {
        case .hostKeyRejected: return "Host key not trusted."
        case .authenticationFailed: return "Authentication failed."
        case .shellRejected: return "The server refused to start a shell."
        case .unexpectedChannelType: return "Unexpected SSH channel type."
        }
    }
}

/// Everything the UI needs to decide whether to trust a server's host key.
public struct HostKeyChallenge: Sendable, Equatable {
    public let host: String
    public let port: Int
    public let keyLine: String
    public let fingerprint: String
}

public struct SSHConnectionConfig: Sendable {
    public var host: String
    public var port: Int
    public var username: String
    public var privateKey: NIOSSHPrivateKey?
    public var term: String
    public var environment: [String: String]
    public var connectTimeout: TimeAmount

    public init(host: String, port: Int = 22, username: String, privateKey: NIOSSHPrivateKey? = nil,
                term: String = "xterm-256color",
                environment: [String: String] = ["LANG": "en_GB.UTF-8", "COLORTERM": "truecolor", "TERM_PROGRAM": "Tern"],
                connectTimeout: TimeAmount = .seconds(15)) {
        self.host = host
        self.port = port
        self.username = username
        self.privateKey = privateKey
        self.term = term
        self.environment = environment
        self.connectTimeout = connectTimeout
    }
}

/// One event loop thread for every session in the app — SSH is I/O bound, and a single
/// loop keeps the footprint tiny. On Apple platforms it runs on Network.framework.
enum SharedEventLoop {
    #if canImport(Network)
    static let group = NIOTSEventLoopGroup(loopCount: 1, defaultQoS: .userInitiated)
    #else
    static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    #endif
}

/// An interactive SSH shell: TCP → SSH transport → one session channel with a PTY.
///
/// Output is coalesced and delivered on the main queue, at most one hop per run-loop turn,
/// so a flood of output (e.g. `cat` of a large file) doesn't swamp the main thread.
public final class SSHShellSession: @unchecked Sendable {
    public typealias HostKeyVerifier = @Sendable (HostKeyChallenge) async -> Bool
    /// Asked for a password; `attempt` starts at 1. Return nil to give up.
    public typealias PasswordProvider = @Sendable (_ attempt: Int) async -> String?

    public let config: SSHConnectionConfig
    private let hostKeyVerifier: HostKeyVerifier
    private let passwordProvider: PasswordProvider?

    /// Called on the main queue with batches of bytes from the remote PTY.
    public var onOutput: (([UInt8]) -> Void)?
    /// Called on the main queue whenever the connection state changes.
    public var onStateChange: ((SSHSessionState) -> Void)?
    /// Called on the main queue with each step of connecting, like `ssh -v`. Never contains
    /// passwords, passphrases or key material.
    public var onLog: ((String) -> Void)?

    /// Every log line so far, each prefixed with the seconds since `start()`.
    public var log: [String] { lock.withLock { logLines } }

    private let lock = NSLock()
    private var tcpChannel: Channel?
    private var shellChannel: Channel?
    private var size = (cols: 80, rows: 24)
    private var pendingOutput: [UInt8] = []
    private var flushScheduled = false
    private var state: SSHSessionState = .idle
    private var failure: String?
    private var exitStatus: Int?
    private var logLines: [String] = []
    private var startTime = DispatchTime.now()
    private var serverOffer: SSHServerOffer?
    private var everConnected = false

    public init(config: SSHConnectionConfig, hostKeyVerifier: @escaping HostKeyVerifier, passwordProvider: PasswordProvider?) {
        self.config = config
        self.hostKeyVerifier = hostKeyVerifier
        self.passwordProvider = passwordProvider
    }

    deinit { tcpChannel?.close(promise: nil) }

    // MARK: Public API

    public func start() {
        guard lock.withLock({ state == .idle }) else { return }
        lock.withLock { startTime = .now() }
        setState(.connecting)
        record("Connecting to \(config.host) port \(config.port) as \(config.username)…")

        let logger: @Sendable (String) -> Void = { [weak self] in self?.record($0) }
        let userAuth = UserAuthDelegate(username: config.username, key: config.privateKey,
                                        passwordProvider: passwordProvider, log: logger)
        let hostAuth = HostKeyDelegate(host: config.host, port: config.port, verifier: hostKeyVerifier, log: logger)

        connectTCP { channel in
            channel.eventLoop.makeCompletedFuture {
                // Like the other handlers, this holds the session until the channel closes.
                try channel.pipeline.syncOperations.addHandler(GreetingProbeHandler { event in
                    self.greeting(event)
                })
                let ssh = NIOSSHHandler(
                    role: .client(.init(userAuthDelegate: userAuth, serverAuthDelegate: hostAuth)),
                    allocator: channel.allocator,
                    inboundChildChannelInitializer: nil)
                try channel.pipeline.syncOperations.addHandler(ssh)
                try channel.pipeline.syncOperations.addHandler(ConnectionErrorHandler(session: self))
            }
        }
        .flatMap { channel -> EventLoopFuture<Channel> in
            self.lock.withLock { self.tcpChannel = channel }
            let address = channel.remoteAddress?.ipAddress.map { " (\($0))" } ?? ""
            self.record("Connected to \(self.config.host)\(address) in \(self.elapsedMilliseconds()) ms")
            channel.closeFuture.whenComplete { _ in self.transportClosed() }
            let promise = channel.eventLoop.makePromise(of: Channel.self)
            do {
                let ssh = try channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                ssh.createChannel(promise, channelType: .session) { child, type in
                    child.eventLoop.makeCompletedFuture {
                        guard type == .session else { throw SSHSessionError.unexpectedChannelType }
                        try child.syncOptions?.setOption(ChannelOptions.allowRemoteHalfClosure, value: true)
                        try child.pipeline.syncOperations.addHandler(ShellChannelHandler(session: self))
                    }
                }
            } catch {
                promise.fail(error)
            }
            return promise.futureResult
        }
        .whenComplete { result in
            switch result {
            case .success(let shell):
                self.lock.withLock { self.shellChannel = shell; self.everConnected = true }
                self.setState(.connected)
            case .failure(let error):
                self.fail(error)
            }
        }
    }

    public func send<Bytes: Sequence>(_ bytes: Bytes) where Bytes.Element == UInt8 {
        guard let channel = lock.withLock({ shellChannel }) else { return }
        let buffer = channel.allocator.buffer(bytes: bytes)
        channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer)), promise: nil)
    }

    public func send(_ text: String) { send(Array(text.utf8)) }

    public func resize(cols: Int, rows: Int) {
        guard cols > 0, rows > 0 else { return }
        let channel: Channel? = lock.withLock {
            guard size != (cols, rows) else { return nil }
            size = (cols, rows)
            return shellChannel
        }
        channel?.triggerUserOutboundEvent(
            SSHChannelRequestEvent.WindowChangeRequest(terminalCharacterWidth: cols, terminalRowHeight: rows,
                                                       terminalPixelWidth: 0, terminalPixelHeight: 0),
            promise: nil)
    }

    public func close() {
        lock.withLock { tcpChannel }?.close(promise: nil)
    }

    // MARK: Internals (event loop side)

    var currentSize: (cols: Int, rows: Int) { lock.withLock { size } }

    func deliver(_ bytes: ByteBufferView) {
        let schedule: Bool = lock.withLock {
            pendingOutput.append(contentsOf: bytes)
            if flushScheduled { return false }
            flushScheduled = true
            return true
        }
        guard schedule else { return }
        DispatchQueue.main.async { [self] in
            let chunk: [UInt8] = lock.withLock {
                defer { pendingOutput.removeAll(keepingCapacity: true); flushScheduled = false }
                return pendingOutput
            }
            onOutput?(chunk)
        }
    }

    func recordExit(_ status: Int) {
        lock.withLock { exitStatus = status }
        record("Remote shell exited with status \(status)")
    }

    func fail(_ error: Error) {
        let (offer, connected) = lock.withLock { (serverOffer, everConnected) }
        let message = SSHErrorExplainer.message(for: error, host: config.host, port: config.port,
                                                offer: offer, connected: connected)
        let first: Bool = lock.withLock {
            guard failure == nil else { return false }
            failure = message
            return true
        }
        if first {
            record("Error: \(String(describing: error))")
            if message != String(describing: error) { record(message) }
        }
        close()
        transportClosed()
    }

    /// Adds a line to the log and passes it to `onLog`.
    func record(_ line: String) {
        lock.withLock {
            let seconds = Double(DispatchTime.now().uptimeNanoseconds &- startTime.uptimeNanoseconds) / 1e9
            logLines.append(String(format: "+%.3f ", seconds) + line)
            if logLines.count > 500 { logLines.removeFirst(logLines.count - 500) }
        }
        DispatchQueue.main.async { [self] in onLog?(line) }
    }

    private func elapsedMilliseconds() -> Int {
        let start = lock.withLock { startTime }
        return Int((DispatchTime.now().uptimeNanoseconds &- start.uptimeNanoseconds) / 1_000_000)
    }

    private func greeting(_ event: SSHGreetingParser.Event) {
        switch event {
        case .preamble(let line):
            record("Server says: \(line)")
        case .version(let version):
            record("Server version: \(version)")
        case .offer(let offer):
            lock.withLock { serverOffer = offer }
            record("Server key exchange: \(offer.keyExchange.joined(separator: ", "))")
            record("Server host key types: \(offer.hostKeys.joined(separator: ", "))")
            record("Server ciphers: \(offer.ciphersServerToClient.joined(separator: ", "))")
            if let mismatch = SSHSupportedAlgorithms.mismatch(in: offer) {
                record("Problem: \(mismatch)")
            } else if let agreed = SSHSupportedAlgorithms.agreed(with: offer) {
                record("Agreed: \(agreed.keyExchange), \(agreed.hostKey) host key, \(agreed.cipher)")
            }
        }
    }

    func shellClosed() {
        lock.withLock { shellChannel = nil }
        close()
    }

    private func transportClosed() {
        let alreadyClosed: Bool = lock.withLock { if case .closed = state { return true }; return false }
        if !alreadyClosed { record("Connection closed") }
        let reason: String? = lock.withLock {
            if let failure { return failure }
            if let exitStatus, exitStatus != 0 { return "Exited with status \(exitStatus)" }
            return nil
        }
        setState(.closed(reason: reason))
    }

    private func setState(_ new: SSHSessionState) {
        let changed: Bool = lock.withLock {
            if case .closed = state { return false } // terminal state
            guard state != new else { return false }
            state = new
            return true
        }
        guard changed else { return }
        DispatchQueue.main.async { [self] in onStateChange?(new) }
    }

    private func connectTCP(_ initializer: @escaping @Sendable (Channel) -> EventLoopFuture<Void>) -> EventLoopFuture<Channel> {
        #if canImport(Network)
        return NIOTSConnectionBootstrap(group: SharedEventLoop.group)
            .connectTimeout(config.connectTimeout)
            // Fail at once on "connection refused" and similar, instead of Network.framework
            // waiting (and retrying) until the timeout.
            .channelOption(NIOTSChannelOptions.waitForActivity, value: false)
            .channelOption(ChannelOptions.socketOption(.so_keepalive), value: 1)
            .channelOption(ChannelOptions.tcpOption(.tcp_nodelay), value: 1)
            .channelInitializer(initializer)
            .connect(host: config.host, port: config.port)
        #else
        return ClientBootstrap(group: SharedEventLoop.group)
            .connectTimeout(config.connectTimeout)
            .channelOption(ChannelOptions.socketOption(.so_keepalive), value: 1)
            .channelOption(ChannelOptions.tcpOption(.tcp_nodelay), value: 1)
            .channelInitializer(initializer)
            .connect(host: config.host, port: config.port)
        #endif
    }
}

// MARK: - Channel handlers

private final class ShellChannelHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private let session: SSHShellSession

    init(session: SSHShellSession) { self.session = session }

    private var awaitingReplies = ["terminal", "shell"]

    func channelActive(context: ChannelHandlerContext) {
        let config = session.config
        session.record("Logged in; session channel open")
        if !config.environment.isEmpty {
            session.record("Sending environment: \(config.environment.keys.sorted().joined(separator: ", "))")
        }
        for (name, value) in config.environment.sorted(by: { $0.key < $1.key }) {
            // Servers only honour variables listed in AcceptEnv; refusals are harmless.
            context.triggerUserOutboundEvent(
                SSHChannelRequestEvent.EnvironmentRequest(wantReply: false, name: name, value: value), promise: nil)
        }
        let size = session.currentSize
        session.record("Requesting terminal \(size.cols)×\(size.rows) (\(config.term)) and a shell")
        context.triggerUserOutboundEvent(
            SSHChannelRequestEvent.PseudoTerminalRequest(
                wantReply: true, term: config.term,
                terminalCharacterWidth: size.cols, terminalRowHeight: size.rows,
                terminalPixelWidth: 0, terminalPixelHeight: 0,
                terminalModes: SSHTerminalModes([:])),
            promise: nil)
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: true), promise: nil)
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard case .byteBuffer(let buffer) = message.data else { return }
        // stdout and stderr both go to the terminal.
        session.deliver(buffer.readableBytesView)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case let status as SSHChannelRequestEvent.ExitStatus:
            session.recordExit(status.exitStatus)
        case is ChannelSuccessEvent:
            if !awaitingReplies.isEmpty { session.record("Server accepted the \(awaitingReplies.removeFirst()) request") }
        case is ChannelFailureEvent:
            if let what = awaitingReplies.first { session.record("Server refused the \(what) request") }
            session.fail(SSHSessionError.shellRejected)
        case ChannelEvent.inputClosed:
            context.close(promise: nil)
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        session.shellClosed()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        session.fail(error)
        context.close(promise: nil)
    }
}

private final class ConnectionErrorHandler: ChannelInboundHandler {
    typealias InboundIn = Any
    private let session: SSHShellSession
    init(session: SSHShellSession) { self.session = session }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        session.fail(error)
        context.close(promise: nil)
    }
}

// MARK: - Authentication delegates

// Only ever touched on the connection's event loop.
private final class UserAuthDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    private let username: String
    private let key: NIOSSHPrivateKey?
    private let passwordProvider: SSHShellSession.PasswordProvider?
    private let log: @Sendable (String) -> Void
    private var triedKey = false
    private var passwordAttempts = 0
    private var lastAttempt: String?

    init(username: String, key: NIOSSHPrivateKey?, passwordProvider: SSHShellSession.PasswordProvider?,
         log: @escaping @Sendable (String) -> Void) {
        self.username = username
        self.key = key
        self.passwordProvider = passwordProvider
        self.log = log
    }

    static func describe(_ methods: NIOSSHAvailableUserAuthenticationMethods) -> String {
        var names: [String] = []
        if methods.contains(.publicKey) { names.append("publickey") }
        if methods.contains(.password) { names.append("password") }
        if methods.contains(.hostBased) { names.append("hostbased") }
        return names.isEmpty ? "no method Tern supports (perhaps only keyboard-interactive)" : names.joined(separator: ", ")
    }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        // The first call comes before the server has listed anything, so only later calls
        // say what the server actually allows.
        if let lastAttempt {
            log("Server rejected the \(lastAttempt)")
            log("Server allows: \(Self.describe(availableMethods))")
        }
        if let key, !triedKey, availableMethods.contains(.publicKey) {
            triedKey = true
            let type = String(openSSHPublicKey: key.publicKey).split(separator: " ").first.map(String.init) ?? "key"
            lastAttempt = "\(type) key"
            log("Trying \(type) key for \(username)")
            nextChallengePromise.succeed(.init(username: username, serviceName: "ssh-connection",
                                               offer: .privateKey(.init(privateKey: key))))
            return
        }
        if let passwordProvider, availableMethods.contains(.password), passwordAttempts < 3 {
            passwordAttempts += 1
            let attempt = passwordAttempts
            lastAttempt = "password"
            log("Trying password for \(username) (attempt \(attempt))")
            let username = self.username
            Task {
                if let password = await passwordProvider(attempt) {
                    nextChallengePromise.succeed(.init(username: username, serviceName: "ssh-connection",
                                                       offer: .password(.init(password: password))))
                } else {
                    nextChallengePromise.fail(SSHSessionError.authenticationFailed)
                }
            }
            return
        }
        if key == nil && passwordProvider == nil { log("No key or password is set for this host") }
        log("No more authentication methods to try")
        nextChallengePromise.fail(SSHSessionError.authenticationFailed)
    }
}

private final class HostKeyDelegate: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let host: String
    private let port: Int
    private let verifier: SSHShellSession.HostKeyVerifier
    private let log: @Sendable (String) -> Void

    init(host: String, port: Int, verifier: @escaping SSHShellSession.HostKeyVerifier,
         log: @escaping @Sendable (String) -> Void) {
        self.host = host
        self.port = port
        self.verifier = verifier
        self.log = log
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let line = String(openSSHPublicKey: hostKey)
        let challenge = HostKeyChallenge(host: host, port: port, keyLine: line,
                                         fingerprint: SSHFingerprint.sha256(keyLine: line) ?? "unknown")
        let verifier = self.verifier
        let log = self.log
        let type = line.split(separator: " ").first.map(String.init) ?? "unknown"
        log("Server host key: \(type) \(challenge.fingerprint)")
        Task {
            if await verifier(challenge) {
                log("Host key trusted")
                validationCompletePromise.succeed(())
            } else {
                log("Host key not trusted")
                validationCompletePromise.fail(SSHSessionError.hostKeyRejected)
            }
        }
    }
}
