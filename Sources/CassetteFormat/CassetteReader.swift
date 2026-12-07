import Foundation

// MARK: - CassetteReader

/// The table of a cassette, read and checked.
///
/// Reading checks everything that the records say, so that a damaged cassette is refused at once rather than answered
/// wrongly later: that the records fit in their parents, the magic, the version, the table's length, that every entry's
/// path and MIME type are valid and in order, and that every entry's content is within the data, after the entry before
/// it. The files' content isn't read: the data record is skipped by its length. A damaged LZ4 block is found only when
/// it's decompressed.
package struct CassetteReader: Sendable {
    /// The entries, in the order of the table: sorted by their paths' bytes. Their ranges count from the start of the
    /// data given to ``init(_:)``.
    package let entries: [CassetteEntry]
    /// The bytes of the dictionary of the LZ4 entries, counted from the start of the data given to ``init(_:)``: an
    /// empty range if the cassette has none.
    package let dictionary: Range<Int>

    /// Reads the table of the cassette in `data`.
    ///
    /// - Parameter data: The cassette, such as the bytes embedded in the executable or a mapped file.
    /// - Throws: ``CassetteFormatError`` when the data isn't a cassette of a version and records that this code knows.
    package init(_ data: Data) throws {
        (entries, dictionary) = try data.withUnsafeBytes { buffer in
            try Self.read(buffer)
        }
    }

    /// Reads and checks the records in `buffer`: the entries and the dictionary's range.
    private static func read(
        _ buffer: UnsafeRawBufferPointer
    ) throws -> (entries: [CassetteEntry], dictionary: Range<Int>) {
        var cursor = Cursor(buffer: buffer)

        // The header comes first, with the magic, so that anything else is told apart at once.
        guard let first = try? cursor.record(), first.tag == CassetteTag.header.rawValue else {
            throw CassetteFormatError(.malformed, "the data isn't a cassette")
        }
        let header = try fields(of: first, in: buffer, named: "the header")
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
        var tableCursor = Cursor(buffer: buffer, range: table.value)
        while !tableCursor.isAtEnd {
            let record = try tableCursor.record()
            guard record.tag == CassetteTag.entry.rawValue else {
                try skip(record, in: "the table")
                continue
            }
            let entry = try self.entry(record, in: buffer, number: pending.count + 1)
            if let previous = pending.last, !CassetteFormat.precedes(previous.path, entry.path) {
                throw CassetteFormatError(.malformed, "the entries \(previous.path) and \(entry.path) are out of order")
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
            guard CassetteTag(rawValue: record.tag) == nil else {
                throw CassetteFormatError(.malformed, "the cassette has a second \(name(of: record.tag)) record")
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

    /// An entry read from the table, before its content is checked against the data.
    private struct Pending {
        let path: String
        let mimeType: String
        let method: CassetteMethod
        let offset: Int
        let stored: Int
        let length: Int
        let checksum: UInt32
    }

    /// Reads the entry `record`, the `number`th of the table.
    private static func entry(_ record: Record, in buffer: UnsafeRawBufferPointer, number: Int) throws -> Pending {
        let name = "entry \(number)"
        let fields = try fields(of: record, in: buffer, named: "the " + name)
        guard let pathRange = fields[.path], let path = String(bytes: buffer[pathRange], encoding: .utf8),
              CassetteFormat.isValidPath(path) else {
            throw CassetteFormatError(.malformed, "\(name) has no path, or an invalid one")
        }
        guard let mimeRange = fields[.mimeType],
              let mimeType = String(bytes: buffer[mimeRange], encoding: .utf8),
              CassetteFormat.isValidMIMEType(mimeType) else {
            throw CassetteFormatError(.malformed, "the entry \(path) has no MIME type, or an invalid one")
        }
        let named = "the entry \(path)"
        let methodByte = try integer(UInt8.self, fields, .method, in: buffer, named: named)
        guard let method = CassetteMethod(rawValue: methodByte) else {
            throw CassetteFormatError(
                .unsupported,
                "the entry \(path) uses the method \(methodByte), which this version doesn't know"
            )
        }
        return try Pending(
            path: path,
            mimeType: mimeType,
            method: method,
            offset: int(integer(UInt64.self, fields, .offset, in: buffer, named: named)),
            stored: int(integer(UInt64.self, fields, .storedLength, in: buffer, named: named)),
            length: int(integer(UInt64.self, fields, .length, in: buffer, named: named)),
            checksum: integer(UInt32.self, fields, .checksum, in: buffer, named: named)
        )
    }

    /// The records inside `record`, by tag, each once. Unknown records are skipped, unless they're critical.
    private static func fields(
        of record: Record,
        in buffer: UnsafeRawBufferPointer,
        named name: String
    ) throws -> [CassetteTag: Range<Int>] {
        var fields: [CassetteTag: Range<Int>] = [:]
        var cursor = Cursor(buffer: buffer, range: record.value)
        while !cursor.isAtEnd {
            let field = try cursor.record()
            guard let tag = CassetteTag(rawValue: field.tag) else {
                try skip(field, in: name)
                continue
            }
            guard fields.updateValue(field.value, forKey: tag) == nil else {
                throw CassetteFormatError(.malformed, "\(name) has two \(Self.name(of: tag.rawValue)) records")
            }
        }
        return fields
    }

    /// The integer in the record `tag` of `fields`, which must be there and have exactly its size.
    private static func integer<T: FixedWidthInteger>(
        _ type: T.Type,
        _ fields: [CassetteTag: Range<Int>],
        _ tag: CassetteTag,
        in buffer: UnsafeRawBufferPointer,
        named name: String
    ) throws -> T {
        guard let range = fields[tag] else {
            throw CassetteFormatError(.malformed, "\(name) has no \(Self.name(of: tag.rawValue)) record")
        }
        guard range.count == MemoryLayout<T>.size else {
            throw CassetteFormatError(
                .malformed,
                "the \(Self.name(of: tag.rawValue)) of \(name) has \(range.count) bytes, not \(MemoryLayout<T>.size)"
            )
        }
        return T(bigEndian: buffer.loadUnaligned(fromByteOffset: range.lowerBound, as: T.self))
    }

    /// `value` as an `Int`, if it fits.
    private static func int(_ value: UInt64) throws -> Int {
        guard let int = Int(exactly: value) else {
            throw CassetteFormatError(.malformed, "the cassette has a length or an offset that's too large")
        }
        return int
    }

    /// Skips `record`, which this version doesn't know, inside `parent`, or refuses it if it's critical.
    private static func skip(_ record: Record, in parent: String) throws {
        guard !CassetteFormat.isCritical(record.tag) else {
            throw CassetteFormatError(
                .unsupported,
                "\(parent) has the critical record \(name(of: record.tag)), which this version doesn't know"
            )
        }
    }

    /// The name of `tag` for messages, such as `path`, or its value in hexadecimal for a tag this version doesn't know.
    private static func name(of tag: UInt16) -> String {
        if let known = CassetteTag(rawValue: tag) {
            return "\(known)"
        }
        let hex = String(tag, radix: 16)
        return "0x" + String(repeating: "0", count: 4 - hex.count) + hex
    }
}

// MARK: - Record

/// A TLV record: its tag and where its value is.
private struct Record {
    /// The tag.
    let tag: UInt16
    /// The bytes of the value, in the whole buffer.
    let value: Range<Int>
}

// MARK: - Cursor

/// Reads TLV records from a part of a buffer, one after the other, without going past its end.
private struct Cursor {
    /// The buffer.
    let buffer: UnsafeRawBufferPointer
    /// Where the next read starts.
    private(set) var offset: Int
    /// Where the part being read ends.
    let end: Int

    /// Creates a cursor at the start of `range`, or of the whole buffer.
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
    /// The content of the LZ4 entry `entry` of the cassette `data`, decompressed and checked against its CRC-32, or
    /// `nil` if its block is damaged.
    ///
    /// - Parameters:
    ///   - entry: One of ``entries``, compressed with ``CassetteMethod/lz4``.
    ///   - data: The cassette that this reader read.
    /// - Returns: The file's content, or `nil`.
    func decompress(_ entry: CassetteEntry, in data: Data) -> Data? {
        precondition(entry.method == .lz4)
        let content = data.withUnsafeBytes { buffer in
            LZ4.decompress(
                UnsafeRawBufferPointer(rebasing: buffer[entry.storedRange]),
                length: entry.length,
                dictionary: UnsafeRawBufferPointer(rebasing: buffer[dictionary])
            )
        }
        guard let content else {
            return nil
        }
        var crc = CRC32()
        content.withUnsafeBytes { crc.update($0) }
        return crc.value == entry.checksum ? content : nil
    }
}
