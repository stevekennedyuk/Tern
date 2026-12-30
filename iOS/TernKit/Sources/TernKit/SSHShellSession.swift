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
    case jumpHostKeyRejected(String)
    case jumpAuthenticationFailed(String)
    case jumpTunnelRejected(jump: String, target: String)
    case serverStoppedResponding(Int)
    case notConnected

    public var errorDescription: String? {
        switch self {
        case .hostKeyRejected: return "Host key not trusted."
        case .authenticationFailed: return "Authentication failed."
        case .shellRejected: return "The server refused to start a shell."
        case .unexpectedChannelType: return "Unexpected SSH channel type."
        case .jumpHostKeyRejected(let jump): return "The jump host \(jump)'s key wasn't trusted."
        case .jumpAuthenticationFailed(let jump): return "Authentication to the jump host \(jump) failed."
        case .jumpTunnelRejected(let jump, let target):
            return "The jump host \(jump) refused to connect on to \(target). Its SSH server may not allow forwarding (AllowTcpForwarding)."
        case .serverStoppedResponding(let seconds):
            return "The server stopped responding (no reply to keep-alives for \(seconds) seconds)."
        case .notConnected: return "Not connected."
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
    /// Connect through this host first (ProxyJump).
    public var jump: SSHJumpConfig?
    /// Time between keep-alive checks; nil turns them off. Three unanswered checks close the session.
    public var keepAliveInterval: TimeAmount?
    /// Local port forwards to open once connected.
    public var forwards: [PortForward]
    /// What the connection is for: an interactive shell, or only SFTP (no shell or terminal).
    public var purpose: SSHConnectionPurpose

    public init(host: String, port: Int = 22, username: String, privateKey: NIOSSHPrivateKey? = nil,
                term: String = "xterm-256color",
                environment: [String: String] = ["LANG": "en_GB.UTF-8", "COLORTERM": "truecolor", "TERM_PROGRAM": "Tern"],
                connectTimeout: TimeAmount = .seconds(15), jump: SSHJumpConfig? = nil,
                keepAliveInterval: TimeAmount? = nil, forwards: [PortForward] = [],
                purpose: SSHConnectionPurpose = .shell) {
        self.host = host
        self.port = port
        self.username = username
        self.privateKey = privateKey
        self.term = term
        self.environment = environment
        self.connectTimeout = connectTimeout
        self.jump = jump
        self.keepAliveInterval = keepAliveInterval
        self.forwards = forwards
        self.purpose = purpose
    }
}

public enum SSHConnectionPurpose: Sendable, Equatable {
    /// A login shell in a terminal, plus any port forwards.
    case shell
    /// Only an SFTP channel, for browsing files: no shell, no terminal and no forwards.
    case files
}

/// A private key ready to authenticate with (so the app needn't import NIOSSH).
public typealias SSHPrivateKey = NIOSSHPrivateKey

/// The jump host for a connection: Tern logs in here first, then asks it to open a TCP
/// connection on to the real server, and runs the real SSH connection inside that.
public struct SSHJumpConfig: Sendable {
    public var host: String
    public var port: Int
    public var username: String
    public var privateKey: NIOSSHPrivateKey?

    public init(host: String, port: Int = 22, username: String, privateKey: NIOSSHPrivateKey? = nil) {
        self.host = host
        self.port = port
        self.username = username
        self.privateKey = privateKey
    }
}

/// How one local port forward is doing.
public struct PortForwardStatus: Equatable, Sendable, Identifiable {
    public enum State: Equatable, Sendable {
        case starting
        case listening
        case failed(String)
    }
    public let forward: PortForward
    public var state: State
    /// Connections accepted so far.
    public var connections: Int
    public var id: UUID { forward.id }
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
    private let jumpPasswordProvider: PasswordProvider?

    /// Called on the main queue with batches of bytes from the remote PTY.
    public var onOutput: (([UInt8]) -> Void)?
    /// Called on the main queue whenever the connection state changes.
    public var onStateChange: ((SSHSessionState) -> Void)?
    /// Called on the main queue with each step of connecting, like `ssh -v`. Never contains
    /// passwords, passphrases or key material.
    public var onLog: ((String) -> Void)?
    /// Called on the main queue when a port forward starts, fails or accepts a connection.
    public var onForwardsChange: (([PortForwardStatus]) -> Void)?

    /// The state of each port forward this session opened.
    public var forwardStatuses: [PortForwardStatus] { lock.withLock { forwardStates } }

    /// Every log line so far, each prefixed with the seconds since `start()`.
    public var log: [String] { lock.withLock { logLines } }

    private let lock = NSLock()
    private var tcpChannel: Channel?
    /// The channel whose pipeline holds the real server's NIOSSHHandler: the TCP channel,
    /// or the tunnel through the jump host.
    private var sshChannel: Channel?
    private var shellChannel: Channel?
    private var filesClient: SFTPClient?
    private var listeners: [Channel] = []
    private var forwardStates: [PortForwardStatus] = []
    private var keepAliveTask: RepeatedTask?
    private var keepAlivesUnanswered = 0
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
    private var reachedServer = false

    public init(config: SSHConnectionConfig, hostKeyVerifier: @escaping HostKeyVerifier, passwordProvider: PasswordProvider?,
                jumpPasswordProvider: PasswordProvider? = nil) {
        self.config = config
        self.hostKeyVerifier = hostKeyVerifier
        self.passwordProvider = passwordProvider
        self.jumpPasswordProvider = jumpPasswordProvider
    }

    deinit { tcpChannel?.close(promise: nil) }

    // MARK: Public API

    public func start() {
        guard lock.withLock({ state == .idle }) else { return }
        lock.withLock { startTime = .now() }
        setState(.connecting)
        let logger: @Sendable (String) -> Void = { [weak self] in self?.record($0) }
        let target = UserAuthDelegate(username: config.username, key: config.privateKey,
                                      passwordProvider: passwordProvider, log: logger)
        let targetHostKey = HostKeyDelegate(host: config.host, port: config.port, verifier: hostKeyVerifier, log: logger)

        let firstHost: String, firstPort: Int
        let firstAuth: UserAuthDelegate, firstHostKey: HostKeyDelegate
        if let jump = config.jump {
            (firstHost, firstPort) = (jump.host, jump.port)
            record("Connecting to \(config.host) port \(config.port) as \(config.username), through the jump host \(jump.host)…")
            record("Connecting to the jump host \(jump.host) port \(jump.port) as \(jump.username)…")
            firstAuth = UserAuthDelegate(username: jump.username, key: jump.privateKey, passwordProvider: jumpPasswordProvider,
                                         log: { logger("Jump host: \($0)") },
                                         failure: SSHSessionError.jumpAuthenticationFailed(jump.host))
            firstHostKey = HostKeyDelegate(host: jump.host, port: jump.port, verifier: hostKeyVerifier,
                                           log: { logger("Jump host: \($0)") },
                                           failure: SSHSessionError.jumpHostKeyRejected(jump.host))
        } else {
            (firstHost, firstPort) = (config.host, config.port)
            record("Connecting to \(config.host) port \(config.port) as \(config.username)…")
            (firstAuth, firstHostKey) = (target, targetHostKey)
        }
        let jumpLabel = config.jump == nil ? "" : "Jump host: "

        connectTCP(host: firstHost, port: firstPort) { channel in
            channel.eventLoop.makeCompletedFuture {
                // Like the other handlers, this holds the session until the channel closes.
                try channel.pipeline.syncOperations.addHandler(GreetingProbeHandler { event in
                    self.greeting(event, prefix: jumpLabel)
                })
                let ssh = NIOSSHHandler(
                    role: .client(.init(userAuthDelegate: firstAuth, serverAuthDelegate: firstHostKey)),
                    allocator: channel.allocator,
                    inboundChildChannelInitializer: nil)
                try channel.pipeline.syncOperations.addHandler(ssh)
                try channel.pipeline.syncOperations.addHandler(ConnectionErrorHandler(session: self))
            }
        }
        .flatMap { channel -> EventLoopFuture<Channel> in
            self.lock.withLock { self.tcpChannel = channel; self.reachedServer = true }
            let address = channel.remoteAddress?.ipAddress.map { " (\($0))" } ?? ""
            self.record("Connected to \(firstHost)\(address) in \(self.elapsedMilliseconds()) ms")
            channel.closeFuture.whenComplete { _ in self.transportClosed() }
            guard self.config.jump != nil else { return channel.eventLoop.makeSucceededFuture(channel) }
            return self.openTunnel(through: channel, auth: target, hostKey: targetHostKey)
        }
        .flatMap { sshChannel -> EventLoopFuture<Void> in
            self.lock.withLock { self.sshChannel = sshChannel }
            switch self.config.purpose {
            case .shell:
                return self.openShell(on: sshChannel).map { shell in
                    self.lock.withLock { self.shellChannel = shell }
                }
            case .files:
                self.record("Opening SFTP channel (no shell)")
                return SFTPClient.openFuture(over: sshChannel).map { client in
                    self.lock.withLock { self.filesClient = client }
                    self.record("SFTP ready")
                    // Closing the file browser closes the connection.
                    client.closeFuture.whenComplete { _ in self.close() }
                }
            }
        }
        .whenComplete { result in
            switch result {
            case .success:
                self.lock.withLock { self.everConnected = true }
                self.setState(.connected)
                if let sshChannel = self.lock.withLock({ self.sshChannel }) {
                    self.startKeepAlives(on: sshChannel)
                    if self.config.purpose == .shell { self.startForwards(on: sshChannel) }
                }
            case .failure(let error):
                self.fail(error)
            }
        }
    }

    private func openShell(on sshChannel: Channel) -> EventLoopFuture<Channel> {
        let promise = sshChannel.eventLoop.makePromise(of: Channel.self)
        do {
            let ssh = try sshChannel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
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

    /// The SFTP session of a `.files` connection, once connected.
    public var fileClient: SFTPClient? { lock.withLock { filesClient } }

    /// Asks the jump host for a direct-tcpip channel to the real server and starts the real
    /// SSH connection inside it. Resolves to that channel.
    private func openTunnel(through jumpChannel: Channel, auth: UserAuthDelegate, hostKey: HostKeyDelegate) -> EventLoopFuture<Channel> {
        let promise = jumpChannel.eventLoop.makePromise(of: Channel.self)
        let target = "\(config.host):\(config.port)"
        let jumpHost = config.jump?.host ?? ""
        do {
            let jumpSSH = try jumpChannel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
            let origin = try SocketAddress(ipAddress: "127.0.0.1", port: 0)
            jumpSSH.createChannel(promise, channelType: .directTCPIP(.init(targetHost: config.host, targetPort: config.port,
                                                                         originatorAddress: origin))) { child, _ in
                child.eventLoop.makeCompletedFuture {
                    let sync = child.pipeline.syncOperations
                    try sync.addHandler(SSHChannelDataUnwrapper())
                    try sync.addHandler(GreetingProbeHandler { event in self.greeting(event, prefix: "") })
                    try sync.addHandler(NIOSSHHandler(role: .client(.init(userAuthDelegate: auth, serverAuthDelegate: hostKey)),
                                                      allocator: child.allocator, inboundChildChannelInitializer: nil))
                    try sync.addHandler(ConnectionErrorHandler(session: self))
                }
            }
        } catch {
            promise.fail(error)
        }
        return promise.futureResult
            .map { child in
                self.record("Jump host opened a tunnel to \(target)")
                // The tunnel closing means the real connection has gone.
                child.closeFuture.whenComplete { _ in jumpChannel.close(promise: nil) }
                return child
            }
            .flatMapErrorThrowing { error in
                if let error = error as? NIOSSHError, error.type == .channelSetupRejected {
                    throw SSHSessionError.jumpTunnelRejected(jump: jumpHost, target: target)
                }
                throw error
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
        stopExtras()
        lock.withLock { tcpChannel }?.close(promise: nil)
    }

    /// Opens an SFTP session over this connection. The session must be connected.
    public func openSFTP() async throws -> SFTPClient {
        if let filesClient = fileClient { return filesClient }
        guard let sshChannel = lock.withLock({ state == .connected ? self.sshChannel : nil }) else {
            throw SSHSessionError.notConnected
        }
        record("Opening SFTP channel")
        do {
            let client = try await SFTPClient.open(over: sshChannel)
            record("SFTP ready")
            return client
        } catch {
            record("SFTP failed: \(error.localizedDescription)")
            throw error
        }
    }

    // MARK: Keep-alives

    /// Every interval, asks the server something it must answer. Any answer, even a refusal,
    /// proves the connection is alive. Three in a row without an answer close the session.
    ///
    /// SwiftNIO SSH only exposes TCP-forwarding global requests, so the probe cancels a
    /// forwarding that was never set up; servers always reply to that (with a failure).
    private func startKeepAlives(on sshChannel: Channel) {
        guard let interval = config.keepAliveInterval, interval.nanoseconds > 0 else { return }
        let seconds = Int(interval.nanoseconds / 1_000_000_000)
        record("Keep-alive check every \(seconds) s")
        let task = sshChannel.eventLoop.scheduleRepeatedTask(initialDelay: interval, delay: interval) { [weak self] _ in
            self?.sendKeepAlive(on: sshChannel, seconds: seconds)
        }
        lock.withLock { keepAliveTask = task }
    }

    private func sendKeepAlive(on sshChannel: Channel, seconds: Int) {
        let unanswered: Int = lock.withLock { keepAlivesUnanswered }
        if unanswered >= 3 {
            record("No reply to 3 keep-alive checks")
            fail(SSHSessionError.serverStoppedResponding(seconds * 3))
            return
        }
        guard let ssh = try? sshChannel.pipeline.syncOperations.handler(type: NIOSSHHandler.self) else { return }
        lock.withLock { keepAlivesUnanswered += 1 }
        let reply = sshChannel.eventLoop.makePromise(of: GlobalRequest.TCPForwardingResponse?.self)
        reply.futureResult.whenComplete { [weak self] _ in
            self?.lock.withLock { self?.keepAlivesUnanswered = 0 }
        }
        ssh.sendTCPForwardingRequest(.cancel(host: "keepalive.tern.invalid", port: 0), promise: reply)
    }

    // MARK: Port forwarding

    private func startForwards(on sshChannel: Channel) {
        let forwards = config.forwards.usable
        guard !forwards.isEmpty else { return }
        lock.withLock { forwardStates = forwards.map { PortForwardStatus(forward: $0, state: .starting, connections: 0) } }
        publishForwards()
        for forward in forwards {
            listen(forward, through: sshChannel).whenComplete { result in
                switch result {
                case .success(let listener):
                    let closing: Bool = self.lock.withLock {
                        if case .closed = self.state { return true }
                        self.listeners.append(listener)
                        return false
                    }
                    if closing { listener.close(promise: nil); return }
                    self.updateForward(forward.id) { $0.state = .listening }
                    self.record("Forwarding \(forward.summary) through the server")
                case .failure(let error):
                    let message = Self.listenProblem(error, port: forward.localPort)
                    self.updateForward(forward.id) { $0.state = .failed(message) }
                    self.record("Couldn't forward \(forward.summary): \(message)")
                }
            }
        }
    }

    static func listenProblem(_ error: Error, port: Int) -> String {
        if let error = error as? IOError, error.errnoCode == EADDRINUSE { return "local port \(port) is already in use" }
        let text = String(describing: error)
        if text.contains("EADDRINUSE") || text.contains("Address already in use") { return "local port \(port) is already in use" }
        return (error as? LocalizedError)?.errorDescription ?? text
    }

    private func listen(_ forward: PortForward, through sshChannel: Channel) -> EventLoopFuture<Channel> {
        let initializer: @Sendable (Channel) -> EventLoopFuture<Void> = { local in
            self.bridge(local, to: forward, through: sshChannel)
        }
        #if canImport(Network)
        return NIOTSListenerBootstrap(group: SharedEventLoop.group, childGroup: SharedEventLoop.group)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer(initializer)
            .bind(host: "127.0.0.1", port: forward.localPort)
        #else
        return ServerBootstrap(group: SharedEventLoop.group)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer(initializer)
            .bind(host: "127.0.0.1", port: forward.localPort)
        #endif
    }

    /// Connects one accepted local connection to a direct-tcpip channel on the server.
    private func bridge(_ local: Channel, to forward: PortForward, through sshChannel: Channel) -> EventLoopFuture<Void> {
        updateForward(forward.id) { $0.connections += 1 }
        // The glue needs both channels on one event loop; the shared group has just one.
        guard local.eventLoop === sshChannel.eventLoop,
              let ssh = try? sshChannel.pipeline.syncOperations.handler(type: NIOSSHHandler.self) else {
            return local.eventLoop.makeFailedFuture(SSHSessionError.notConnected)
        }
        let (localGlue, sshGlue) = GlueHandler.matchedPair()
        let origin = local.remoteAddress ?? (try? SocketAddress(ipAddress: "127.0.0.1", port: 0))
        let promise = local.eventLoop.makePromise(of: Channel.self)
        guard let origin else { return local.eventLoop.makeFailedFuture(SSHSessionError.notConnected) }
        ssh.createChannel(promise, channelType: .directTCPIP(.init(targetHost: forward.remoteHost, targetPort: forward.remotePort,
                                                                 originatorAddress: origin))) { child, _ in
            child.eventLoop.makeCompletedFuture {
                try child.syncOptions?.setOption(ChannelOptions.allowRemoteHalfClosure, value: true)
                try child.pipeline.syncOperations.addHandler(SSHChannelDataUnwrapper())
                try child.pipeline.syncOperations.addHandler(sshGlue)
            }
        }
        return promise.futureResult
            .flatMapThrowing { _ in try local.pipeline.syncOperations.addHandler(localGlue) }
            .flatMapErrorThrowing { error in
                self.record("Forward \(forward.summary): the server refused the connection")
                throw error
            }
    }

    private func updateForward(_ id: UUID, _ change: (inout PortForwardStatus) -> Void) {
        lock.withLock {
            if let i = forwardStates.firstIndex(where: { $0.id == id }) { change(&forwardStates[i]) }
        }
        publishForwards()
    }

    private func publishForwards() {
        let states = lock.withLock { forwardStates }
        DispatchQueue.main.async { [self] in onForwardsChange?(states) }
    }

    private func stopExtras() {
        let (listeners, task): ([Channel], RepeatedTask?) = lock.withLock {
            defer { self.listeners.removeAll(); keepAliveTask = nil }
            return (self.listeners, keepAliveTask)
        }
        task?.cancel()
        listeners.forEach { $0.close(promise: nil) }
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
        let (offer, connected, reached) = lock.withLock { (serverOffer, everConnected, reachedServer) }
        let message = SSHErrorExplainer.message(for: error, host: config.jump?.host ?? config.host,
                                                port: config.jump?.port ?? config.port,
                                                offer: offer, connected: connected, reachedServer: reached)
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

    private func greeting(_ event: SSHGreetingParser.Event, prefix: String) {
        switch event {
        case .preamble(let line):
            record("\(prefix)Server says: \(line)")
        case .version(let version):
            record("\(prefix)Server version: \(version)")
        case .offer(let offer):
            lock.withLock { serverOffer = offer }
            record("\(prefix)Server key exchange: \(offer.keyExchange.joined(separator: ", "))")
            record("\(prefix)Server host key types: \(offer.hostKeys.joined(separator: ", "))")
            record("\(prefix)Server ciphers: \(offer.ciphersServerToClient.joined(separator: ", "))")
            if let mismatch = SSHSupportedAlgorithms.mismatch(in: offer) {
                record("\(prefix)Problem: \(mismatch)")
            } else if let agreed = SSHSupportedAlgorithms.agreed(with: offer) {
                record("\(prefix)Agreed: \(agreed.keyExchange), \(agreed.hostKey) host key, \(agreed.cipher)")
            }
        }
    }

    func shellClosed() {
        lock.withLock { shellChannel = nil }
        close()
    }

    private func transportClosed() {
        stopExtras()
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

    private func connectTCP(host: String, port: Int,
                            _ initializer: @escaping @Sendable (Channel) -> EventLoopFuture<Void>) -> EventLoopFuture<Channel> {
        #if canImport(Network)
        return NIOTSConnectionBootstrap(group: SharedEventLoop.group)
            .connectTimeout(config.connectTimeout)
            // Fail at once on "connection refused" and similar, instead of Network.framework
            // waiting (and retrying) until the timeout.
            .channelOption(NIOTSChannelOptions.waitForActivity, value: false)
            .channelOption(ChannelOptions.socketOption(.so_keepalive), value: 1)
            .channelOption(ChannelOptions.tcpOption(.tcp_nodelay), value: 1)
            .channelInitializer(initializer)
            .connect(host: host, port: port)
        #else
        return ClientBootstrap(group: SharedEventLoop.group)
            .connectTimeout(config.connectTimeout)
            .channelOption(ChannelOptions.socketOption(.so_keepalive), value: 1)
            .channelOption(ChannelOptions.tcpOption(.tcp_nodelay), value: 1)
            .channelInitializer(initializer)
            .connect(host: host, port: port)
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
    private let failure: Error

    init(username: String, key: NIOSSHPrivateKey?, passwordProvider: SSHShellSession.PasswordProvider?,
         log: @escaping @Sendable (String) -> Void, failure: Error = SSHSessionError.authenticationFailed) {
        self.username = username
        self.key = key
        self.passwordProvider = passwordProvider
        self.log = log
        self.failure = failure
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
            let failure = self.failure
            Task {
                if let password = await passwordProvider(attempt) {
                    nextChallengePromise.succeed(.init(username: username, serviceName: "ssh-connection",
                                                       offer: .password(.init(password: password))))
                } else {
                    nextChallengePromise.fail(failure)
                }
            }
            return
        }
        if key == nil && passwordProvider == nil { log("No key or password is set for this host") }
        log("No more authentication methods to try")
        nextChallengePromise.fail(failure)
    }
}

private final class HostKeyDelegate: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let host: String
    private let port: Int
    private let verifier: SSHShellSession.HostKeyVerifier
    private let log: @Sendable (String) -> Void
    private let failure: Error

    init(host: String, port: Int, verifier: @escaping SSHShellSession.HostKeyVerifier,
         log: @escaping @Sendable (String) -> Void, failure: Error = SSHSessionError.hostKeyRejected) {
        self.host = host
        self.port = port
        self.verifier = verifier
        self.log = log
        self.failure = failure
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let line = String(openSSHPublicKey: hostKey)
        let challenge = HostKeyChallenge(host: host, port: port, keyLine: line,
                                         fingerprint: SSHFingerprint.sha256(keyLine: line) ?? "unknown")
        let verifier = self.verifier
        let log = self.log
        let failure = self.failure
        let type = line.split(separator: " ").first.map(String.init) ?? "unknown"
        log("Server host key: \(type) \(challenge.fingerprint)")
        Task {
            if await verifier(challenge) {
                log("Host key trusted")
                validationCompletePromise.succeed(())
            } else {
                log("Host key not trusted")
                validationCompletePromise.fail(failure)
            }
        }
    }
}
