import Foundation
import LZ4

// MARK: - LZ4

/// LZ4's block format, with LZ4's own library: a cassette's ``CassetteMethod/lz4`` entries.
///
/// Each entry is one block, compressed with LZ4's high-compression compressor, which spends time when the cassette is
/// packed and none when it's read: every level decompresses at the same speed. A block may refer to the cassette's
/// dictionary as if it came right before it.
package enum LZ4 {
    /// The longest dictionary that LZ4 uses, in bytes: its matches reach 64 KiB back.
    package static let dictionaryLimit = 1 << 16
    /// The longest content that LZ4 compresses in one block, in bytes.
    package static let inputLimit = Int(LZ4_MAX_INPUT_SIZE)

    /// The content of `block`, which must decompress to exactly `length` bytes with `dictionary`, or `nil` if it's
    /// damaged.
    ///
    /// LZ4 writes the content into memory that isn't cleared first, since it writes every byte, and the content keeps
    /// that memory without a copy.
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
