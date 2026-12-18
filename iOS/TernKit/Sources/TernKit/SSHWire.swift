import Foundation

/// Minimal reader/writer for the SSH binary encoding (RFC 4251 §5).
/// Only what key import/export needs — not a general packet codec.
struct SSHWireReader {
    private let bytes: [UInt8]
    private(set) var index = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var isAtEnd: Bool { index >= bytes.count }
    var remaining: Int { bytes.count - index }

    mutating func readBytes(_ count: Int) throws -> [UInt8] {
        guard count >= 0, count <= remaining else { throw SSHKeyError.malformed }
        defer { index += count }
        return Array(bytes[index..<index + count])
    }

    mutating func readUInt32() throws -> UInt32 {
        let b = try readBytes(4)
        return b.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    mutating func readString() throws -> [UInt8] {
        try readBytes(Int(try readUInt32()))
    }

    mutating func readUTF8() throws -> String {
        guard let s = String(bytes: try readString(), encoding: .utf8) else { throw SSHKeyError.malformed }
        return s
    }
}

struct SSHWireWriter {
    private(set) var bytes: [UInt8] = []

    mutating func write(_ value: UInt32) {
        bytes += [UInt8(value >> 24 & 0xff), UInt8(value >> 16 & 0xff), UInt8(value >> 8 & 0xff), UInt8(value & 0xff)]
    }

    mutating func writeRaw(_ raw: [UInt8]) { bytes += raw }

    mutating func writeString(_ raw: [UInt8]) {
        write(UInt32(raw.count))
        bytes += raw
    }

    mutating func writeString(_ s: String) { writeString(Array(s.utf8)) }

    /// Unsigned big-endian magnitude → SSH mpint.
    mutating func writeMPInt(_ magnitude: [UInt8]) {
        var m = Array(magnitude.drop(while: { $0 == 0 }))
        if let first = m.first, first & 0x80 != 0 { m.insert(0, at: 0) }
        writeString(m)
    }
}

extension Array where Element == UInt8 {
    /// Left-pads or strips leading zero bytes to an exact width (for mpint → fixed scalar).
    func fixedWidth(_ width: Int) throws -> [UInt8] {
        let trimmed = Array(drop(while: { $0 == 0 }))
        guard trimmed.count <= width else { throw SSHKeyError.malformed }
        return [UInt8](repeating: 0, count: width - trimmed.count) + trimmed
    }
}
