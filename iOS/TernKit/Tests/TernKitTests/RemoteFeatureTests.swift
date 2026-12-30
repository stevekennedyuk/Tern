import Foundation
import NIOCore
import NIOPosix
import NIOSSH
import XCTest
@testable import TernKit

final class RemoteFeatureTests: XCTestCase {
    // MARK: Settings and validation

    func testPortForwardValidation() {
        let web = PortForward(localPort: 8080, remotePort: 80)
        XCTAssertNil(web.problem(among: [web]))
        XCTAssertEqual(web.summary, "localhost:8080 → localhost:80")

        XCTAssertNotNil(PortForward(localPort: 80, remotePort: 80).problem(among: []), "privileged local port")
        XCTAssertNotNil(PortForward(localPort: 70_000, remotePort: 80).problem(among: []))
        XCTAssertNotNil(PortForward(localPort: 8080, remotePort: 0).problem(among: []))
        XCTAssertNotNil(PortForward(localPort: 8080, remoteHost: " ", remotePort: 80).problem(among: []))
        XCTAssertNotNil(PortForward(localPort: 8080, remoteHost: "-oProxyCommand=x", remotePort: 80).problem(among: []))
        XCTAssertNotNil(PortForward(localPort: 8080, remoteHost: "db host", remotePort: 80).problem(among: []))
        XCTAssertNil(PortForward(localPort: 8080, remoteHost: "[::1]", remotePort: 80).problem(among: []))
        XCTAssertNil(PortForward(localPort: 15432, remoteHost: "db-1.internal", remotePort: 5432).problem(among: []))

        let clash = PortForward(localPort: 8080, remotePort: 3000)
        XCTAssertEqual(clash.problem(among: [web, clash]), "Another forward already uses local port 8080.")
        var off = clash; off.isEnabled = false
        XCTAssertNil(off.problem(among: [web, off]), "a disabled forward doesn't clash")
        XCTAssertEqual([web, clash, off].usable, [web], "the clashing one isn't opened")

        XCTAssertEqual(PortForward.suggestedLocalPort(for: 80), 8080)
        XCTAssertEqual(PortForward.suggestedLocalPort(for: 443), 8443)
        XCTAssertEqual(PortForward.suggestedLocalPort(for: 22), 10_022)
        XCTAssertEqual(PortForward.suggestedLocalPort(for: 5432), 5432)
    }

    func testNewHostSettingsAreOptionalAndRoundTrip() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"","hostname":"h","port":22,"username":"u","authMethod":"key"}"#
        var host = try JSONDecoder().decode(HostProfile.self, from: Data(old.utf8))
        XCTAssertEqual(host.effectiveKeepAliveSeconds, 30)
        XCTAssertNil(host.jumpHostID)
        XCTAssertEqual(host.portForwards, [])

        host.keepAliveSeconds = 0
        host.jumpHostID = UUID()
        host.forwards = [PortForward(localPort: 8080, remotePort: 80)]
        let back = try JSONDecoder().decode(HostProfile.self, from: JSONEncoder().encode(host))
        XCTAssertEqual(back, host)
        XCTAssertEqual(back.effectiveKeepAliveSeconds, 0)
        host.keepAliveSeconds = 7
        XCTAssertEqual(host.effectiveKeepAliveSeconds, 30, "values the editor doesn't offer fall back to the default")
    }

    func testParsesSFTPNameReply() throws {
        var packet = ByteBufferAllocator().buffer(capacity: 128)
        packet.writeInteger(SFTPPacket.name)
        packet.writeInteger(UInt32(7))
        packet.writeInteger(UInt32(2))
        for (name, perms, size) in [("notes.txt", UInt32(0o100644), UInt64(42)), ("src", UInt32(0o040755), UInt64(4096))] {
            packet.writeSFTPString(name)
            packet.writeSFTPString("-rw-r--r-- 1 u u \(size) Jan 1 \(name)")
            packet.writeInteger(SFTPPacket.attrSize | SFTPPacket.attrUIDGID | SFTPPacket.attrPermissions | SFTPPacket.attrTimes)
            packet.writeInteger(size)
            packet.writeInteger(UInt64(0))
            packet.writeInteger(perms)
            packet.writeInteger(UInt32(1_700_000_000))
            packet.writeInteger(UInt32(1_700_000_100))
        }
        let (id, response) = try parseSFTPReply(&packet)
        XCTAssertEqual(id, 7)
        guard case .name(let names) = response else { return XCTFail("not a name reply") }
        XCTAssertEqual(names.map(\.name), ["notes.txt", "src"])
        XCTAssertEqual(names[0].attributes.size, 42)
        XCTAssertEqual(names[0].attributes.kind, .file)
        XCTAssertEqual(names[1].attributes.kind, .directory)
        XCTAssertEqual(names[1].attributes.modified, Date(timeIntervalSince1970: 1_700_000_100))

        let entries = SFTPEntry.sorted(names.map { SFTPEntry(name: $0.name, path: "/home/u/" + $0.name, attributes: $0.attributes) })
        XCTAssertEqual(entries.map(\.name), ["src", "notes.txt"], "folders first")
        XCTAssertEqual(SFTPClient.join("/", "etc"), "/etc")
        XCTAssertEqual(SFTPClient.join("/home/u", "src"), "/home/u/src")
        XCTAssertEqual(SFTPClient.parent(of: "/home/u/src"), "/home/u")
        XCTAssertEqual(SFTPClient.parent(of: "/home"), "/")
        XCTAssertEqual(SFTPClient.parent(of: "/"), "/")
    }

    // MARK: Against real OpenSSH servers (TERN_LIVE_SSHD=1)

    private func live() throws {
        guard ProcessInfo.processInfo.environment["TERN_LIVE_SSHD"] == "1" else { throw XCTSkip("set TERN_LIVE_SSHD=1") }
    }

    private func connect(_ config: SSHConnectionConfig, timeout: TimeInterval = 15) throws -> SSHShellSession {
        let session = SSHShellSession(config: config, hostKeyVerifier: { _ in true }, passwordProvider: nil)
        let connected = expectation(description: "connected")
        session.onStateChange = { state in
            if state == .connected { connected.fulfill() }
            if case .closed(let reason) = state { XCTFail("closed: \(reason ?? "-")\n\(session.log.joined(separator: "\n"))") }
        }
        session.start()
        wait(for: [connected], timeout: timeout)
        session.onStateChange = nil
        return session
    }

    /// Waits until the shell answers `echo` with the expected text, proving the session works end to end.
    private func assertShellWorks(_ session: SSHShellSession, file: StaticString = #filePath, line: UInt = #line) {
        let output = OutputRecorder()
        let answered = expectation(description: "shell answered")
        session.onOutput = { bytes in if output.add(bytes).contains("tern-\(6 * 7)-ok") { answered.fulfill() } }
        session.send("echo tern-$((6*7))-ok\n")
        wait(for: [answered], timeout: 10)
        session.onOutput = nil
    }

    func testSFTPRoundTrip() async throws {
        try live()
        let server = try LocalSSHD(hostKeyType: "ed25519", extraConfig: "Subsystem sftp internal-sftp")
        defer { server.stop() }
        let key = try SSHKeyPair.generate(.ed25519)
        try server.authorize(key.authorizedKeysLine())
        let session = try connect(SSHConnectionConfig(host: "127.0.0.1", port: server.port, username: NSUserName(),
                                                      privateKey: try key.nioPrivateKey()))
        defer { session.close() }

        let sftp = try await session.openSFTP()
        defer { sftp.close() }
        let home = try await sftp.realPath(".")
        XCTAssertTrue(home.hasPrefix("/"))
        let dir = SFTPClient.join(home, "tern-sftp-test-\(UUID().uuidString.prefix(8))")
        try await sftp.makeDirectory(dir)

        // 300 KB of random bytes: more than the 16 × 32 KiB pipeline window.
        let original = Data((0..<300_000).map { _ in UInt8.random(in: 0...255) })
        let local = FileManager.default.temporaryDirectory.appendingPathComponent("tern-up-\(UUID().uuidString)")
        try original.write(to: local)
        defer { try? FileManager.default.removeItem(at: local) }
        let progressSeen = ProgressRecorder()
        try await sftp.upload(from: local, to: SFTPClient.join(dir, "blob.bin")) { done, total in progressSeen.add(done, total) }
        XCTAssertEqual(progressSeen.last?.done, 300_000)
        XCTAssertEqual(progressSeen.last?.total, 300_000)

        let listing = try await sftp.list(dir)
        XCTAssertEqual(listing.map(\.name), ["blob.bin"])
        XCTAssertEqual(listing.first?.size, 300_000)
        XCTAssertEqual(listing.first?.kind, .file)

        let back = FileManager.default.temporaryDirectory.appendingPathComponent("tern-down-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: back) }
        try await sftp.download(SFTPClient.join(dir, "blob.bin"), to: back)
        XCTAssertEqual(try Data(contentsOf: back), original)

        try await sftp.rename(SFTPClient.join(dir, "blob.bin"), to: SFTPClient.join(dir, "renamed.bin"))
        let renamed = try await sftp.list(dir)
        XCTAssertEqual(renamed.map(\.name), ["renamed.bin"])
        do {
            _ = try await sftp.stat(SFTPClient.join(dir, "blob.bin"))
            XCTFail("old name still exists")
        } catch let error as SFTPError {
            XCTAssertEqual(error.errorDescription, "No such file or folder.")
        }
        try await sftp.removeFile(SFTPClient.join(dir, "renamed.bin"))
        try await sftp.removeDirectory(dir)
        let parentListing = try await sftp.list(home)
        XCTAssertFalse(parentListing.contains { $0.path == dir })
    }

    /// The same jump, against two sshd processes started outside the test (see the
    /// TERN_EXT_* variables), to rule out the test harness.
    func testJumpHostExternalServers() throws {
        let env = ProcessInfo.processInfo.environment
        guard let jumpPort = env["TERN_EXT_JUMP_PORT"].flatMap(Int.init), let targetPort = env["TERN_EXT_TARGET_PORT"].flatMap(Int.init),
              let keyPath = env["TERN_EXT_KEY"] else { throw XCTSkip("set TERN_EXT_JUMP_PORT, TERN_EXT_TARGET_PORT, TERN_EXT_KEY") }
        let key = try OpenSSHKeyFormat.parse(String(contentsOfFile: keyPath, encoding: .utf8)).nioPrivateKey()
        let config = SSHConnectionConfig(host: "127.0.0.1", port: targetPort, username: NSUserName(), privateKey: key,
                                         jump: SSHJumpConfig(host: "127.0.0.1", port: jumpPort, username: NSUserName(), privateKey: key))
        let session = SSHShellSession(config: config, hostKeyVerifier: { _ in true }, passwordProvider: nil)
        let connected = expectation(description: "connected")
        session.onStateChange = { if $0 == .connected { connected.fulfill() } }
        session.start()
        wait(for: [connected], timeout: 10)
        assertShellWorks(session)
        session.close()
    }

    func testFilesOnlyConnectionOpensNoShell() async throws {
        try live()
        let server = try LocalSSHD(hostKeyType: "ed25519", extraConfig: "Subsystem sftp internal-sftp")
        defer { server.stop() }
        let key = try SSHKeyPair.generate(.ed25519)
        try server.authorize(key.authorizedKeysLine())
        let session = try connect(SSHConnectionConfig(host: "127.0.0.1", port: server.port, username: NSUserName(),
                                                      privateKey: try key.nioPrivateKey(),
                                                      forwards: [PortForward(localPort: 47_123, remotePort: 80)],
                                                      purpose: .files))
        let sftp = try XCTUnwrap(session.fileClient)
        let reused = try await session.openSFTP()
        XCTAssertTrue(reused === sftp, "openSFTP returns the connection's own SFTP session")
        let home = try await sftp.realPath(".")
        _ = try await sftp.list(home)
        let log = session.log.joined(separator: "\n")
        XCTAssertTrue(log.contains("Opening SFTP channel (no shell)"))
        XCTAssertFalse(log.contains("Requesting terminal"), "no PTY or shell for a files-only connection")
        XCTAssertTrue(session.forwardStatuses.isEmpty, "forwards only open with a shell session")

        // Closing the SFTP session closes the connection.
        let closed = expectation(description: "closed")
        session.onStateChange = { if case .closed = $0 { closed.fulfill() } }
        sftp.close()
        await fulfillment(of: [closed], timeout: 10)
    }

    func testJumpHost() throws {
        try live()
        let jump = try LocalSSHD(hostKeyType: "ecdsa")
        defer { jump.stop() }
        let target = try LocalSSHD(hostKeyType: "ed25519")
        defer { target.stop() }
        let key = try SSHKeyPair.generate(.ed25519)
        try jump.authorize(key.authorizedKeysLine())
        try target.authorize(key.authorizedKeysLine())

        let challenges = ChallengeRecorder()
        let config = SSHConnectionConfig(host: "127.0.0.1", port: target.port, username: NSUserName(),
                                         privateKey: try key.nioPrivateKey(),
                                         jump: SSHJumpConfig(host: "127.0.0.1", port: jump.port, username: NSUserName(),
                                                             privateKey: try key.nioPrivateKey()))
        let session = SSHShellSession(config: config, hostKeyVerifier: { challenge in
            challenges.add("\(challenge.port) \(challenge.keyLine.split(separator: " ")[0])")
            return true
        }, passwordProvider: nil)
        let connected = expectation(description: "connected")
        session.onStateChange = { if $0 == .connected { connected.fulfill() } }
        session.start()
        wait(for: [connected], timeout: 15)
        assertShellWorks(session)
        session.close()

        XCTAssertEqual(challenges.all, ["\(jump.port) ecdsa-sha2-nistp256", "\(target.port) ssh-ed25519"],
                       "both hops' host keys are checked, jump host first")
        let log = session.log.joined(separator: "\n")
        for expected in ["through the jump host 127.0.0.1", "Jump host: Server version: SSH-2.0-OpenSSH",
                         "Jump host: Trying ssh-ed25519 key", "Jump host opened a tunnel to 127.0.0.1:\(target.port)",
                         "Logged in; session channel open"] {
            XCTAssertTrue(log.contains(expected), "missing \"\(expected)\" in:\n\(log)")
        }
    }

    func testJumpHostThatRefusesForwarding() throws {
        try live()
        let jump = try LocalSSHD(hostKeyType: "ed25519", extraConfig: "AllowTcpForwarding no")
        defer { jump.stop() }
        let key = try SSHKeyPair.generate(.ed25519)
        try jump.authorize(key.authorizedKeysLine())
        let session = SSHShellSession(
            config: SSHConnectionConfig(host: "127.0.0.1", port: 22, username: "x",
                                        jump: SSHJumpConfig(host: "127.0.0.1", port: jump.port, username: NSUserName(),
                                                            privateKey: try key.nioPrivateKey())),
            hostKeyVerifier: { _ in true }, passwordProvider: nil)
        let closed = expectation(description: "closed")
        var reason: String?
        session.onStateChange = { if case .closed(let r) = $0 { reason = r; closed.fulfill() } }
        session.start()
        wait(for: [closed], timeout: 20)
        XCTAssertEqual(reason, SSHSessionError.jumpTunnelRejected(jump: "127.0.0.1", target: "127.0.0.1:22").errorDescription)
    }

    func testLocalPortForward() throws {
        try live()
        let server = try LocalSSHD(hostKeyType: "ed25519")
        defer { server.stop() }
        let key = try SSHKeyPair.generate(.ed25519)
        try server.authorize(key.authorizedKeysLine())
        let echo = try EchoServer()
        defer { echo.stop() }

        let localPort = Int.random(in: 41_000...49_000)
        let forward = PortForward(localPort: localPort, remoteHost: "127.0.0.1", remotePort: echo.port)
        let session = SSHShellSession(
            config: SSHConnectionConfig(host: "127.0.0.1", port: server.port, username: NSUserName(),
                                        privateKey: try key.nioPrivateKey(), forwards: [forward]),
            hostKeyVerifier: { _ in true }, passwordProvider: nil)
        let listening = expectation(description: "listening")
        var saidListening = false
        session.onForwardsChange = { states in
            if states.first?.state == .listening, !saidListening { saidListening = true; listening.fulfill() }
        }
        session.start()
        wait(for: [listening], timeout: 15)
        defer { session.close() }

        // Two connections, one after the other, each echoing what it sent.
        for message in ["hello through the tunnel", String(repeating: "x", count: 200_000)] {
            XCTAssertEqual(try EchoServer.roundTrip(port: localPort, message: message), message)
        }
        XCTAssertEqual(session.forwardStatuses.first?.connections, 2)
        XCTAssertTrue(session.log.contains { $0.contains("Forwarding localhost:\(localPort) → 127.0.0.1:\(echo.port)") })

        // A second session forwarding the same port reports that it's taken.
        let clash = SSHShellSession(
            config: SSHConnectionConfig(host: "127.0.0.1", port: server.port, username: NSUserName(),
                                        privateKey: try key.nioPrivateKey(), forwards: [forward]),
            hostKeyVerifier: { _ in true }, passwordProvider: nil)
        let failed = expectation(description: "failed")
        var saidFailed = false
        clash.onForwardsChange = { states in
            if case .failed = states.first?.state, !saidFailed { saidFailed = true; failed.fulfill() }
        }
        clash.start()
        wait(for: [failed], timeout: 15)
        clash.close()
        XCTAssertEqual(clash.forwardStatuses.first?.state, .failed("local port \(localPort) is already in use"))
    }

    func testKeepAlivesDetectAFrozenServer() throws {
        try live()
        #if !os(Linux)
        throw XCTSkip("finds the server's child processes through /proc")
        #endif
        let server = try LocalSSHD(hostKeyType: "ed25519")
        defer { server.stop() }
        let key = try SSHKeyPair.generate(.ed25519)
        try server.authorize(key.authorizedKeysLine())
        let session = try connect(SSHConnectionConfig(host: "127.0.0.1", port: server.port, username: NSUserName(),
                                                      privateKey: try key.nioPrivateKey(),
                                                      keepAliveInterval: .seconds(1)))
        // Answered keep-alives leave the session alone.
        let quiet = expectation(description: "still connected"); quiet.isInverted = true
        session.onStateChange = { if case .closed = $0 { quiet.fulfill() } }
        wait(for: [quiet], timeout: 3.5)

        // Freeze the server's per-connection processes: replies stop, and after three
        // unanswered checks the session closes.
        let frozen = LocalSSHD.descendants(of: server.pid)
        XCTAssertFalse(frozen.isEmpty)
        frozen.forEach { kill($0, SIGSTOP) }
        defer { frozen.forEach { kill($0, SIGCONT) } }
        let closed = expectation(description: "closed")
        var reason: String?
        session.onStateChange = { if case .closed(let r) = $0 { reason = r; closed.fulfill() } }
        wait(for: [closed], timeout: 8)
        XCTAssertEqual(reason, SSHSessionError.serverStoppedResponding(3).errorDescription)
        XCTAssertTrue(session.log.contains { $0.contains("Keep-alive check every 1 s") })
    }
}

final class OutputRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: [UInt8] = []
    /// Adds output and returns everything so far as text.
    func add(_ more: [UInt8]) -> String {
        lock.withLock { bytes += more; return String(decoding: bytes, as: UTF8.self) }
    }
}

final class ChallengeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func add(_ value: String) { lock.withLock { values.append(value) } }
    var all: [String] { lock.withLock { values } }
}

final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [(done: Int64, total: Int64?)] = []
    func add(_ done: Int64, _ total: Int64?) { lock.withLock { values.append((done, total)) } }
    var last: (done: Int64, total: Int64?)? { lock.withLock { values.last } }
}

/// A TCP echo server on 127.0.0.1, for testing forwarding.
final class EchoServer {
    private let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private let channel: Channel
    let port: Int

    private final class Echo: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer
        private var lastWrite: EventLoopFuture<Void>?
        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let promise = context.eventLoop.makePromise(of: Void.self)
            context.write(data, promise: promise)
            lastWrite = promise.futureResult
        }
        func channelReadComplete(context: ChannelHandlerContext) { context.flush() }
        func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
            // Close only once the echo has been written, or the end of it is lost.
            guard case ChannelEvent.inputClosed = event else { return }
            let channel = context.channel
            context.flush()
            (lastWrite ?? context.eventLoop.makeSucceededVoidFuture()).whenComplete { _ in channel.close(promise: nil) }
        }
    }

    init() throws {
        channel = try ServerBootstrap(group: group)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { $0.pipeline.addHandler(Echo()) }
            .bind(host: "127.0.0.1", port: 0).wait()
        port = channel.localAddress!.port!
    }

    func stop() {
        try? channel.close().wait()
        try? group.syncShutdownGracefully()
    }

    /// Connects with a plain socket, sends `message`, half-closes, and reads to the end.
    static func roundTrip(port: Int, message: String) throws -> String {
        #if os(Linux)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else { throw IOError(errnoCode: errno, reason: "connect") }
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let bytes = Array(message.utf8)
        var sent = 0
        var received: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while sent < bytes.count {
            let n = bytes[sent...].withUnsafeBytes { send(fd, $0.baseAddress, min($0.count, 16_384), 0) }
            guard n > 0 else { throw IOError(errnoCode: errno, reason: "send") }
            sent += n
            // Read what's ready, so neither side's buffers fill up.
            let r = recv(fd, &buffer, buffer.count, Int32(MSG_DONTWAIT))
            if r > 0 { received += buffer[..<r] }
        }
        shutdown(fd, Int32(SHUT_WR))
        while true {
            let r = recv(fd, &buffer, buffer.count, 0)
            if r <= 0 { break }
            received += buffer[..<r]
        }
        return String(decoding: received, as: UTF8.self)
    }
}

extension LocalSSHD {
    /// Every process below `pid` (Linux only; reads /proc).
    static func descendants(of pid: Int32) -> [Int32] {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: "/proc") else { return [] }
        var parentOf: [Int32: Int32] = [:]
        for entry in entries {
            guard let child = Int32(entry),
                  let stat = try? String(contentsOfFile: "/proc/\(entry)/stat", encoding: .utf8),
                  let close = stat.lastIndex(of: ")") else { continue }
            let fields = stat[stat.index(after: close)...].split(separator: " ")
            if fields.count > 1, let parent = Int32(fields[1]) { parentOf[child] = parent }
        }
        var result: [Int32] = []
        var frontier = [pid]
        while let next = frontier.popLast() {
            for (child, parent) in parentOf where parent == next {
                result.append(child)
                frontier.append(child)
            }
        }
        return result
    }
}
