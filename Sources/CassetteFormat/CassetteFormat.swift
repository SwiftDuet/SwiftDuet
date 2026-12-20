import Foundation

// MARK: - CassetteFormat

/// Binary cassette archive layout: a compact, extensible TLV container for page assets embedded in an executable.
///
/// Records use big-endian unsigned TLV encoding: each tag is `u16`, where bit 15 selects `u64` length (`0` → `u16`),
/// and bit 14 marks critical records (unknown critical tags are rejected; unknown non-critical tags are skipped by
/// length for forward compatibility).
///
/// A cassette consists of ``CassetteTag/header``, an optional ``CassetteTag/dictionary``, ``CassetteTag/table``, and
/// ``CassetteTag/data`` (optionally followed by unknown extension records):
///
/// | Record | Payload |
/// |---|---|
/// | ``CassetteTag/header`` | nested tags: ``CassetteTag/magic`` (`CASSETTE`) · ``CassetteTag/version`` (`u16`, `1`) ·
/// ``CassetteTag/tableLength`` (`u64` length of table value) |
/// | ``CassetteTag/dictionary`` | shared LZ4 dictionary bytes (at most 64 KiB) |
/// | ``CassetteTag/table`` | ``CassetteTag/entry`` records sorted lexicographically by path UTF-8 bytes |
/// | ``CassetteTag/entry`` | nested tags: ``CassetteTag/path`` (UTF-8) · ``CassetteTag/mimeType`` (ASCII) ·
/// ``CassetteTag/method`` (`u8`) · ``CassetteTag/offset`` (`u64`) · ``CassetteTag/storedLength`` (`u64`) ·
/// ``CassetteTag/length`` (`u64`) · ``CassetteTag/checksum`` (`u32` CRC-32) |
/// | ``CassetteTag/data`` | concatenated entry payloads matching table order |
///
/// Inside a record, the records may come in any order, and none twice. A record that a reader knows belongs only in its
/// ``CassetteTag/parent``: anywhere else, it makes the cassette malformed, critical or not. An entry's offset counts
/// from the first byte of the data record's value, right after the table and the data record's own tag and length. Each
/// entry's content starts at or after the end of the entry before it, and ends within the data.
///
/// Paths are unique, relative, NFC-normalised, `/` separated, and free of empty segments, `.`, `..`, `\`, and NUL. MIME
/// types are non-empty printable ASCII (e.g. `text/javascript`, `text/html; charset=iso-8859-1`).
///
/// Entry CRC-32 checksums cover uncompressed file bytes, letting `sd-cli cassette pack` skip rebuilding unchanged
/// cassettes; readers validate CRC-32 during extraction (`sd-cli cassette unpack`) rather than on open/read.
///
/// Entries are either uncompressed (``CassetteMethod/stored``) or single-block LZ4 (``CassetteMethod/lz4``) sharing the
/// optional dictionary.
package enum CassetteFormat {
    /// Magic header bytes (`CASSETTE`).
    package static let magic = Array("CASSETTE".utf8)
    /// Format version supported by this implementation (`1`).
    package static let version: UInt16 = 1
    /// Cassette file extension without leading dot.
    package static let fileExtension = "cassette"

    /// Returns whether `tag` encodes a `u64` length (bit 15) rather than `u16`.
    package static func hasLongLength(_ tag: UInt16) -> Bool {
        tag & 0x8000 != 0
    }

    /// Returns whether `tag` is critical (bit 14), requiring unknown tags to be rejected rather than skipped.
    package static func isCritical(_ tag: UInt16) -> Bool {
        tag & 0x4000 != 0
    }

    /// Returns whether `path` is valid for a cassette entry: relative, `/`-separated, NFC-normalised, and free of empty
    /// components, `.`, `..`, `\`, and NUL.
    ///
    /// Fast-paths pure ASCII inputs in a single scan and only normalises strings containing non-ASCII bytes.
    package static func isValidPath(_ path: String) -> Bool {
        /// Returns whether a path component of `length` bytes (`dots` of which are `.`) is neither empty, `.`, nor
        /// `..`.
        func isValidComponent(length: Int, dots: Int) -> Bool {
            length > 0 && !(length <= 2 && dots == length)
        }
        var isASCII = true
        var length = 0
        var dots = 0
        for byte in path.utf8 {
            switch byte {
            case UInt8(ascii: "/"):
                guard isValidComponent(length: length, dots: dots) else {
                    return false
                }
                length = 0
                dots = 0
                continue
            case UInt8(ascii: "\\"), 0:
                return false
            case UInt8(ascii: "."):
                dots += 1
            case 0x80...:
                isASCII = false
            default:
                break
            }
            length += 1
        }
        guard isValidComponent(length: length, dots: dots) else {
            return false
        }
        return isASCII || path.precomposedStringWithCanonicalMapping.utf8.elementsEqual(path.utf8)
    }

    /// Returns whether `type` is a valid non-empty printable ASCII MIME type fitting within a `u16` TLV payload.
    package static func isValidMIMEType(_ type: String) -> Bool {
        !type.isEmpty && type.utf8.count <= Int(UInt16.max) && type.utf8.allSatisfy { (0x20 ... 0x7E).contains($0) }
    }

    /// Returns whether `lhs` precedes `rhs` in cassette table order (lexicographical UTF-8 byte comparison).
    package static func precedes(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.lexicographicallyPrecedes(rhs.utf8)
    }
}

// MARK: - CassettePaths

/// The paths of a cassette's files, given in the table's order, to find one that another's file would need as a
/// directory, such as `a/b` after `a`.
///
/// A path always comes before the paths that start with it and a `/`, so comparing each path's directories with the
/// paths before it finds every such pair.
package struct CassettePaths {
    /// The paths given so far.
    private var paths: Set<Substring> = []

    /// Creates an empty set of paths.
    package init() {
    }

    /// Adds `path`, a valid path that comes after every path added before, and returns the one of those that is one of
    /// its directories, or `nil` if there's none.
    package mutating func insert(_ path: String) -> String? {
        var index = path.utf8.startIndex
        while let slash = path.utf8[index...].firstIndex(of: UInt8(ascii: "/")) {
            let directory = path[..<slash]
            if paths.contains(directory) {
                return String(directory)
            }
            index = path.utf8.index(after: slash)
        }
        paths.insert(Substring(path))
        return nil
    }
}

// MARK: - CassetteTag

/// TLV record tags in a cassette (bit 15 indicates `u64` length; bit 14 marks critical records).
package enum CassetteTag: UInt16, Sendable, CaseIterable {
    // Top-level records.

    /// Cassette metadata header (critical; `u16` length).
    case header = 0x4001
    /// File entry table (critical; `u64` length).
    case table = 0xC002
    /// Concatenated file payloads (critical; `u64` length).
    case data = 0xC003
    /// Optional shared LZ4 dictionary between header and table (critical; `u64` length).
    case dictionary = 0xC004

    // Header sub-records.

    /// ASCII magic bytes `CASSETTE` (critical).
    case magic = 0x4101
    /// Format version `u16` (currently `1`; critical).
    case version = 0x4102
    /// Length of the table payload (`u64`; critical).
    case tableLength = 0x4103

    // Table sub-records.

    /// Individual file entry container (critical).
    case entry = 0x4201

    // Entry sub-records.

    /// Entry path in UTF-8 (critical).
    case path = 0x4301
    /// Entry MIME type in ASCII (critical).
    case mimeType = 0x4302
    /// Entry storage method `u8` matching ``CassetteMethod`` (critical).
    case method = 0x4303
    /// Entry payload offset inside the data payload (`u64`; critical).
    case offset = 0x4304
    /// Compressed/stored payload length (`u64`; critical).
    case storedLength = 0x4305
    /// Original uncompressed length (`u64`; critical).
    case length = 0x4306
    /// CRC-32 checksum of the original uncompressed file (`u32`; non-critical).
    case checksum = 0x0307

    /// The record that a record with this tag goes in: `nil` for the cassette's own records. A known record anywhere
    /// else makes the cassette malformed, critical or not.
    package var parent: CassetteTag? {
        switch self {
        case .header, .table, .data, .dictionary: nil
        case .magic, .version, .tableLength: .header
        case .entry: .table
        case .path, .mimeType, .method, .offset, .storedLength, .length, .checksum: .entry
        }
    }
}

// MARK: - CassetteMethod

/// Storage compression method for a cassette entry.
package enum CassetteMethod: UInt8, Sendable {
    /// Stored uncompressed (`storedLength == length`).
    case stored = 0
    /// Stored as a single LZ4 block (optionally referencing the shared dictionary).
    case lz4 = 1
}

// MARK: - CassetteEntry

/// Metadata record for a file stored inside a cassette.
package struct CassetteEntry: Hashable, Sendable {
    /// Relative entry path (such as `assets/app.js`).
    package let path: String
    /// Recorded MIME type (such as `text/javascript`).
    package let mimeType: String
    /// Storage compression method.
    package let method: CassetteMethod
    /// Byte slice within the cassette buffer containing the stored payload.
    package let storedRange: Range<Int>
    /// CRC-32 checksum of the uncompressed content.
    package let checksum: UInt32
    /// Uncompressed file length in bytes.
    package let length: Int

    /// Creates a cassette entry record.
    package init(
        path: String,
        mimeType: String,
        method: CassetteMethod,
        storedRange: Range<Int>,
        length: Int,
        checksum: UInt32
    ) {
        self.checksum = checksum
        self.path = path
        self.mimeType = mimeType
        self.method = method
        self.storedRange = storedRange
        self.length = length
    }
}

// MARK: - CassetteFormatError

/// Error thrown by low-level cassette reading, writing, or extraction.
package struct CassetteFormatError: Error, Hashable, CustomStringConvertible {
    /// Error category.
    package enum Kind: Hashable, Sendable {
        /// Data is truncated, corrupted, or not a valid cassette.
        case malformed
        /// Cassette uses features unsupported by this version (such as unknown critical tags or compression).
        case unsupported
        /// Filesystem I/O failure while reading source files or writing outputs.
        case files
    }

    /// Error category.
    package let kind: Kind
    /// Error message formatted without a trailing full stop.
    package let message: String

    /// Creates a cassette format error.
    package init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }

    /// Creates a ``Kind/files`` error that says `problem` and why, from what `error` says, unless `error` is already a
    /// ``CassetteFormatError``, which stays as it is.
    package init(_ problem: String, from error: any Error) {
        self = error as? CassetteFormatError ?? .init(.files, "\(problem): \(error.localizedDescription)")
    }

    /// Human-readable description matching ``message``.
    package var description: String {
        message
    }
}
