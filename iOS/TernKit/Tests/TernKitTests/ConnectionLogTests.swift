import Foundation
import NIOCore
import XCTest
@testable import TernKit

final class ConnectionLogTests: XCTestCase {
    // MARK: Greeting parser

    /// A KEXINIT packet as a server would send it, with the given name-lists.
    static func kexInitPacket(kex: String, hostKeys: String, ciphers: String, macs: String = "hmac-sha2-256") -> [UInt8] {
        var payload: [UInt8] = [20] + Array(repeating: 0xAB, count: 16)
        for list in [kex, hostKeys, ciphers, ciphers, macs, macs, "none", "none", "", ""] {
            let bytes = Array(list.utf8)
            let n = UInt32(bytes.count)
            payload += [UInt8(n >> 24), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)] + bytes
        }
        payload += [0, 0, 0, 0, 0] // first_kex_packet_follows, reserved
        var padding = 8 - (payload.count + 5) % 8
        if padding < 4 { padding += 8 }
        let length = UInt32(payload.count + padding + 1)
        return [UInt8(length >> 24), UInt8(length >> 16 & 0xff), UInt8(length >> 8 & 0xff), UInt8(length & 0xff), UInt8(padding)]
            + payload + Array(repeating: 0, count: padding)
    }

    func testParsesVersionAndOfferEvenOneByteAtATime() {
        let bytes = Array("Welcome to the test box\r\nSSH-2.0-OpenSSH_9.6p1 Ubuntu-3\r\n".utf8)
            + Self.kexInitPacket(kex: "curve25519-sha256,ext-info-s,kex-strict-s-v00@openssh.com",
                                 hostKeys: "rsa-sha2-512,ssh-ed25519",
                                 ciphers: "chacha20-poly1305@openssh.com,aes256-gcm@openssh.com")
            + Array(repeating: 0xEE, count: 40) // the next packet must be ignored
        var parser = SSHGreetingParser()
        var events: [SSHGreetingParser.Event] = []
        for byte in bytes { events += parser.consume([byte]) }

        XCTAssertTrue(parser.isDone)
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(events[0], .preamble("Welcome to the test box"))
        XCTAssertEqual(events[1], .version("SSH-2.0-OpenSSH_9.6p1 Ubuntu-3"))
        guard case .offer(let offer) = events[2] else { return XCTFail("no offer") }
        XCTAssertEqual(offer.version, "SSH-2.0-OpenSSH_9.6p1 Ubuntu-3")
        XCTAssertEqual(offer.keyExchange, ["curve25519-sha256"], "ext-info and strict-kex markers are not algorithms")
        XCTAssertEqual(offer.hostKeys, ["rsa-sha2-512", "ssh-ed25519"])
        XCTAssertEqual(offer.ciphersServerToClient, ["chacha20-poly1305@openssh.com", "aes256-gcm@openssh.com"])
        XCTAssertNil(SSHSupportedAlgorithms.mismatch(in: offer))
        let agreed = SSHSupportedAlgorithms.agreed(with: offer)
        XCTAssertEqual(agreed?.keyExchange, "curve25519-sha256")
        XCTAssertEqual(agreed?.hostKey, "ssh-ed25519")
        XCTAssertEqual(agreed?.cipher, "aes256-gcm@openssh.com")
    }

    func testGarbageStopsTheParserWithoutEvents() {
        var parser = SSHGreetingParser()
        XCTAssertEqual(parser.consume(Array("SSH-2.0-x\n".utf8) + [0xFF, 0xFF, 0xFF, 0xFF, 4]), [.version("SSH-2.0-x")])
        XCTAssertTrue(parser.isDone)
        XCTAssertEqual(parser.consume([1, 2, 3]), [])
    }

    // MARK: Explanations

    func testExplainsRSAOnlyAndOldCipherServers() {
        var rsa = SSHServerOffer(version: "SSH-2.0-dropbear")
        rsa.keyExchange = ["curve25519-sha256"]
        rsa.hostKeys = ["rsa-sha2-256", "ssh-rsa"]
        rsa.ciphersClientToServer = ["aes128-gcm@openssh.com"]
        rsa.ciphersServerToClient = ["aes128-gcm@openssh.com"]
        XCTAssertTrue(SSHSupportedAlgorithms.mismatch(in: rsa)?.contains("only offers RSA host keys") == true)

        var cbc = rsa
        cbc.hostKeys = ["ssh-ed25519"]
        cbc.ciphersClientToServer = ["aes128-cbc", "3des-cbc"]
        cbc.ciphersServerToClient = ["aes128-cbc", "3des-cbc"]
        XCTAssertTrue(SSHSupportedAlgorithms.mismatch(in: cbc)?.contains("AES-GCM") == true)

        let message = SSHErrorExplainer.message(for: ChannelError.eof, host: "h", port: 22, offer: cbc, connected: false)
        XCTAssertTrue(message.contains("AES-GCM"), "an abrupt close before login is explained by the mismatch")
        XCTAssertEqual(SSHErrorExplainer.message(for: ChannelError.eof, host: "h", port: 22, offer: cbc, connected: true),
                       "The server closed the connection.")
    }

    func testExplainsNetworkErrors() {
        XCTAssertTrue(SSHErrorExplainer.message(for: ChannelError.connectTimeout(.seconds(15)), host: "box", port: 2222,
                                                offer: nil, connected: false).hasPrefix("Timed out connecting to box:2222"))
        let refused = IOError(errnoCode: ECONNREFUSED, reason: "connect")
        XCTAssertEqual(SSHErrorExplainer.message(for: refused, host: "box", port: 22, offer: nil, connected: false),
                       "Connection refused: nothing is accepting SSH connections on box port 22.")
        XCTAssertEqual(SSHErrorExplainer.message(for: SSHSessionError.authenticationFailed, host: "box", port: 22,
                                                 offer: nil, connected: false), "Authentication failed.")
    }

    // MARK: Host setting

    func testVerboseSettingIsOptionalInSyncedJSON() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"","hostname":"h","port":22,"username":"u","authMethod":"key"}"#
        let host = try JSONDecoder().decode(HostProfile.self, from: Data(old.utf8))
        XCTAssertFalse(host.isVerbose)

        var verbose = host
        verbose.verboseLog = true
        let decoded = try JSONDecoder().decode(HostProfile.self, from: JSONEncoder().encode(verbose))
        XCTAssertTrue(decoded.isVerbose)
    }

    // MARK: Against a real OpenSSH server

    /// Runs only with TERN_LIVE_SSHD=1 (it starts sshd on 127.0.0.1 as the current user).
    func testLogAgainstRealSSHD() throws {
        guard ProcessInfo.processInfo.environment["TERN_LIVE_SSHD"] == "1" else { throw XCTSkip("set TERN_LIVE_SSHD=1") }
        let server = try LocalSSHD(hostKeyType: "ed25519")
        defer { server.stop() }
        let key = try SSHKeyPair.generate(.ed25519, comment: "tern-live-test")
        try server.authorize(key.authorizedKeysLine())

        let session = SSHShellSession(
            config: SSHConnectionConfig(host: "127.0.0.1", port: server.port, username: NSUserName(),
                                        privateKey: try key.nioPrivateKey()),
            hostKeyVerifier: { _ in true }, passwordProvider: nil)
        var shown: [String] = []
        session.onLog = { shown.append($0) }
        let connected = expectation(description: "connected")
        session.onStateChange = { if $0 == .connected { connected.fulfill() } }
        session.start()
        wait(for: [connected], timeout: 15)
        let settled = expectation(description: "replies"); settled.isInverted = true
        wait(for: [settled], timeout: 1)
        session.close()

        let log = session.log.joined(separator: "\n")
        for expected in ["Connecting to 127.0.0.1 port \(server.port)", "Server version: SSH-2.0-OpenSSH",
                         "Server host key types:", "Server host key: ssh-ed25519 SHA256:", "Host key trusted",
                         "Agreed: ecdh-sha2-nistp384, ssh-ed25519 host key, aes256-gcm@openssh.com", "Trying ssh-ed25519 key", "Logged in; session channel open",
                         "Server accepted the terminal request", "Server accepted the shell request"] {
            XCTAssertTrue(log.contains(expected), "missing \"\(expected)\" in:\n\(log)")
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3)) // let queued onLog calls arrive
        XCTAssertEqual(shown.count, session.log.count, "every line reaches onLog")
        XCTAssertFalse(log.contains("PRIVATE"), "no key material in the log")
    }

    func testRejectedKeyIsLogged() throws {
        guard ProcessInfo.processInfo.environment["TERN_LIVE_SSHD"] == "1" else { throw XCTSkip("set TERN_LIVE_SSHD=1") }
        let server = try LocalSSHD(hostKeyType: "ecdsa")
        defer { server.stop() }
        try server.authorize(try SSHKeyPair.generate(.ed25519).authorizedKeysLine())
        let wrongKey = try SSHKeyPair.generate(.ecdsaP256)
        let session = SSHShellSession(
            config: SSHConnectionConfig(host: "127.0.0.1", port: server.port, username: NSUserName(),
                                        privateKey: try wrongKey.nioPrivateKey()),
            hostKeyVerifier: { _ in true }, passwordProvider: nil)
        let closed = expectation(description: "closed")
        var reason: String?
        session.onStateChange = { if case .closed(let r) = $0 { reason = r; closed.fulfill() } }
        session.start()
        wait(for: [closed], timeout: 15)
        XCTAssertEqual(reason, "Authentication failed.")
        let log = session.log.joined(separator: "\n")
        for expected in ["ecdsa-sha2-nistp", "Trying ecdsa-sha2-nistp256 key", "Server rejected the ecdsa-sha2-nistp256 key",
                         "Server allows: publickey", "No more authentication methods to try"] {
            XCTAssertTrue(log.contains(expected), "missing \"\(expected)\" in:\n\(log)")
        }
    }

    func testRSAOnlyServerIsExplained() throws {
        guard ProcessInfo.processInfo.environment["TERN_LIVE_SSHD"] == "1" else { throw XCTSkip("set TERN_LIVE_SSHD=1") }
        let server = try LocalSSHD(hostKeyType: "rsa")
        defer { server.stop() }
        let session = SSHShellSession(config: SSHConnectionConfig(host: "127.0.0.1", port: server.port, username: "x"),
                                      hostKeyVerifier: { _ in true }, passwordProvider: nil)
        let closed = expectation(description: "closed")
        var reason: String?
        session.onStateChange = { if case .closed(let r) = $0 { reason = r; closed.fulfill() } }
        session.start()
        wait(for: [closed], timeout: 15)
        XCTAssertTrue(reason?.contains("only offers RSA host keys") == true, reason ?? "nil")
    }

    func testRefusedPortIsExplained() throws {
        let session = SSHShellSession(config: SSHConnectionConfig(host: "127.0.0.1", port: 1, username: "x"),
                                      hostKeyVerifier: { _ in true }, passwordProvider: nil)
        let closed = expectation(description: "closed")
        var reason: String?
        session.onStateChange = { if case .closed(let r) = $0 { reason = r; closed.fulfill() } }
        session.start()
        wait(for: [closed], timeout: 15)
        XCTAssertEqual(reason, "Connection refused: nothing is accepting SSH connections on 127.0.0.1 port 1.")
        XCTAssertTrue(session.log.contains { $0.contains("Error: ") })
    }
}

/// A throwaway sshd on 127.0.0.1 with its own host key and authorized_keys file.
final class LocalSSHD {
    let port: Int
    private let dir: URL
    private var sshdPID: pid_t = 0

    var pid: Int32 { sshdPID }

    init(hostKeyType: String, extraConfig: String = "", logFile: String? = nil) throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd") else { throw XCTSkip("sshd not installed") }
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tern-sshd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        port = Int.random(in: 20_000...40_000)
        let hostKey = dir.appendingPathComponent("host_key").path
        // posix_spawn + waitpid: Foundation's Process doesn't reliably notice quick exits on Linux.
        guard Self.run("/usr/bin/ssh-keygen", ["-q", "-t", hostKeyType, "-N", "", "-f", hostKey]) == 0 else {
            throw XCTSkip("ssh-keygen failed")
        }
        let config = """
        Port \(port)
        ListenAddress 127.0.0.1
        HostKey \(hostKey)
        PidFile \(dir.path)/sshd.pid
        AuthorizedKeysFile \(dir.path)/authorized_keys
        PermitRootLogin yes
        StrictModes no
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        UsePAM no
        \(extraConfig)
        """
        try config.write(to: dir.appendingPathComponent("sshd_config"), atomically: true, encoding: .utf8)
        #if os(Linux)
        try FileManager.default.createDirectory(atPath: "/run/sshd", withIntermediateDirectories: true)
        #endif
        // posix_spawn rather than Foundation's Process, which misbehaves here with several children.
        let args = ["/usr/sbin/sshd", "-D", "-e", "-f", dir.appendingPathComponent("sshd_config").path]
            + (logFile.map { ["-E", $0] } ?? ["-E", "/dev/null"])
        let argv = args.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        guard posix_spawn(&sshdPID, args[0], nil, nil, argv, environ) == 0 else { throw XCTSkip("couldn't start sshd") }
        Thread.sleep(forTimeInterval: 0.5)
    }

    /// Runs a program to completion and returns its exit status.
    static func run(_ path: String, _ arguments: [String]) -> Int32 {
        var pid = pid_t()
        let argv = ([path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        guard posix_spawn(&pid, path, nil, nil, argv, environ) == 0 else { return -1 }
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        return (status >> 8) & 0xff
    }

    func authorize(_ line: String) throws {
        try (line + "\n").write(to: dir.appendingPathComponent("authorized_keys"), atomically: true, encoding: .utf8)
    }

    func stop() {
        kill(sshdPID, SIGTERM)
        var status: Int32 = 0
        waitpid(sshdPID, &status, 0)
        try? FileManager.default.removeItem(at: dir)
    }
}
