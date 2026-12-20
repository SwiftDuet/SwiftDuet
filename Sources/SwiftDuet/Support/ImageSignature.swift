import Foundation

// MARK: - ImageSignature

/// Recognises an image's format from its first bytes, for an image that comes without a type, such as one that
/// Chromium drags as `application/octet-stream` on Linux.
enum ImageSignature {
    /// Returns the MIME type of the PNG, JPEG, GIF, WebP or BMP image in `data`, or `nil` if it's none of them.
    static func mimeType(of data: Data) -> String? {
        let bytes = [UInt8](data.prefix(12))
        func starts(with prefix: [UInt8], at offset: Int = 0) -> Bool {
            bytes.count >= offset + prefix.count && Array(bytes[offset ..< offset + prefix.count]) == prefix
        }
        if starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            return "image/png"
        }
        if starts(with: [0xFF, 0xD8, 0xFF]) {
            return "image/jpeg"
        }
        if starts(with: Array("GIF87a".utf8)) || starts(with: Array("GIF89a".utf8)) {
            return "image/gif"
        }
        if starts(with: Array("RIFF".utf8)), starts(with: Array("WEBP".utf8), at: 8) {
            return "image/webp"
        }
        if starts(with: Array("BM".utf8)), bytes.count >= 6 {
            return "image/bmp"
        }
        return nil
    }
}
