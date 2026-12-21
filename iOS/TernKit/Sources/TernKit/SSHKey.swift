import Foundation
import NIOSSH

public enum SSHKeyError: LocalizedError, Equatable {
    case malformed
    case unsupportedKeyType(String)
    case passphraseRequired
    case wrongPassphrase
    case unsupportedCipher(String)
    case secureEnclaveUnavailable

    public var errorDescription: String? {
        switch self {
        case .malformed: return "The key data is not a valid OpenSSH key."
        case .unsupportedKeyType(let t): return "Key type “\(t)” is not supported. Use Ed25519 or ECDSA (nistp256/384/521)."
        case .passphraseRequired: return "This key is protected with a passphrase. Enter it to import the key."
        case .wrongPassphrase: return "The passphrase is wrong."
        case .unsupportedCipher(let c): return "This key is encrypted with “\(c)”, which Tern can't read. Re-encrypt it with `ssh-keygen -p -Z aes256-ctr -f <key>`."
        case .secureEnclaveUnavailable: return "This device has no Secure Enclave."
        }
    }
}

/// Key algorithms Tern supports. SwiftNIO SSH implements Ed25519 and ECDSA only (no RSA).
public enum KeyAlgorithm: String, Codable, CaseIterable, Sendable, Identifiable {
    case ed25519
    case ecdsaP256
    case ecdsaP384
    case ecdsaP521
    /// Non-exportable P-256 key held in the Secure Enclave. Never leaves the device, so never syncs.
    case secureEnclaveP256

    public var id: String { rawValue }

    public var sshName: String {
        switch self {
        case .ed25519: return "ssh-ed25519"
        case .ecdsaP256, .secureEnclaveP256: return "ecdsa-sha2-nistp256"
        case .ecdsaP384: return "ecdsa-sha2-nistp384"
        case .ecdsaP521: return "ecdsa-sha2-nistp521"
        }
    }

    var curveName: String? {
        switch self {
        case .ed25519: return nil
        case .ecdsaP256, .secureEnclaveP256: return "nistp256"
        case .ecdsaP384: return "nistp384"
        case .ecdsaP521: return "nistp521"
        }
    }

    public var displayName: String {
        switch self {
        case .ed25519: return "Ed25519"
        case .ecdsaP256: return "ECDSA P-256"
        case .ecdsaP384: return "ECDSA P-384"
        case .ecdsaP521: return "ECDSA P-521"
        case .secureEnclaveP256: return "Secure Enclave (P-256)"
        }
    }

    /// Whether the private key can be synced through iCloud Keychain / exported.
    public var isExportable: Bool { self != .secureEnclaveP256 }

    public static var generatable: [KeyAlgorithm] {
        var list: [KeyAlgorithm] = [.ed25519, .ecdsaP256, .ecdsaP384, .ecdsaP521]
        #if canImport(CryptoKit)
        if SecureEnclave.isAvailable { list.append(.secureEnclaveP256) }
        #endif
        return list
    }
}

/// A private key in the form Tern stores it.
///
/// `privateKeyData` is the CryptoKit raw representation (Ed25519 32-byte seed, ECDSA scalar `d`)
/// or, for Secure Enclave keys, the opaque device-bound `dataRepresentation`.
public struct SSHKeyPair: Sendable, Equatable {
    public let algorithm: KeyAlgorithm
    public let privateKeyData: Data
    public var comment: String

    public init(algorithm: KeyAlgorithm, privateKeyData: Data, comment: String = "") {
        self.algorithm = algorithm
        self.privateKeyData = privateKeyData
        self.comment = comment
    }

    public static func generate(_ algorithm: KeyAlgorithm, comment: String = "") throws -> SSHKeyPair {
        let data: Data
        switch algorithm {
        case .ed25519: data = Curve25519.Signing.PrivateKey().rawRepresentation
        case .ecdsaP256: data = P256.Signing.PrivateKey().rawRepresentation
        case .ecdsaP384: data = P384.Signing.PrivateKey().rawRepresentation
        case .ecdsaP521: data = P521.Signing.PrivateKey().rawRepresentation
        case .secureEnclaveP256:
            #if canImport(CryptoKit)
            guard SecureEnclave.isAvailable else { throw SSHKeyError.secureEnclaveUnavailable }
            data = try SecureEnclave.P256.Signing.PrivateKey().dataRepresentation
            #else
            throw SSHKeyError.secureEnclaveUnavailable
            #endif
        }
        return SSHKeyPair(algorithm: algorithm, privateKeyData: data, comment: comment)
    }

    /// The key in the form SwiftNIO SSH signs with.
    public func nioPrivateKey() throws -> NIOSSHPrivateKey {
        switch algorithm {
        case .ed25519: return NIOSSHPrivateKey(ed25519Key: try .init(rawRepresentation: privateKeyData))
        case .ecdsaP256: return NIOSSHPrivateKey(p256Key: try .init(rawRepresentation: privateKeyData))
        case .ecdsaP384: return NIOSSHPrivateKey(p384Key: try .init(rawRepresentation: privateKeyData))
        case .ecdsaP521: return NIOSSHPrivateKey(p521Key: try .init(rawRepresentation: privateKeyData))
        case .secureEnclaveP256:
            #if canImport(CryptoKit)
            return NIOSSHPrivateKey(secureEnclaveP256Key: try .init(dataRepresentation: privateKeyData))
            #else
            throw SSHKeyError.secureEnclaveUnavailable
            #endif
        }
    }

    /// Raw public key bytes: 32-byte Ed25519 key or uncompressed X9.63 EC point.
    func publicKeyBytes() throws -> [UInt8] {
        switch algorithm {
        case .ed25519: return Array(try Curve25519.Signing.PrivateKey(rawRepresentation: privateKeyData).publicKey.rawRepresentation)
        case .ecdsaP256: return Array(try P256.Signing.PrivateKey(rawRepresentation: privateKeyData).publicKey.x963Representation)
        case .ecdsaP384: return Array(try P384.Signing.PrivateKey(rawRepresentation: privateKeyData).publicKey.x963Representation)
        case .ecdsaP521: return Array(try P521.Signing.PrivateKey(rawRepresentation: privateKeyData).publicKey.x963Representation)
        case .secureEnclaveP256:
            #if canImport(CryptoKit)
            return Array(try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: privateKeyData).publicKey.x963Representation)
            #else
            throw SSHKeyError.secureEnclaveUnavailable
            #endif
        }
    }

    /// SSH wire-format public key blob (what goes, base64-encoded, into authorized_keys).
    public func publicKeyBlob() throws -> [UInt8] {
        var w = SSHWireWriter()
        w.writeString(algorithm.sshName)
        if let curve = algorithm.curveName { w.writeString(curve) }
        w.writeString(try publicKeyBytes())
        return w.bytes
    }

    /// `ssh-ed25519 AAAA… comment` — ready to paste into `~/.ssh/authorized_keys`.
    public func authorizedKeysLine() throws -> String {
        let base = "\(algorithm.sshName) \(Data(try publicKeyBlob()).base64EncodedString())"
        return comment.isEmpty ? base : "\(base) \(comment)"
    }

    public func fingerprint() throws -> String {
        SSHFingerprint.sha256(blob: try publicKeyBlob())
    }
}

public enum SSHFingerprint {
    /// OpenSSH-style `SHA256:<unpadded base64>` fingerprint of a public key blob.
    public static func sha256(blob: [UInt8]) -> String {
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString()
        return "SHA256:" + digest.replacingOccurrences(of: "=", with: "")
    }

    /// Fingerprint of an OpenSSH public key line (`type base64 [comment]`).
    public static func sha256(keyLine: String) -> String? {
        let parts = keyLine.split(separator: " ")
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return nil }
        return sha256(blob: Array(blob))
    }
}
