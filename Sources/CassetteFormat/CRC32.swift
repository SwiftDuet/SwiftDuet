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
    /// Precomputed byte lookup table.
    private static let table: [UInt32] = (0 ... 255).map { byte in
        var remainder = UInt32(byte)
        for _ in 0 ..< 8 {
            remainder = remainder & 1 == 1 ? (remainder >> 1) ^ 0xEDB8_8320 : remainder >> 1
        }
        return remainder
    }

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

    /// Feeds `bytes` into the CRC calculation.
    package mutating func update(_ bytes: some ContiguousBytes) {
        let table = Self.table
        state = bytes.withUnsafeBytes { [state] buffer in
            var state = state
            for byte in buffer {
                state = table[Int((state ^ UInt32(byte)) & 0xFF)] ^ (state >> 8)
            }
            return state
        }
    }
}
