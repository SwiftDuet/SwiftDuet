import Foundation
import LZ4

// MARK: - LZ4

/// LZ4 block decoder for ``CassetteMethod/lz4`` cassette entries.
///
/// Entries are high-compression LZ4 blocks (decompressing at full speed regardless of packing compression level) and
/// may back-reference the cassette's shared dictionary as a prefix.
package enum LZ4 {
    /// Maximum LZ4 dictionary window size in bytes (64 KiB).
    package static let dictionaryLimit = 1 << 16
    /// Maximum uncompressed block size accepted by LZ4.
    package static let inputLimit = Int(LZ4_MAX_INPUT_SIZE)

    /// Decompresses `block` into an exact `length`-byte `Data` buffer using `dictionary`, or returns `nil` on
    /// corruption.
    ///
    /// Allocates uninitialised output memory directly (since LZ4 overwrites every byte) and adopts it without copying.
    package static func decompress(
        _ block: UnsafeRawBufferPointer,
        length: Int,
        dictionary: UnsafeRawBufferPointer
    ) -> Data? {
        guard length > 0, length <= inputLimit, !block.isEmpty, block.count <= Int(Int32.max),
              dictionary.count <= dictionaryLimit else {
            return nil
        }
        let output = UnsafeMutableRawPointer.allocate(byteCount: length, alignment: 1)
        let decompressed = LZ4_decompress_safe_usingDict(
            block.baseAddress?.assumingMemoryBound(to: CChar.self),
            output.bindMemory(to: CChar.self, capacity: length),
            Int32(block.count),
            Int32(length),
            dictionary.baseAddress?.assumingMemoryBound(to: CChar.self),
            Int32(dictionary.count)
        )
        guard decompressed == length else {
            output.deallocate()
            return nil
        }
        return Data(bytesNoCopy: output, count: length, deallocator: .custom { bytes, _ in bytes.deallocate() })
    }
}
