// MARK: - CRC32

/// The CRC-32 of a sequence of bytes, as zlib, PNG and ZIP compute it: the reflected polynomial `0xEDB88320`.
///
/// A cassette records the CRC-32 of each of its files, so that `sd-cli cassette pack` can tell that a cassette already
/// holds the files of a directory, and leave it as it is.
///
/// ```swift
/// var crc = CRC32()
/// crc.update(Array("123456789".utf8))
/// crc.value   // 0xCBF43926
/// ```
package struct CRC32: Sendable {
    /// The remainder of each byte, the table of the usual algorithm.
    private static let table: [UInt32] = (0 ... 255).map { byte in
        var remainder = UInt32(byte)
        for _ in 0 ..< 8 {
            remainder = remainder & 1 == 1 ? (remainder >> 1) ^ 0xEDB8_8320 : remainder >> 1
        }
        return remainder
    }

    /// The running remainder, inverted.
    private var state: UInt32 = 0xFFFF_FFFF

    /// Creates the CRC-32 of no bytes, 0.
    package init() {
    }

    /// The CRC-32 of the bytes so far.
    package var value: UInt32 {
        ~state
    }

    /// Adds `bytes` to the bytes so far.
    package mutating func update(_ bytes: some Sequence<UInt8>) {
        let table = Self.table
        var state = state
        for byte in bytes {
            state = table[Int((state ^ UInt32(byte)) & 0xFF)] ^ (state >> 8)
        }
        self.state = state
    }

    /// Adds `bytes` to the bytes so far, read in place.
    package mutating func update(_ bytes: UnsafeRawBufferPointer) {
        let table = Self.table
        var state = state
        for byte in bytes {
            state = table[Int((state ^ UInt32(byte)) & 0xFF)] ^ (state >> 8)
        }
        self.state = state
    }
}
