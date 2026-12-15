import CassetteFormat
import Foundation
import LZ4

// MARK: - LZ4 + Compressor

package extension LZ4 {
    /// The level of compression: the highest, which gives the smallest blocks. Decompression is as fast at every level,
    /// so only packing pays for it.
    static let level = Int32(LZ4HC_CLEVEL_MAX)

    /// Compresses blocks at ``LZ4/level``, reusing its state from one block to the next.
    final class Compressor {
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
}
