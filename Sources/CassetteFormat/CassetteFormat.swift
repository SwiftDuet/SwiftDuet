import Foundation

// MARK: - CassetteFormat

/// The layout of a cassette: an archive of the files of a page, which an application can carry inside its executable.
///
/// A cassette is made of TLV records, each a tag, a length and a value. Integers are unsigned and big-endian.
///
/// A tag is a `u16`. Its bit 15 says how long the length is: a `u64` when it's set, a `u16` otherwise. Its bit 14 says
/// that the record is critical: a reader that doesn't know a critical tag refuses the cassette, and skips any other
/// that it doesn't know, by its length. So a record can be added without breaking the readers that came before, and one
/// that changes how a cassette is read stops them.
///
/// A cassette is three or four records, one after the other: ``CassetteTag/header``, an optional
/// ``CassetteTag/dictionary``, ``CassetteTag/table`` and ``CassetteTag/data``. Records that a reader doesn't know may
/// follow them.
///
/// | Record | Value |
/// |---|---|
/// | ``CassetteTag/header`` | records: ``CassetteTag/magic``, `CASSETTE` · ``CassetteTag/version``, `u16`, 1 ·
/// ``CassetteTag/tableLength``, `u64`, the length of the table's value |
/// | ``CassetteTag/dictionary`` | the bytes that every LZ4 entry may refer to, at most 64 KiB |
/// | ``CassetteTag/table`` | an ``CassetteTag/entry`` record for each file, sorted by the bytes of their paths |
/// | ``CassetteTag/entry`` | records: ``CassetteTag/path``, UTF-8 · ``CassetteTag/mimeType``, ASCII ·
/// ``CassetteTag/method``, `u8` · ``CassetteTag/offset``, `u64` · ``CassetteTag/storedLength``, `u64` ·
/// ``CassetteTag/length``, `u64` · ``CassetteTag/checksum``, `u32`, the CRC-32 of the file |
/// | ``CassetteTag/data`` | the files' content, one after the other, in the order of the table |
///
/// Inside a record, the records may come in any order, and none twice. A record that a reader knows belongs only in its
/// ``CassetteTag/parent``: anywhere else, it makes the cassette malformed, critical or not. An entry's offset counts
/// from the first byte of the data record's value, right after the table and the data record's own tag and length. Each
/// entry's content starts at or after the end of the entry before it, and ends within the data.
///
/// No two entries have the same path. A path is relative, with `/` between its components, in Unicode's normalisation
/// form C, with no empty component, `.` or `..`, and no `\` or NUL. A MIME type, such as
/// `text/javascript` or `text/html; charset=iso-8859-1`, is printable ASCII and not empty.
///
/// Each entry's CRC-32 is that of the file's original content, before any compression. With the paths, the lengths and
/// the MIME types, it tells `sd-cli cassette pack` that a cassette already holds a directory's files, so that it leaves
/// the cassette as it is, and the compiler doesn't embed it again. A reader doesn't check it, neither when it opens a
/// cassette, which would mean reading every file, nor when it reads one; `sd-cli cassette unpack` checks every file's.
///
/// An entry is stored as it is, with ``CassetteMethod/stored``, or compressed into one LZ4 block, with
/// ``CassetteMethod/lz4``. Every LZ4 block refers to the same dictionary, if the cassette has one, so that the many
/// small files of a page compress well.
package enum CassetteFormat {
    /// The magic, the value of the header's ``CassetteTag/magic`` record: `CASSETTE`.
    package static let magic = Array("CASSETTE".utf8)
    /// The version that this code reads and writes.
    package static let version: UInt16 = 1
    /// The extension of a cassette's file name, without the dot.
    package static let fileExtension = "cassette"

    /// Whether a record with `tag` has a `u64` length, rather than a `u16`: its bit 15.
    package static func hasLongLength(_ tag: UInt16) -> Bool {
        tag & 0x8000 != 0
    }

    /// Whether a record with `tag` is critical, so that a reader that doesn't know it refuses the cassette: its bit 14.
    package static func isCritical(_ tag: UInt16) -> Bool {
        tag & 0x4000 != 0
    }

    /// Whether `path` can be an entry's path: relative, with `/` between its components, in normalisation form C, with
    /// no empty component, `.` or `..`, and no `\` or NUL.
    ///
    /// The bytes are read once; only a path with bytes outside ASCII, which is always in normalisation form C, is
    /// normalised to compare.
    package static func isValidPath(_ path: String) -> Bool {
        /// Whether a component of `length` bytes, `dots` of them dots, is neither empty, `.` nor `..`.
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

    /// Whether `type` can be an entry's MIME type: printable ASCII, not empty, and short enough for its record.
    package static func isValidMIMEType(_ type: String) -> Bool {
        !type.isEmpty && type.utf8.count <= Int(UInt16.max) && type.utf8.allSatisfy { (0x20 ... 0x7E).contains($0) }
    }

    /// Whether `lhs` comes before `rhs` in a cassette's table: in the order of their bytes.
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

/// The tags of a cassette's records. Bit 15 of a tag means a `u64` length, and bit 14 a critical record.
package enum CassetteTag: UInt16, Sendable, CaseIterable {
    // The cassette's records.

    /// The header: records that describe the cassette. Critical; a `u16` length.
    case header = 0x4001
    /// The table: an ``entry`` record for each file. Critical; a `u64` length.
    case table = 0xC002
    /// The files' content. Critical; a `u64` length.
    case data = 0xC003
    /// The dictionary of the LZ4 entries, between the header and the table; optional. Critical; a `u64` length.
    case dictionary = 0xC004

    // The header's records.

    /// The magic, `CASSETTE`, in ASCII. Critical.
    case magic = 0x4101
    /// The format's version, a `u16`: 1. Critical.
    case version = 0x4102
    /// The length of the table record's value, a `u64`. Critical.
    case tableLength = 0x4103

    // The table's records.

    /// A file: the records that describe it. Critical.
    case entry = 0x4201

    // An entry's records.

    /// The file's path, in UTF-8. Critical.
    case path = 0x4301
    /// The file's MIME type, in ASCII. Critical.
    case mimeType = 0x4302
    /// How the content is stored, a `u8`, a ``CassetteMethod``. Critical.
    case method = 0x4303
    /// The offset of the stored content in the data, a `u64`. Critical.
    case offset = 0x4304
    /// The length of the stored content, a `u64`. Critical.
    case storedLength = 0x4305
    /// The file's original length, a `u64`. Critical.
    case length = 0x4306
    /// The CRC-32 of the file's original content, a `u32`. Not critical: a reader needn't know it.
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

/// How an entry's content is stored.
package enum CassetteMethod: UInt8, Sendable {
    /// As it is, without compression: the stored length is the length.
    case stored = 0
    /// In one LZ4 block, which may refer to the cassette's dictionary.
    case lz4 = 1
}

// MARK: - CassetteEntry

/// A file in a cassette.
package struct CassetteEntry: Hashable, Sendable {
    /// The file's path, such as `assets/app.js`.
    package let path: String
    /// The file's MIME type, such as `text/javascript`.
    package let mimeType: String
    /// How the content is stored.
    package let method: CassetteMethod
    /// The bytes of the cassette that hold the content.
    package let storedRange: Range<Int>
    /// The CRC-32 of the file's original content.
    package let checksum: UInt32
    /// The length of the file, in bytes.
    package let length: Int

    /// Creates an entry with the given path, MIME type, method, stored content, length and CRC-32.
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

/// Why a cassette can't be read or written.
package struct CassetteFormatError: Error, Hashable, CustomStringConvertible {
    /// What kind of problem it is.
    package enum Kind: Hashable, Sendable {
        /// The data isn't a cassette, or it's damaged.
        case malformed
        /// The cassette uses something that this version doesn't know, such as a compression method.
        case unsupported
        /// The files to pack, or the place to write them, have a problem.
        case files
    }

    /// What kind of problem it is.
    package let kind: Kind
    /// The problem, in a sentence without a full stop.
    package let message: String

    /// Creates an error of the given kind with a message.
    package init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }

    /// The message.
    package var description: String {
        message
    }
}
