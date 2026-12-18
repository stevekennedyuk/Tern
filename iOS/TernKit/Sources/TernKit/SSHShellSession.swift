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

    private let lock = NSLock()
    private var tcpChannel: Channel?
    private var shellChannel: Channel?
    private var size = (cols: 80, rows: 24)
    private var pendingOutput: [UInt8] = []
    private var flushScheduled = false
    private var state: SSHSessionState = .idle
    private var failure: String?
    private var exitStatus: Int?

    public init(config: SSHConnectionConfig, hostKeyVerifier: @escaping HostKeyVerifier, passwordProvider: PasswordProvider?) {
        self.config = config
        self.hostKeyVerifier = hostKeyVerifier
        self.passwordProvider = passwordProvider
    }

    deinit { tcpChannel?.close(promise: nil) }

    // MARK: Public API

    public func start() {
        guard lock.withLock({ state == .idle }) else { return }
        setState(.connecting)

        let userAuth = UserAuthDelegate(username: config.username, key: config.privateKey, passwordProvider: passwordProvider)
        let hostAuth = HostKeyDelegate(host: config.host, port: config.port, verifier: hostKeyVerifier)

        connectTCP { channel in
            channel.eventLoop.makeCompletedFuture {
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
                self.lock.withLock { self.shellChannel = shell }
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

    func recordExit(_ status: Int) { lock.withLock { exitStatus = status } }

    func fail(_ error: Error) {
        let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        lock.withLock { if failure == nil { failure = message } }
        close()
        transportClosed()
    }

    func shellClosed() {
        lock.withLock { shellChannel = nil }
        close()
    }

    private func transportClosed() {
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

    func channelActive(context: ChannelHandlerContext) {
        let config = session.config
        for (name, value) in config.environment.sorted(by: { $0.key < $1.key }) {
            // Servers only honour variables listed in AcceptEnv; refusals are harmless.
            context.triggerUserOutboundEvent(
                SSHChannelRequestEvent.EnvironmentRequest(wantReply: false, name: name, value: value), promise: nil)
        }
        let size = session.currentSize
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
        case is ChannelFailureEvent:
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
    private var triedKey = false
    private var passwordAttempts = 0

    init(username: String, key: NIOSSHPrivateKey?, passwordProvider: SSHShellSession.PasswordProvider?) {
        self.username = username
        self.key = key
        self.passwordProvider = passwordProvider
    }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        if let key, !triedKey, availableMethods.contains(.publicKey) {
            triedKey = true
            nextChallengePromise.succeed(.init(username: username, serviceName: "ssh-connection",
                                               offer: .privateKey(.init(privateKey: key))))
            return
        }
        if let passwordProvider, availableMethods.contains(.password), passwordAttempts < 3 {
            passwordAttempts += 1
            let attempt = passwordAttempts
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
        nextChallengePromise.fail(SSHSessionError.authenticationFailed)
    }
}

private final class HostKeyDelegate: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let host: String
    private let port: Int
    private let verifier: SSHShellSession.HostKeyVerifier

    init(host: String, port: Int, verifier: @escaping SSHShellSession.HostKeyVerifier) {
        self.host = host
        self.port = port
        self.verifier = verifier
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let line = String(openSSHPublicKey: hostKey)
        let challenge = HostKeyChallenge(host: host, port: port, keyLine: line,
                                         fingerprint: SSHFingerprint.sha256(keyLine: line) ?? "unknown")
        let verifier = self.verifier
        Task {
            if await verifier(challenge) {
                validationCompletePromise.succeed(())
            } else {
                validationCompletePromise.fail(SSHSessionError.hostKeyRejected)
            }
        }
    }
}
