import Foundation

/// Reads and writes the `-----BEGIN OPENSSH PRIVATE KEY-----` container (PROTOCOL.key in OpenSSH).
/// Unencrypted keys only for now; encrypted keys need bcrypt-pbkdf + aes256-ctr.
public enum OpenSSHKeyFormat {
    private static let header = "-----BEGIN OPENSSH PRIVATE KEY-----"
    private static let footer = "-----END OPENSSH PRIVATE KEY-----"
    private static let magic = Array("openssh-key-v1".utf8) + [0]

    public static func parse(_ pem: String) throws -> SSHKeyPair {
        guard let start = pem.range(of: header), let end = pem.range(of: footer), start.upperBound <= end.lowerBound else {
            throw SSHKeyError.malformed
        }
        let body = pem[start.upperBound..<end.lowerBound].filter { !$0.isWhitespace }
        guard let data = Data(base64Encoded: String(body)) else { throw SSHKeyError.malformed }

        var r = SSHWireReader(Array(data))
        guard try r.readBytes(magic.count) == magic else { throw SSHKeyError.malformed }
        let cipher = try r.readUTF8()
        _ = try r.readString() // kdfname
        _ = try r.readString() // kdfoptions
        guard cipher == "none" else { throw SSHKeyError.encryptedKeyNotSupported }
        guard try r.readUInt32() == 1 else { throw SSHKeyError.malformed } // one key per file
        _ = try r.readString() // public key blob (re-derived from the private key)

        var p = SSHWireReader(try r.readString())
        guard try p.readUInt32() == p.readUInt32() else { throw SSHKeyError.malformed } // checkints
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
