import Foundation
import CBcryptPBKDF
#if canImport(CommonCrypto)
import CommonCrypto
#else
import _CryptoExtras
#endif

/// Decrypts the private section of a passphrase-protected OpenSSH key (PROTOCOL.key):
/// the passphrase goes through `bcrypt_pbkdf` (OpenSSH's own code, in CBcryptPBKDF) to give the
/// cipher key and IV, then AES-CTR or AES-GCM decrypts the section.
enum OpenSSHKeyDecryption {
    struct Cipher {
        let name: String
        let keyLength: Int
        let ivLength: Int
        let tagLength: Int   // GCM appends a 16-byte tag after the encrypted section
        var isGCM: Bool { tagLength > 0 }
    }

    /// The ciphers ssh-keygen can write. aes256-ctr is its default.
    static let ciphers: [String: Cipher] = [
        "aes128-ctr": Cipher(name: "aes128-ctr", keyLength: 16, ivLength: 16, tagLength: 0),
        "aes192-ctr": Cipher(name: "aes192-ctr", keyLength: 24, ivLength: 16, tagLength: 0),
        "aes256-ctr": Cipher(name: "aes256-ctr", keyLength: 32, ivLength: 16, tagLength: 0),
        "aes128-gcm@openssh.com": Cipher(name: "aes128-gcm@openssh.com", keyLength: 16, ivLength: 12, tagLength: 16),
        "aes256-gcm@openssh.com": Cipher(name: "aes256-gcm@openssh.com", keyLength: 32, ivLength: 12, tagLength: 16),
    ]

    /// `kdfoptions` for bcrypt: string salt, uint32 rounds.
    static func parseKDFOptions(_ options: [UInt8]) throws -> (salt: [UInt8], rounds: UInt32) {
        var r = SSHWireReader(options)
        let salt = try r.readString()
        let rounds = try r.readUInt32()
        guard !salt.isEmpty, rounds > 0 else { throw SSHKeyError.malformed }
        return (salt, rounds)
    }

    /// Runs OpenSSH's bcrypt_pbkdf.
    static func bcryptPBKDF(passphrase: String, salt: [UInt8], rounds: UInt32, length: Int) throws -> [UInt8] {
        tern_bcrypt_set_sha512(sha512Callback)
        let pass = Array(passphrase.utf8)
        var out = [UInt8](repeating: 0, count: length)
        let status = pass.withUnsafeBufferPointer { p in
            p.withMemoryRebound(to: CChar.self) { cp in
                tern_bcrypt_pbkdf(cp.baseAddress, cp.count, salt, salt.count, &out, out.count, rounds)
            }
        }
        guard status == 0 else { throw SSHKeyError.malformed }
        return out
    }

    /// Decrypts `section` (the encrypted private-key list, plus the GCM tag if any).
    static func decrypt(section: [UInt8], tag: [UInt8], cipherName: String, kdfName: String,
                        kdfOptions: [UInt8], passphrase: String) throws -> [UInt8] {
        guard let cipher = ciphers[cipherName] else { throw SSHKeyError.unsupportedCipher(cipherName) }
        guard kdfName == "bcrypt" else { throw SSHKeyError.unsupportedCipher(kdfName) }
        let (salt, rounds) = try parseKDFOptions(kdfOptions)
        let derived = try bcryptPBKDF(passphrase: passphrase, salt: salt, rounds: rounds,
                                      length: cipher.keyLength + cipher.ivLength)
        let key = Array(derived[0..<cipher.keyLength])
        let iv = Array(derived[cipher.keyLength...])
        guard section.count % 16 == 0 else { throw SSHKeyError.malformed }

        if cipher.isGCM {
            guard tag.count == cipher.tagLength else { throw SSHKeyError.malformed }
            let box = try AES.GCM.SealedBox(nonce: try AES.GCM.Nonce(data: iv), ciphertext: section, tag: tag)
            do {
                return Array(try AES.GCM.open(box, using: SymmetricKey(data: key)))
            } catch {
                throw SSHKeyError.wrongPassphrase // the tag only checks out with the right key
            }
        }
        return try aesCTR(section, key: key, iv: iv)
    }

    /// AES-CTR with a full 128-bit big-endian counter, as OpenSSH uses it.
    static func aesCTR(_ data: [UInt8], key: [UInt8], iv: [UInt8]) throws -> [UInt8] {
        #if canImport(CommonCrypto)
        var ref: CCCryptorRef?
        var status = CCCryptorCreateWithMode(CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
                                             CCPadding(ccNoPadding), iv, key, key.count, nil, 0, 0,
                                             CCModeOptions(kCCModeOptionCTR_BE), &ref)
        guard status == kCCSuccess, let ref else { throw SSHKeyError.malformed }
        defer { CCCryptorRelease(ref) }
        var out = [UInt8](repeating: 0, count: data.count)
        var moved = 0
        status = CCCryptorUpdate(ref, data, data.count, &out, out.count, &moved)
        guard status == kCCSuccess, moved == data.count else { throw SSHKeyError.malformed }
        return out
        #else
        return Array(try AES._CTR.decrypt(data, using: SymmetricKey(data: key), nonce: try AES._CTR.Nonce(nonceBytes: iv)))
        #endif
    }

    private static let sha512Callback: tern_sha512_fn = { out, input, length in
        guard let out else { return }
        let digest: SHA512.Digest
        if let input, length > 0 {
            digest = SHA512.hash(data: UnsafeRawBufferPointer(start: input, count: Int(length)))
        } else {
            digest = SHA512.hash(data: Data())
        }
        digest.withUnsafeBytes { d in
            out.update(from: d.bindMemory(to: UInt8.self).baseAddress!, count: 64)
        }
    }
}
