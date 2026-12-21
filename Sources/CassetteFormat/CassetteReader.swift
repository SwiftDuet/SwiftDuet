import Foundation

// MARK: - CassetteReader

/// The parsed and validated table of contents of a cassette.
///
/// Parsing validates every record upfront so that a damaged cassette is rejected immediately rather than producing
/// incorrect responses later: it checks that all records fit within their parents, that the magic bytes, version, and
/// table length are valid, that every entry's path and MIME type are valid and properly ordered, and that every entry's
/// payload lies within the data after the preceding entry. File payloads themselves are not read; data records are
/// skipped by length. A damaged LZ4 block is detected only during decompression, and only if LZ4 fails to decompress it
/// to the entry's expected length; CRC-32 checksums are not verified on read.
package struct CassetteReader: Sendable {
    /// The entries in table order, sorted lexicographically by their UTF-8 path bytes.
    ///
    /// Byte ranges are relative to the start of the data passed to ``init(_:)``.
    package let entries: [CassetteEntry]
    /// The byte range of the LZ4 dictionary relative to the start of the data passed to ``init(_:)``, or an empty range
    /// if the cassette has no dictionary.
    package let dictionary: Range<Int>

    /// Reads and validates the cassette table from `data`.
    ///
    /// - Parameter data: The cassette bytes, such as data embedded in an executable or a memory-mapped file.
    /// - Throws: ``CassetteFormatError`` if the data is not a valid cassette supported by this version.
    package init(_ data: Data) throws {
        (entries, dictionary) = try data.withUnsafeBytes { buffer in
            try Self.read(buffer)
        }
    }

    /// Reads and validates the records in `buffer`, returning the parsed entries and the dictionary byte range.
    private static func read(
        _ buffer: UnsafeRawBufferPointer
    ) throws -> (entries: [CassetteEntry], dictionary: Range<Int>) {
        var cursor = Cursor(buffer: buffer)

        // The header comes first, with the magic, so that anything else is told apart at once.
        guard let first = try? cursor.record(), first.tag == CassetteTag.header.rawValue else {
            throw CassetteFormatError(.malformed, "the data isn't a cassette")
        }
        let header = try fields(of: first, .header, in: buffer, named: "the header")
        guard let magic = header[.magic], buffer[magic].elementsEqual(CassetteFormat.magic) else {
            throw CassetteFormatError(.malformed, "the data isn't a cassette")
        }
        let version = try integer(UInt16.self, header, .version, in: buffer, named: "the header")
        guard version == CassetteFormat.version else {
            throw CassetteFormatError(.unsupported, "the cassette has version \(version), but only 1 can be read")
        }
        let tableLength = try integer(UInt64.self, header, .tableLength, in: buffer, named: "the header")

        // The dictionary, if there's one, and the table, of the length that the header says.
        var table = try cursor.record()
        var dictionary = buffer.count ..< buffer.count
        if table.tag == CassetteTag.dictionary.rawValue {
            guard table.value.count <= LZ4.dictionaryLimit else {
                throw CassetteFormatError(
                    .malformed,
                    "the dictionary has \(table.value.count) bytes, more than the \(LZ4.dictionaryLimit) that LZ4 uses"
                )
            }
            dictionary = table.value
            table = try cursor.record()
        }
        guard table.tag == CassetteTag.table.rawValue else {
            throw CassetteFormatError(.malformed, "the table doesn't follow the header")
        }
        guard UInt64(table.value.count) == tableLength else {
            throw CassetteFormatError(
                .malformed,
                "the table has \(table.value.count) bytes, but the header says \(tableLength)"
            )
        }
        var pending: [Pending] = []
        var paths = CassettePaths()
        var tableCursor = Cursor(buffer: buffer, range: table.value)
        while !tableCursor.isAtEnd {
            let record = try tableCursor.record()
            guard record.tag == CassetteTag.entry.rawValue else {
                try skip(record, in: "the table")
                continue
            }
            let entry = try self.entry(record, in: buffer, number: pending.count + 1)
            // The bytes of the paths are those of the strings, compared as `CassetteFormat.precedes` compares them.
            if let previous = pending.last,
               !buffer[previous.pathBytes].lexicographicallyPrecedes(buffer[entry.pathBytes]) {
                throw CassetteFormatError(.malformed, "the entries \(previous.path) and \(entry.path) are out of order")
            }
            if let file = paths.insert(entry.path) {
                throw CassetteFormatError(.malformed, "the entry \(entry.path) is inside \(file), which is a file")
            }
            pending.append(entry)
        }

        // The data, skipped by its length, and then only records that this version doesn't know.
        let data = try cursor.record()
        guard data.tag == CassetteTag.data.rawValue else {
            throw CassetteFormatError(.malformed, "the data doesn't follow the table")
        }
        while !cursor.isAtEnd {
            let record = try cursor.record()
            if let tag = CassetteTag(rawValue: record.tag), tag.parent == nil {
                throw CassetteFormatError(.malformed, "the cassette has a second \(tag) record")
            }
            try skip(record, in: "the cassette")
        }

        var entries: [CassetteEntry] = []
        entries.reserveCapacity(pending.count)
        var contentStart = 0
        for entry in pending {
            guard entry.offset >= contentStart, entry.stored <= data.value.count - entry.offset else {
                throw CassetteFormatError(.malformed, "the content of \(entry.path) is outside its place in the data")
            }
            switch entry.method {
            case .stored:
                guard entry.stored == entry.length else {
                    throw CassetteFormatError(.malformed, "the entry \(entry.path) is stored with another length")
                }
            case .lz4:
                guard entry.stored > 0, entry.stored <= Int(Int32.max), entry.length > 0,
                      entry.length <= LZ4.inputLimit else {
                    throw CassetteFormatError(
                        .malformed,
                        "the entry \(entry.path) has lengths that an LZ4 block can't have"
                    )
                }
            }
            let start = data.value.lowerBound + entry.offset
            entries.append(CassetteEntry(
                path: entry.path,
                mimeType: entry.mimeType,
                method: entry.method,
                storedRange: start ..< start + entry.stored,
                length: entry.length,
                checksum: entry.checksum
            ))
            contentStart = entry.offset + entry.stored
        }
        return (entries, dictionary)
    }

    /// An entry parsed from the table before its payload is validated against the cassette data.
    private struct Pending {
        let path: String
        /// The byte range of the path within the entire buffer.
        let pathBytes: Range<Int>
        let mimeType: String
        let method: CassetteMethod
        let offset: Int
        let stored: Int
        let length: Int
        let checksum: UInt32
    }

    /// Reads the entry `record`, the `number`th of the table.
    private static func entry(_ record: Record, in buffer: UnsafeRawBufferPointer, number: Int) throws -> Pending {
        let fields = try fields(of: record, .entry, in: buffer, named: "the entry \(number)")
        guard let pathRange = fields[.path], let path = string(buffer[pathRange]),
              CassetteFormat.isValidPath(path) else {
            throw CassetteFormatError(.malformed, "entry \(number) has no path, or an invalid one")
        }
        guard let mimeRange = fields[.mimeType], let mimeType = string(buffer[mimeRange]),
              CassetteFormat.isValidMIMEType(mimeType) else {
            throw CassetteFormatError(.malformed, "the entry \(path) has no MIME type, or an invalid one")
        }
        let methodByte = try integer(UInt8.self, fields, .method, in: buffer, named: "the entry \(path)")
        guard let method = CassetteMethod(rawValue: methodByte) else {
            throw CassetteFormatError(
                .unsupported,
                "the entry \(path) uses the method \(methodByte), which this version doesn't know"
            )
        }
        return try Pending(
            path: path,
            pathBytes: pathRange,
            mimeType: mimeType,
            method: method,
            offset: int(integer(UInt64.self, fields, .offset, in: buffer, named: "the entry \(path)")),
            stored: int(integer(UInt64.self, fields, .storedLength, in: buffer, named: "the entry \(path)")),
            length: int(integer(UInt64.self, fields, .length, in: buffer, named: "the entry \(path)")),
            checksum: integer(UInt32.self, fields, .checksum, in: buffer, named: "the entry \(path)")
        )
    }

    /// Decodes a UTF-8 string from `bytes`, or returns `nil` if the bytes are not valid UTF-8.
    private static func string(_ bytes: Slice<UnsafeRawBufferPointer>) -> String? {
        let string = String(decoding: bytes, as: UTF8.self)
        // Decoding replaces what isn't valid UTF-8, so the string has other bytes.
        return string.utf8.elementsEqual(bytes) ? string : nil
    }

    /// The records inside `record`, whose tag is `parent`, by tag, each once. Unknown records are skipped, unless
    /// they're critical; known records of another parent are refused. `name` is made only for a message.
    private static func fields(
        of record: Record,
        _ parent: CassetteTag,
        in buffer: UnsafeRawBufferPointer,
        named name: @autoclosure () -> String
    ) throws -> Fields {
        var fields = Fields()
        var cursor = Cursor(buffer: buffer, range: record.value)
        while !cursor.isAtEnd {
            let field = try cursor.record()
            guard let tag = CassetteTag(rawValue: field.tag), tag.parent == parent else {
                try skip(field, in: name())
                continue
            }
            guard fields.insert(field.value, for: tag) else {
                throw CassetteFormatError(.malformed, "\(name()) has two \(Self.name(of: tag.rawValue)) records")
            }
        }
        return fields
    }

    /// Reads the fixed-width integer for `tag` from `fields`, requiring it to be present and match the type's exact
    /// size. `name` is evaluated only for error messages.
    private static func integer<T: FixedWidthInteger>(
        _ type: T.Type,
        _ fields: Fields,
        _ tag: CassetteTag,
        in buffer: UnsafeRawBufferPointer,
        named name: @autoclosure () -> String
    ) throws -> T {
        guard let range = fields[tag] else {
            throw CassetteFormatError(.malformed, "\(name()) has no \(Self.name(of: tag.rawValue)) record")
        }
        guard range.count == MemoryLayout<T>.size else {
            throw CassetteFormatError(
                .malformed,
                "the \(Self.name(of: tag.rawValue)) of \(name()) has \(range.count) bytes, not \(MemoryLayout<T>.size)"
            )
        }
        return T(bigEndian: buffer.loadUnaligned(fromByteOffset: range.lowerBound, as: T.self))
    }

    /// Converts `value` to an `Int` if it fits.
    private static func int(_ value: UInt64) throws -> Int {
        guard let int = Int(exactly: value) else {
            throw CassetteFormatError(.malformed, "the cassette has a length or an offset that's too large")
        }
        return int
    }

    /// Skips `record`, which isn't one of those that `parent` holds, if this version doesn't know it and it isn't
    /// critical. A record that this version knows is out of its place there, which makes the cassette malformed, even
    /// if it isn't critical; only records that it doesn't know are left for later versions.
    private static func skip(_ record: Record, in parent: String) throws {
        if let tag = CassetteTag(rawValue: record.tag) {
            throw CassetteFormatError(.malformed, "\(parent) has a \(tag) record, which belongs elsewhere")
        }
        guard !CassetteFormat.isCritical(record.tag) else {
            throw CassetteFormatError(
                .unsupported,
                "\(parent) has the critical record \(name(of: record.tag)), which this version doesn't know"
            )
        }
    }

    /// Returns a human-readable name for `tag` (such as `"path"`), or its hexadecimal value if unrecognised.
    private static func name(of tag: UInt16) -> String {
        if let known = CassetteTag(rawValue: tag) {
            return "\(known)"
        }
        let hex = String(tag, radix: 16)
        return "0x" + String(repeating: "0", count: 4 - hex.count) + hex
    }
}

// MARK: - Fields

/// A collection of sub-records keyed by tag, each appearing at most once. A record contains only a handful of fields,
/// so they are stored in order and scanned linearly without hashing.
private struct Fields {
    /// The tags and their value byte ranges within the entire buffer.
    private var values: [(tag: CassetteTag, value: Range<Int>)] = []

    /// Creates an empty field collection with capacity for a typical entry.
    init() {
        values.reserveCapacity(8)
    }

    /// Returns the value byte range for `tag`, or `nil` if absent.
    subscript(tag: CassetteTag) -> Range<Int>? {
        values.first { $0.tag == tag }?.value
    }

    /// Inserts `value` for `tag` if not already present, returning `true` if inserted.
    mutating func insert(_ value: Range<Int>, for tag: CassetteTag) -> Bool {
        guard self[tag] == nil else {
            return false
        }
        values.append((tag, value))
        return true
    }
}

// MARK: - Record

/// A TLV record holding its tag and value byte range.
private struct Record {
    /// The record tag.
    let tag: UInt16
    /// The byte range of the value within the entire buffer.
    let value: Range<Int>
}

// MARK: - Cursor

/// Reads sequential TLV records from a sub-range of a buffer without reading past its end.
private struct Cursor {
    /// The underlying buffer.
    let buffer: UnsafeRawBufferPointer
    /// The byte offset of the next read.
    private(set) var offset: Int
    /// The exclusive end offset of the region being read.
    let end: Int

    /// Creates a cursor positioned at the start of `range`, or at the start of the whole buffer.
    init(buffer: UnsafeRawBufferPointer, range: Range<Int>? = nil) {
        self.buffer = buffer
        offset = range?.lowerBound ?? 0
        end = range?.upperBound ?? buffer.count
    }

    /// Whether every record of the part has been read.
    var isAtEnd: Bool {
        offset >= end
    }

    /// Reads the next record, whose value must fit in the part.
    mutating func record() throws -> Record {
        let tag = try read(UInt16.self)
        let length = try CassetteFormat.hasLongLength(tag) ? read(UInt64.self) : UInt64(read(UInt16.self))
        guard length <= UInt64(end - offset) else {
            throw CassetteFormatError(.malformed, "the cassette ends too soon, or a record is longer than its place")
        }
        let value = offset ..< offset + Int(length)
        offset = value.upperBound
        return .init(tag: tag, value: value)
    }

    /// Reads a big-endian integer of type `type`.
    private mutating func read<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        let size = MemoryLayout<T>.size
        guard size <= end - offset else {
            throw CassetteFormatError(.malformed, "the cassette ends too soon, or a record is longer than its place")
        }
        let value = buffer.loadUnaligned(fromByteOffset: offset, as: T.self)
        offset += size
        return T(bigEndian: value)
    }
}

// MARK: - CassetteReader + Content

package extension CassetteReader {
    /// Decompresses and returns the payload of the LZ4-compressed `entry` in `data`, or returns `nil` if the block is
    /// damaged.
    ///
    /// The decompressed content is not verified against the entry's CRC-32 checksum, which exists to compare a cassette
    /// against its source files rather than to validate every read. LZ4 decodes the block safely without reading or
    /// writing out of bounds, and rejects blocks that do not decompress to the entry's exact expected length.
    ///
    /// - Parameters:
    ///   - entry: An entry from ``entries`` compressed with ``CassetteMethod/lz4``.
    ///   - data: The cassette data backing this reader.
    ///   - end: How many of the content's first bytes to decompress, or `nil` for all of them. The rest of the block
    ///     isn't decompressed, so damage in it isn't found.
    /// - Returns: The decompressed file content, or its first `end` bytes, or `nil` if decompression fails.
    func decompress(_ entry: CassetteEntry, in data: Data, upTo end: Int? = nil) -> Data? {
        precondition(entry.method == .lz4)
        return data.withUnsafeBytes { buffer in
            LZ4.decompress(
                UnsafeRawBufferPointer(rebasing: buffer[entry.storedRange]),
                length: entry.length,
                upTo: end,
                dictionary: UnsafeRawBufferPointer(rebasing: buffer[dictionary])
            )
        }
    }
}
