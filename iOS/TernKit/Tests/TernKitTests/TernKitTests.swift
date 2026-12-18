import Foundation
import XCTest
@testable import TernKit

/// Key-format tests check Tern against real OpenSSH output. No key material is stored in the
/// repository: each run creates throwaway keys with `ssh-keygen` in a temporary folder and
/// deletes them afterwards. Tests that need `ssh-keygen` are skipped where it isn't installed.
final class OpenSSHKeyFormatTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tern-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private static let sshKeygen: String? = ["/usr/bin/ssh-keygen", "/usr/local/bin/ssh-keygen", "/opt/homebrew/bin/ssh-keygen"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    @discardableResult
    private func run(_ args: [String]) throws -> String {
        guard let tool = Self.sshKeygen else { throw XCTSkip("ssh-keygen not installed") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "ssh-keygen \(args.joined(separator: " "))")
        return String(decoding: data, as: UTF8.self)
    }

    /// Generates a key with ssh-keygen; returns (private PEM, public line, SHA256 fingerprint).
    private func makeKey(_ type: [String], passphrase: String = "") throws -> (pem: String, pub: String, fp: String) {
        let path = dir.appendingPathComponent(UUID().uuidString).path
        try run(["-q", "-t"] + type + ["-N", passphrase, "-C", "tern-test", "-f", path])
        let pem = try String(contentsOfFile: path, encoding: .utf8)
        let pub = try String(contentsOfFile: path + ".pub", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let fp = try run(["-l", "-E", "sha256", "-f", path + ".pub"]).split(separator: " ")[1]
        return (pem, pub, String(fp))
    }

    private let cases: [([String], KeyAlgorithm)] = [
        (["ed25519"], .ed25519),
        (["ecdsa", "-b", "256"], .ecdsaP256),
        (["ecdsa", "-b", "384"], .ecdsaP384),
        (["ecdsa", "-b", "521"], .ecdsaP521),
    ]

    func testParsesOpenSSHOutputAndMatchesSSHKeygen() throws {
        for (type, alg) in cases {
            let k = try makeKey(type)
            let pair = try OpenSSHKeyFormat.parse(k.pem)
            XCTAssertEqual(pair.algorithm, alg)
            XCTAssertEqual(try pair.authorizedKeysLine(), k.pub)
            XCTAssertEqual(try pair.fingerprint(), k.fp)
            XCTAssertEqual(SSHFingerprint.sha256(keyLine: k.pub), k.fp)
            XCTAssertNoThrow(try pair.nioPrivateKey())
            // Our re-serialised key must be accepted by OpenSSH itself.
            let path = dir.appendingPathComponent("reexport-\(alg.rawValue)").path
            try OpenSSHKeyFormat.serialize(pair).write(toFile: path, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            let derived = try run(["-y", "-f", path]).trimmingCharacters(in: .whitespacesAndNewlines)
            XCTAssertEqual(derived, k.pub)
        }
    }

    func testRoundTrip() throws {
        for alg in [KeyAlgorithm.ed25519, .ecdsaP256, .ecdsaP384, .ecdsaP521] {
            let pair = try SSHKeyPair.generate(alg, comment: "steve@tern")
            XCTAssertEqual(try OpenSSHKeyFormat.parse(try OpenSSHKeyFormat.serialize(pair)), pair)
        }
    }

    func testEncryptedKeyIsReported() throws {
        let k = try makeKey(["ed25519"], passphrase: "not-a-real-passphrase")
        XCTAssertThrowsError(try OpenSSHKeyFormat.parse(k.pem)) { error in
            XCTAssertEqual(error as? SSHKeyError, .encryptedKeyNotSupported)
        }
    }

    func testGarbageIsRejected() {
        XCTAssertThrowsError(try OpenSSHKeyFormat.parse("hello"))
    }
}

final class KnownHostsTests: XCTestCase {
    func testTrustOnFirstUse() throws {
        var db = KnownHostsDatabase()
        // Public keys only, generated on the fly.
        let key = try SSHKeyPair.generate(.ed25519).authorizedKeysLine()
        let other = try SSHKeyPair.generate(.ed25519).authorizedKeysLine()
        XCTAssertEqual(db.verdict(host: "Example.com", port: 22, keyLine: key), .unknown)
        db.trust(host: "example.com", port: 22, keyLine: key + " comment")
        XCTAssertEqual(db.verdict(host: "EXAMPLE.com", port: 22, keyLine: key), .trusted)
        XCTAssertEqual(db.verdict(host: "example.com", port: 2222, keyLine: key), .unknown)
        XCTAssertEqual(db.verdict(host: "example.com", port: 22, keyLine: other), .changed(previous: [key]))
        db.trust(host: "example.com", port: 22, keyLine: other, replacingExisting: true)
        XCTAssertEqual(db.verdict(host: "example.com", port: 22, keyLine: key), .changed(previous: [other]))
    }

    func testHostProfileCodableRoundTrip() throws {
        let h = HostProfile(name: "pi", hostname: "pi.local", port: 2222, username: "steve", keyID: UUID(), startupCommand: "tmux new -A -s main")
        let data = try JSONEncoder().encode([h])
        XCTAssertEqual(try JSONDecoder().decode([HostProfile].self, from: data), [h])
        XCTAssertEqual(h.address, "steve@pi.local:2222")
    }
}
