// MARK: - CRC32

import Foundation

/// CRC-32 checksum calculator using the reflected polynomial `0xEDB88320` (matching zlib, PNG, and ZIP).
///
/// Cassettes store each file's CRC-32 so `sd-cli cassette pack` can detect unchanged directories without re-packing.
///
/// ```swift
/// var crc = CRC32()
/// crc.update(Array("123456789".utf8))
/// crc.value   // 0xCBF43926
/// ```
package struct CRC32: Sendable {
    /// Bytes that ``update(_:)`` takes at a time, each with a table of its own.
    private static let stride = 16

    /// Precomputed lookup tables of 256 remainders each, one after the other: the first for a byte, and each of the
    /// others for a byte with one more zero byte after it than in the table before.
    private static let tables: [UInt32] = {
        var tables = (0 ... 255).map { byte in
            var remainder = UInt32(byte)
            for _ in 0 ..< 8 {
                remainder = remainder & 1 == 1 ? (remainder >> 1) ^ 0xEDB8_8320 : remainder >> 1
            }
            return remainder
        }
        for index in 256 ..< stride * 256 {
            let previous = tables[index - 256]
            tables.append(tables[Int(previous & 0xFF)] ^ (previous >> 8))
        }
        return tables
    }()

    /// Inverted running CRC state.
    private var state: UInt32 = 0xFFFF_FFFF

    /// Creates a CRC-32 accumulator initialised to zero bytes.
    package init() {
    }

    /// Final CRC-32 checksum over all bytes fed so far.
    package var value: UInt32 {
        ~state
    }

    /// Returns the CRC-32 checksum of `bytes`.
    package static func checksum(of bytes: some ContiguousBytes) -> UInt32 {
        var crc = CRC32()
        crc.update(bytes)
        return crc.value
    }

    /// Feeds `bytes` into the CRC calculation, sixteen at a time (slicing-by-16), and the last ones one by one.
    package mutating func update(_ bytes: some ContiguousBytes) {
        state = Self.tables.withUnsafeBufferPointer { tables in
            bytes.withUnsafeBytes { [state] buffer in
                Self.update(state, with: buffer, tables: tables)
            }
        }
    }

    /// Returns `state` after `buffer`'s bytes.
    ///
    /// The loops are plain `while`s without functions of their own, so that they're also fast in debug builds, which
    /// `swift run sd-cli` makes.
    private static func update(
        _ state: UInt32,
        with buffer: UnsafeRawBufferPointer,
        tables: UnsafeBufferPointer<UInt32>
    ) -> UInt32 {
        guard let bytes = buffer.baseAddress, let table = tables.baseAddress else {
            return state
        }
        var state = state
        var offset = 0
        while buffer.count - offset >= stride {
            let a = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) ^ state
            let b = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self))
            let c = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 8, as: UInt32.self))
            let d = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 12, as: UInt32.self))
            // The first byte has the most bytes after it in the stride, so it takes the last table.
            state = table[15 * 256 + Int(a & 0xFF)] ^ table[14 * 256 + Int(a >> 8 & 0xFF)]
            state ^= table[13 * 256 + Int(a >> 16 & 0xFF)] ^ table[12 * 256 + Int(a >> 24)]
            state ^= table[11 * 256 + Int(b & 0xFF)] ^ table[10 * 256 + Int(b >> 8 & 0xFF)]
            state ^= table[9 * 256 + Int(b >> 16 & 0xFF)] ^ table[8 * 256 + Int(b >> 24)]
            state ^= table[7 * 256 + Int(c & 0xFF)] ^ table[6 * 256 + Int(c >> 8 & 0xFF)]
            state ^= table[5 * 256 + Int(c >> 16 & 0xFF)] ^ table[4 * 256 + Int(c >> 24)]
            state ^= table[3 * 256 + Int(d & 0xFF)] ^ table[2 * 256 + Int(d >> 8 & 0xFF)]
            state ^= table[256 + Int(d >> 16 & 0xFF)] ^ table[Int(d >> 24)]
            offset += stride
        }
        while offset < buffer.count {
            let byte = bytes.load(fromByteOffset: offset, as: UInt8.self)
            state = table[Int((state ^ UInt32(byte)) & 0xFF)] ^ (state >> 8)
            offset += 1
        }
        return state
    }
}
