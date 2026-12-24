// MARK: - Digest

/// Short digests that make identifiers for Windows, always the same for the same text. They aren't cryptographic.
public enum Digest {
    /// The 64-bit FNV-1a digest of `seed` followed by the UTF-8 bytes of `text`.
    public static func fnv1a(_ text: String, seed: UInt8) -> UInt64 {
        ([seed] + Array(text.utf8)).reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
    }

    /// `digest` in hexadecimal, 16 digits in upper case.
    public static func hex(_ digest: UInt64) -> String {
        let text = String(digest, radix: 16, uppercase: true)
        return String(repeating: "0", count: 16 - text.count) + text
    }
}
