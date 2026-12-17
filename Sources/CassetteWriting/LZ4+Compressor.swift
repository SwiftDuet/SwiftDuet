import CassetteFormat
import Foundation
import LZ4

// MARK: - LZ4 + Compressor

package extension LZ4 {
    /// Maximum LZ4 HC compression level (yields the smallest blocks with zero decompression speed penalty).
    static let level = Int32(LZ4HC_CLEVEL_MAX)

    /// Reusable high-compression LZ4 encoder at ``LZ4/level``.
    final class Compressor {
        /// LZ4 HC stream state.
        private let stream: UnsafeMutablePointer<LZ4_streamHC_t>

        /// Allocates an LZ4 HC stream.
        package init() {
            guard let stream = LZ4_createStreamHC() else {
                fatalError("LZ4 can't allocate its state")
            }
            self.stream = stream
        }

        deinit {
            LZ4_freeStreamHC(stream)
        }

        /// Compresses `content` with an optional shared `dictionary` (up to ``LZ4/dictionaryLimit`` bytes), returning
        /// `nil` if `content` is empty, exceeds ``LZ4/inputLimit``, or does not shrink.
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
