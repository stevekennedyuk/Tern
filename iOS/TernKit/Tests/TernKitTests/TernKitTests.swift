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
    private func makeKey(_ type: [String], passphrase: String = "", extra: [String] = []) throws -> (pem: String, pub: String, fp: String) {
        let path = dir.appendingPathComponent(UUID().uuidString).path
        try run(["-q", "-t"] + type + ["-N", passphrase, "-C", "tern-test"] + extra + ["-f", path])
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

    /// Passphrase-protected keys from ssh-keygen, with its default cipher (aes256-ctr) and with
    /// AES-GCM, must decrypt to exactly the key OpenSSH reports.
    func testDecryptsPassphraseProtectedKeys() throws {
        let passphrase = "correct horse battery staple ✓"
        for (type, alg) in cases {
            for cipher in ["aes256-ctr", "aes256-gcm@openssh.com", "aes128-ctr"] {
                let k = try makeKey(type, passphrase: passphrase, extra: ["-Z", cipher])
                XCTAssertTrue(OpenSSHKeyFormat.isEncrypted(k.pem))
                let pair = try OpenSSHKeyFormat.parse(k.pem, passphrase: passphrase)
                XCTAssertEqual(pair.algorithm, alg, "\(alg) \(cipher)")
                XCTAssertEqual(try pair.authorizedKeysLine(), k.pub, "\(alg) \(cipher)")
                XCTAssertEqual(pair.comment, "tern-test")
                XCTAssertNoThrow(try pair.nioPrivateKey())
            }
        }
    }

    func testEncryptedKeyNeedsTheRightPassphrase() throws {
        for cipher in ["aes256-ctr", "aes256-gcm@openssh.com"] {
            let k = try makeKey(["ed25519"], passphrase: "right-passphrase", extra: ["-Z", cipher])
            XCTAssertThrowsError(try OpenSSHKeyFormat.parse(k.pem)) { error in
                XCTAssertEqual(error as? SSHKeyError, .passphraseRequired)
            }
            XCTAssertThrowsError(try OpenSSHKeyFormat.parse(k.pem, passphrase: "wrong-passphrase")) { error in
                XCTAssertEqual(error as? SSHKeyError, .wrongPassphrase, cipher)
            }
        }
    }

    func testUnencryptedKeyIsNotReportedAsEncrypted() throws {
        let k = try makeKey(["ed25519"])
        XCTAssertFalse(OpenSSHKeyFormat.isEncrypted(k.pem))
        XCTAssertNoThrow(try OpenSSHKeyFormat.parse(k.pem, passphrase: "ignored"))
    }

    /// bcrypt_pbkdf against the reference vectors in Go's x/crypto bcrypt_pbkdf tests
    /// (generated with OpenBSD's implementation).
    func testBcryptPBKDFReferenceVectors() throws {
        let vectors: [(String, String, UInt32, String)] = [
            ("password", "salt", 12, "1ae42c05d487bc02f64921a4ebe4ea93bcacfe135fda99974c06b7b01fae149a"),
            ("passwordy\u{0}PASSWORD\u{0}", "salty\u{0}SALT\u{0}", 3,
             "7f310bd3e78c3280c59ce4595211a2928e8d4ec744c1ed2efc9f764e3388e0ad"),
            ("секретное слово", "посолить немножко", 8,
             "8df43fc6fe131fc47f0c9e39224bd94c70b6fcc8ee8135faddf61156e6cb2733ea765f315a3e1e4afc35bf8687d189254c"
             + "1e05a6fe80c0617f9183d67260d6a115c6c94e3603e2303fbb43a76a64523ffda686b1d4518543"),
        ]
        for (pass, salt, rounds, expected) in vectors {
            let out = try OpenSSHKeyDecryption.bcryptPBKDF(passphrase: pass, salt: Array(salt.utf8), rounds: rounds,
                                                           length: expected.count / 2)
            XCTAssertEqual(out.map { String(format: "%02x", $0) }.joined(), expected, pass)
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
