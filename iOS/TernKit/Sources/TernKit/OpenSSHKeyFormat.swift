import Foundation

/// Reads and writes the `-----BEGIN OPENSSH PRIVATE KEY-----` container (PROTOCOL.key in OpenSSH).
/// Reads unencrypted and passphrase-protected keys (bcrypt + AES-CTR/GCM, see
/// OpenSSHKeyDecryption); writes unencrypted keys only (the key is then kept in the Keychain).
public enum OpenSSHKeyFormat {
    private static let header = "-----BEGIN OPENSSH PRIVATE KEY-----"
    private static let footer = "-----END OPENSSH PRIVATE KEY-----"
    private static let magic = Array("openssh-key-v1".utf8) + [0]

    private static func container(_ pem: String) throws -> [UInt8] {
        guard let start = pem.range(of: header), let end = pem.range(of: footer), start.upperBound <= end.lowerBound else {
            throw SSHKeyError.malformed
        }
        let body = pem[start.upperBound..<end.lowerBound].filter { !$0.isWhitespace }
        guard let data = Data(base64Encoded: String(body)) else { throw SSHKeyError.malformed }
        return Array(data)
    }

    /// Whether the key text is a passphrase-protected OpenSSH key (so the UI can ask for it).
    public static func isEncrypted(_ pem: String) -> Bool {
        guard let bytes = try? container(pem) else { return false }
        var r = SSHWireReader(bytes)
        guard (try? r.readBytes(magic.count)) == magic, let cipher = try? r.readUTF8() else { return false }
        return cipher != "none"
    }

    /// Parses an OpenSSH private key. `passphrase` is needed only for a protected key; a protected
    /// key without one throws `passphraseRequired`, a wrong one `wrongPassphrase`.
    public static func parse(_ pem: String, passphrase: String? = nil) throws -> SSHKeyPair {
        var r = SSHWireReader(try container(pem))
        guard try r.readBytes(magic.count) == magic else { throw SSHKeyError.malformed }
        let cipher = try r.readUTF8()
        let kdf = try r.readUTF8()
        let kdfOptions = try r.readString()
        guard try r.readUInt32() == 1 else { throw SSHKeyError.malformed } // one key per file
        _ = try r.readString() // public key blob (re-derived from the private key)
        var section = try r.readString()

        if cipher != "none" {
            guard let passphrase, !passphrase.isEmpty else { throw SSHKeyError.passphraseRequired }
            let tagLength = OpenSSHKeyDecryption.ciphers[cipher]?.tagLength ?? 0
            let tag = tagLength > 0 ? try r.readBytes(tagLength) : []
            section = try OpenSSHKeyDecryption.decrypt(section: section, tag: tag, cipherName: cipher, kdfName: kdf,
                                                       kdfOptions: kdfOptions, passphrase: passphrase)
        }

        var p = SSHWireReader(section)
        // Two equal random "checkints" open the section; after decryption they only match
        // when the passphrase was right.
        guard try p.readUInt32() == p.readUInt32() else {
            throw cipher == "none" ? SSHKeyError.malformed : SSHKeyError.wrongPassphrase
        }
        let type = try p.readUTF8()

        let algorithm: KeyAlgorithm
        let privateData: Data
        switch type {
        case "ssh-ed25519":
            let pub = try p.readString()
            let priv = try p.readString() // seed(32) || pub(32)
            guard pub.count == 32, priv.count == 64, Array(priv[32...]) == pub else { throw SSHKeyError.malformed }
            algorithm = .ed25519
            privateData = Data(priv[0..<32])
        case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521":
            let curve = try p.readUTF8()
            _ = try p.readString() // Q
            let d = try p.readString()
            switch curve {
            case "nistp256": algorithm = .ecdsaP256; privateData = Data(try d.fixedWidth(32))
            case "nistp384": algorithm = .ecdsaP384; privateData = Data(try d.fixedWidth(48))
            case "nistp521": algorithm = .ecdsaP521; privateData = Data(try d.fixedWidth(66))
            default: throw SSHKeyError.unsupportedKeyType(curve)
            }
        default:
            throw SSHKeyError.unsupportedKeyType(type)
        }
        let comment = (try? p.readUTF8()) ?? ""
        let pair = SSHKeyPair(algorithm: algorithm, privateKeyData: privateData, comment: comment)
        _ = try pair.publicKeyBytes() // validates the scalar/seed
        return pair
    }

    /// Serialises an exportable key as an unencrypted OpenSSH private key.
    public static func serialize(_ pair: SSHKeyPair) throws -> String {
        guard pair.algorithm.isExportable else { throw SSHKeyError.unsupportedKeyType(pair.algorithm.displayName) }
        let pub = try pair.publicKeyBytes()

        var priv = SSHWireWriter()
        let check = UInt32.random(in: .min ... .max)
        priv.write(check)
        priv.write(check)
        priv.writeString(pair.algorithm.sshName)
        if pair.algorithm == .ed25519 {
            priv.writeString(pub)
            priv.writeString(Array(pair.privateKeyData) + pub)
        } else {
            priv.writeString(pair.algorithm.curveName!)
            priv.writeString(pub)
            priv.writeMPInt(Array(pair.privateKeyData))
        }
        priv.writeString(pair.comment)
        var pad: UInt8 = 1
        while priv.bytes.count % 8 != 0 { priv.writeRaw([pad]); pad += 1 }

        var w = SSHWireWriter()
        w.writeRaw(magic)
        w.writeString("none")
        w.writeString("none")
        w.writeString([UInt8]())
        w.write(1)
        w.writeString(try pair.publicKeyBlob())
        w.writeString(priv.bytes)

        let b64 = Data(w.bytes).base64EncodedString()
        var lines = [header]
        var i = b64.startIndex
        while i < b64.endIndex {
            let j = b64.index(i, offsetBy: 70, limitedBy: b64.endIndex) ?? b64.endIndex
            lines.append(String(b64[i..<j]))
            i = j
        }
        lines.append(footer)
        return lines.joined(separator: "\n") + "\n"
    }
}
