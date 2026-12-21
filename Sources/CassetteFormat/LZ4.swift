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

    /// Decompresses `block`, which has `length` bytes decompressed, or only its first `end` bytes, into a `Data` buffer
    /// of exactly that size using `dictionary`, or returns `nil` on corruption.
    ///
    /// Allocates uninitialised output memory directly (since LZ4 overwrites every byte) and adopts it without copying.
    package static func decompress(
        _ block: UnsafeRawBufferPointer,
        length: Int,
        upTo end: Int? = nil,
        dictionary: UnsafeRawBufferPointer
    ) -> Data? {
        guard length > 0, length <= inputLimit, !block.isEmpty, block.count <= Int(Int32.max),
              dictionary.count <= dictionaryLimit else {
            return nil
        }
        let count = end ?? length
        guard count > 0, count <= length else {
            return nil
        }
        let output = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 1)
        let input = block.baseAddress?.assumingMemoryBound(to: CChar.self)
        let characters = output.bindMemory(to: CChar.self, capacity: count)
        let prefix = dictionary.baseAddress?.assumingMemoryBound(to: CChar.self)
        // The whole content is decompressed by the function that also checks that the block ends with it.
        let decompressed = count == length
            ? LZ4_decompress_safe_usingDict(
                input,
                characters,
                Int32(block.count),
                Int32(count),
                prefix,
                Int32(dictionary.count)
            )
            : LZ4_decompress_safe_partial_usingDict(
                input,
                characters,
                Int32(block.count),
                Int32(count),
                Int32(count),
                prefix,
                Int32(dictionary.count)
            )
        guard decompressed == count else {
            output.deallocate()
            return nil
        }
        return Data(bytesNoCopy: output, count: count, deallocator: .custom { bytes, _ in bytes.deallocate() })
    }
}
