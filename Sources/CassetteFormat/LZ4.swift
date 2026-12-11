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
    /// The level of compression: the highest, which gives the smallest blocks. Decompression is as fast at every level,
    /// so only packing pays for it.
    package static let level = Int32(LZ4HC_CLEVEL_MAX)

    /// Compresses blocks at ``LZ4/level``, reusing its state from one block to the next.
    package final class Compressor {
        /// LZ4's state.
        private let stream: UnsafeMutablePointer<LZ4_streamHC_t>

        /// Creates a compressor.
        package init() {
            guard let stream = LZ4_createStreamHC() else {
                fatalError("LZ4 can't allocate its state")
            }
            self.stream = stream
        }

        deinit {
            LZ4_freeStreamHC(stream)
        }

        /// The block of `content`, which may refer to `dictionary`, of at most ``LZ4/dictionaryLimit`` bytes, or
        /// `nil` if it wouldn't be shorter than `content`, or `content` is empty or longer than ``LZ4/inputLimit``.
        package func compress(_ content: Data, dictionary: Data = Data()) -> Data? {
            precondition(dictionary.count <= LZ4.dictionaryLimit)
            guard !content.isEmpty, content.count <= LZ4.inputLimit else {
                return nil
            }
            // A block that isn't shorter than the content is stored instead, so its bound is the content's length.
            var block = Data(count: content.count - 1)
            guard !block.isEmpty else {
                return nil
            }
            let length = dictionary.withUnsafeBytes { dictionary in
                content.withUnsafeBytes { input in
                    block.withUnsafeMutableBytes { output in
                        LZ4_resetStreamHC_fast(stream, LZ4.level)
                        if let base = dictionary.baseAddress, !dictionary.isEmpty {
                            LZ4_loadDictHC(stream, base.assumingMemoryBound(to: CChar.self), Int32(dictionary.count))
                        }
                        return LZ4_compress_HC_continue(
                            stream,
                            input.baseAddress?.assumingMemoryBound(to: CChar.self),
                            output.baseAddress?.assumingMemoryBound(to: CChar.self),
                            Int32(input.count),
                            Int32(output.count)
                        )
                    }
                }
            }
            guard length > 0 else {
                return nil
            }
            block.count = Int(length)
            return block
        }
    }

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
