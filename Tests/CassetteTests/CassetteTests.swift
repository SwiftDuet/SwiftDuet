@testable import Cassette
@testable import SwiftDuet
import CassetteFormat
import CassettePacking
import CassetteRegistry
import CassetteWriting
import Foundation
import Testing

// MARK: - Fixture

/// A temporary directory with the files of a page to pack, and where to write.
final class Fixture {
    let base: URL
    let page: URL

    init() throws {
        base = FileManager.default.temporaryDirectory.appending(path: "CassetteTests-\(UUID().uuidString)")
        page = base.appending(path: "Main")
        let manager = FileManager.default
        try manager.createDirectory(at: page.appending(path: "assets"), withIntermediateDirectories: true)
        try manager.createDirectory(at: page.appending(path: "settings"), withIntermediateDirectories: true)
        try Data("<p>index</p>".utf8).write(to: page.appending(path: "index.html"))
        try Data("let a = 1".utf8).write(to: page.appending(path: "assets/app.js"))
        try Data("p {}".utf8).write(to: page.appending(path: "assets/a b.css"))
        try Data("# Notes".utf8).write(to: page.appending(path: "notes.md"))
        try Data("<p>settings</p>".utf8).write(to: page.appending(path: "settings/index.html"))
        try Data("hidden".utf8).write(to: page.appending(path: ".DS_Store"))
        try Data("outside".utf8).write(to: base.appending(path: "outside.txt"))
        if SymbolicLinks.canBeMade {
            try manager.createSymbolicLink(
                at: page.appending(path: "linked.txt"),
                withDestinationURL: base.appending(path: "outside.txt")
            )
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: base)
    }

    /// Packs the page into `Main.cassette` and returns its URL.
    func pack(mimeTypes: [String: String] = [:]) throws -> URL {
        let cassette = base.appending(path: "Main.cassette")
        try CassetteWriter.write(CassetteWriter.sources(in: page, mimeTypes: mimeTypes), to: cassette)
        return cassette
    }
}

/// Whether the tests can make symbolic links: Windows lets only an administrator, or Developer Mode, make them.
enum SymbolicLinks {
    /// Whether a link can be made, which a link in a temporary directory of its own tries once.
    static let canBeMade: Bool = {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SymbolicLinks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(
                atPath: directory.appending(path: "link").path,
                withDestinationPath: "target"
            )
            return true
        }
        catch {
            return false
        }
    }()
}

// MARK: - Raw cassettes

/// A TLV record, big-endian, with a `u64` length when bit 15 of its tag is set and a `u16` one otherwise.
func record(_ tag: UInt16, _ value: Data) -> Data {
    var data = bigEndian(tag)
    data += tag & 0x8000 != 0 ? bigEndian(UInt64(value.count)) : bigEndian(UInt16(value.count))
    return data + value
}

/// The big-endian bytes of `value`.
func bigEndian(_ value: some FixedWidthInteger) -> Data {
    withUnsafeBytes(of: value.bigEndian) { Data($0) }
}

/// An entry of a cassette written by hand, to test what the reader refuses.
struct RawEntry {
    var path: String
    var mimeType = "text/plain"
    var method: UInt8 = 0
    var offset: Int?
    var stored: Int?
    var length: Int?
    var content = Data("x".utf8)
    /// The file's content before compression, for its CRC-32 and length; `content` by default.
    var original: Data?
    /// Tags of the entry's records to leave out.
    var omitted: Set<UInt16> = []
    /// Records to add at the end of the entry.
    var extra: [Data] = []
}

/// A cassette written by hand: the header, with the given fields, the dictionary if one is given, the table with the
/// entries, and the data with their content, followed by `trailing` records.
func rawCassette(
    magic: String = "CASSETTE",
    version: UInt16 = 1,
    tableLength: UInt64? = nil,
    omitted: Set<UInt16> = [],
    headerExtra: [Data] = [],
    tableExtra: [Data] = [],
    trailing: [Data] = [],
    dictionary: Data? = nil,
    entries: [RawEntry]
) -> Data {
    var table = Data()
    var offset = 0
    for entry in entries {
        var crc = CRC32()
        crc.update(entry.original ?? entry.content)
        let fields: [(UInt16, Data)] = [
            (0x4301, Data(entry.path.utf8)),
            (0x4302, Data(entry.mimeType.utf8)),
            (0x4303, Data([entry.method])),
            (0x4304, bigEndian(UInt64(entry.offset ?? offset))),
            (0x4305, bigEndian(UInt64(entry.stored ?? entry.content.count))),
            (0x4306, bigEndian(UInt64(entry.length ?? (entry.original ?? entry.content).count))),
            (0x0307, bigEndian(crc.value)),
        ]
        let value = fields.filter { !entry.omitted.contains($0.0) }.map { record($0.0, $0.1) }.reduce(Data(), +)
        table += record(0x4201, value + entry.extra.reduce(Data(), +))
        offset += entry.content.count
    }
    table += tableExtra.reduce(Data(), +)
    let fields: [(UInt16, Data)] = [
        (0x4101, Data(magic.utf8)),
        (0x4102, bigEndian(version)),
        (0x4103, bigEndian(tableLength ?? UInt64(table.count))),
    ]
    let header = fields.filter { !omitted.contains($0.0) }.map { record($0.0, $0.1) }.reduce(Data(), +)
    return record(0x4001, header + headerExtra.reduce(Data(), +))
        + (dictionary.map { record(0xC004, $0) } ?? Data())
        + record(0xC002, table)
        + record(0xC003, entries.map(\.content).reduce(Data(), +))
        + trailing.reduce(Data(), +)
}

// MARK: - CassetteFormatTests

struct CassetteFormatTests {
    @Test func packsAndReadsADirectory() throws {
        let fixture = try Fixture()
        let cassette = try Cassette(contentsOf: fixture.pack())
        let linked = SymbolicLinks.canBeMade ? ["linked.txt"] : []
        #expect(cassette.paths == ["assets/a b.css", "assets/app.js", "index.html"] + linked + [
            "notes.md",
            "settings/index.html",
        ])
        #expect(cassette.contents(at: "assets/app.js") == Data("let a = 1".utf8))
        if SymbolicLinks.canBeMade {
            #expect(cassette.contents(at: "linked.txt") == Data("outside".utf8))
        }
        #expect(cassette.mimeType(at: "assets/app.js") == "text/javascript")
        #expect(cassette.mimeType(at: "index.html") == "text/html")
        #expect(cassette.mimeType(at: "notes.md") == "text/markdown")
        #expect(cassette.contents(at: ".DS_Store") == nil)
        #expect(cassette.contents(at: "missing.js") == nil)
    }

    @Test func packingIsReproducible() throws {
        let fixture = try Fixture()
        let first = try Data(contentsOf: fixture.pack())
        let second = try Data(contentsOf: fixture.pack())
        #expect(first == second)
    }

    @Test func crc32IsTheUsualOne() {
        var crc = CRC32()
        #expect(crc.value == 0)
        crc.update(Array("1234".utf8))
        Data("56789".utf8).withUnsafeBytes { crc.update($0) }
        #expect(crc.value == 0xCBF4_3926)
    }

    /// The CRC-32 of `bytes` as it's defined, a bit at a time.
    private func bitwiseCRC32(of bytes: ArraySlice<UInt8>) -> UInt32 {
        var remainder = UInt32.max
        for byte in bytes {
            remainder ^= UInt32(byte)
            for _ in 0 ..< 8 {
                remainder = remainder & 1 == 1 ? (remainder >> 1) ^ 0xEDB8_8320 : remainder >> 1
            }
        }
        return ~remainder
    }

    @Test func crc32IsTheSameForEveryLengthAndSplit() {
        // Lengths, alignments and splits around the sixteen bytes that are taken at a time.
        let bytes = (0 ..< 80).map { UInt8(truncatingIfNeeded: $0 * 151 + 43) }
        for start in 0 ..< 4 {
            for end in start ... bytes.count {
                let expected = bitwiseCRC32(of: bytes[start ..< end])
                #expect(CRC32.checksum(of: bytes[start ..< end]) == expected, "\(start) ..< \(end)")
                var crc = CRC32()
                let middle = start + (end - start) / 3
                crc.update(bytes[start ..< middle])
                crc.update(bytes[middle ..< end])
                #expect(crc.value == expected, "\(start) ..< \(middle) ..< \(end)")
            }
        }
    }

    @Test func recordsTheCRC32OfEachFile() throws {
        let fixture = try Fixture()
        let url = try fixture.pack()
        let reader = try CassetteReader(Data(contentsOf: url))
        let cassette = try Cassette(contentsOf: url)
        for entry in reader.entries {
            var crc = CRC32()
            try crc.update(#require(cassette.contents(at: entry.path)))
            #expect(entry.checksum == crc.value, "\(entry.path)")
        }
        let script = try #require(reader.entries.first { $0.path == "assets/app.js" })
        var crc = CRC32()
        crc.update(Array("let a = 1".utf8))
        #expect(script.checksum == crc.value)
    }

    /// The modification date of `url`, and its content.
    private func state(of url: URL) throws -> (Date, Data) {
        let date = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        return try (#require(date), Data(contentsOf: url))
    }

    @Test func leavesACassetteThatAlreadyHoldsTheFiles() throws {
        let fixture = try Fixture()
        let url = try fixture.pack()
        let past = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: url.path)
        let sources = try CassetteWriter.sources(in: fixture.page)
        #expect(try CassetteWriter.write(sources, to: url) == false)
        #expect(try state(of: url).0 == past)
        #expect(try CassetteWriter.write(sources, to: url, force: true))
        #expect(try state(of: url).0 != past)
    }

    @Test func neverReplacesADirectory() throws {
        let fixture = try Fixture()
        let destination = fixture.base.appending(path: "Directory.cassette")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("kept".utf8).write(to: destination.appending(path: "file.txt"))
        #expect(throws: CassetteFormatError.self) {
            try CassetteWriter.write(CassetteWriter.sources(in: fixture.page), to: destination)
        }
        #expect(try Data(contentsOf: destination.appending(path: "file.txt")) == Data("kept".utf8))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: fixture.base.path)
        #expect(!leftovers.contains { $0.hasSuffix(".partial") })
    }

    @Test func replacesASymbolicLinkToNothing() throws {
        guard SymbolicLinks.canBeMade else {
            return
        }
        let fixture = try Fixture()
        let destination = fixture.base.appending(path: "Link.cassette")
        try FileManager.default.createSymbolicLink(atPath: destination.path, withDestinationPath: "nothing")
        try CassetteWriter.write(CassetteWriter.sources(in: fixture.page), to: destination)
        #expect(try Cassette(contentsOf: destination).contents(at: "index.html") == Data("<p>index</p>".utf8))
    }

    @Test(arguments: ["content", "rename", "add", "remove", "length", "mime"])
    func packsAgainWhenSomethingChanged(change: String) throws {
        let fixture = try Fixture()
        let url = try fixture.pack()
        let before = try Data(contentsOf: url)
        var mimeTypes: [String: String] = [:]
        let script = fixture.page.appending(path: "assets/app.js")
        switch change {
        case "content": try Data("let b = 1".utf8).write(to: script) // the same length
        case "rename": try FileManager.default.moveItem(at: script, to: fixture.page.appending(path: "assets/b.js"))
        case "add": try Data().write(to: fixture.page.appending(path: "empty.txt"))
        case "remove": try FileManager.default.removeItem(at: script)
        case "length": try Data("let a = 10".utf8).write(to: script)
        default: mimeTypes = ["js": "application/javascript"]
        }
        let sources = try CassetteWriter.sources(in: fixture.page, mimeTypes: mimeTypes)
        #expect(try CassetteWriter.write(sources, to: url))
        #expect(try Data(contentsOf: url) != before)
        #expect(try CassetteReader(Data(contentsOf: url)).entries.map(\.path) == sources.map(\.path))
    }

    @Test func refusesASourceInsideAnotherSourcesPath() throws {
        let fixture = try Fixture()
        let file = fixture.page.appending(path: "index.html")
        let sources = ["a", "a-b", "a/b"].map { CassetteWriter.Source(path: $0, mimeType: "text/plain", file: file) }
        #expect(throws: CassetteFormatError.self) {
            try CassetteWriter.write(sources, to: fixture.base.appending(path: "Main.cassette"))
        }
        let alike = ["a", "a-b", "ab/c"].map { CassetteWriter.Source(path: $0, mimeType: "text/plain", file: file) }
        try CassetteWriter.write(alike, to: fixture.base.appending(path: "Main.cassette"))
        #expect(try Cassette(contentsOf: fixture.base.appending(path: "Main.cassette")).entries.count == 3)
    }

    @Test func mimeTypesCanBeGivenForExtensions() throws {
        let fixture = try Fixture()
        let cassette = try Cassette(contentsOf: fixture.pack(mimeTypes: ["MD": "text/plain; charset=utf-8"]))
        #expect(cassette.mimeType(at: "notes.md") == "text/plain; charset=utf-8")
        #expect(throws: CassetteFormatError.self) {
            try CassetteWriter.sources(in: fixture.page, mimeTypes: ["md": "text/é"])
        }
    }

    @Test func mimeTypesDontDependOnTheMachine() throws {
        let fixture = try Fixture()
        for name in ["a.zst", "a.7z", "a.bz2", "a.xz", "a.rar", "a.unknown-to-swiftduet", "a.docx"] {
            try Data(repeating: 0x61, count: 1000).write(to: fixture.page.appending(path: name))
        }
        let reader = try CassetteReader(Data(contentsOf: fixture.pack()))
        let types = Dictionary(uniqueKeysWithValues: reader.entries.map { ($0.path, $0) })
        #expect(types["a.zst"]?.mimeType == "application/zstd")
        #expect(types["a.7z"]?.mimeType == "application/x-7z-compressed")
        #expect(types["a.bz2"]?.mimeType == "application/x-bzip2")
        #expect(types["a.xz"]?.mimeType == "application/x-xz")
        #expect(types["a.rar"]?.mimeType == "application/vnd.rar")
        for archive in ["a.zst", "a.7z", "a.bz2", "a.xz", "a.rar"] {
            #expect(types[archive]?.method == .stored, "\(archive)")
        }
        // The system's type database knows .docx on Apple's platforms, but packing never asks it.
        #expect(types["a.docx"]?.mimeType == "application/octet-stream")
        #expect(types["a.unknown-to-swiftduet"]?.mimeType == "application/octet-stream")
    }

    @Test(arguments: ["a", "a/b", ".a", "a.", "...", "a/.b/c..", "caf\u{E9}/\u{E9}.txt"])
    func pathsCanHaveDotsInTheirNames(path: String) {
        #expect(CassetteFormat.isValidPath(path))
    }

    @Test(arguments: ["", "/", "/a", "a/", "a//b", ".", "..", "./a", "a/./b", "a/..", "a\\b", "a\0b", "cafe\u{301}"])
    func pathsThatCantBeEntries(path: String) {
        #expect(!CassetteFormat.isValidPath(path))
    }

    @Test func pathsAreInNormalisationFormC() throws {
        let fixture = try Fixture()
        // "é" as "e" and a combining accent.
        try Data("ola".utf8).write(to: fixture.page.appending(path: "cafe\u{301}.txt"))
        let cassette = try Cassette(contentsOf: fixture.pack())
        #expect(cassette.paths.contains { $0.utf8.elementsEqual("caf\u{E9}.txt".utf8) })
        #expect(cassette.contents(at: "cafe\u{301}.txt") == Data("ola".utf8))
    }

    @Test func unpackingGivesTheSameFiles() throws {
        let fixture = try Fixture()
        let cassette = try fixture.pack()
        let output = fixture.base.appending(path: "Unpacked")
        try CassetteExtractor.extract(Data(contentsOf: cassette), to: output, replacing: false)
        let original = try Cassette(contentsOf: cassette)
        for path in original.paths {
            #expect(try Data(contentsOf: output.appending(path: path)) == original.contents(at: path))
        }
        #expect(try CassetteWriter.sources(in: output).map(\.path) == original.paths)
    }

    @Test func unpackingReplacesFilesOnlyWhenAsked() throws {
        let fixture = try Fixture()
        let cassette = try Data(contentsOf: fixture.pack())
        let output = fixture.base.appending(path: "Unpacked")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: output.appending(path: "index.html"))
        #expect(throws: CassetteFormatError.self) {
            try CassetteExtractor.extract(cassette, to: output, replacing: false)
        }
        #expect(try Data(contentsOf: output.appending(path: "index.html")) == Data("old".utf8))
        #expect(!FileManager.default.fileExists(atPath: output.appending(path: "assets").path))
        try CassetteExtractor.extract(cassette, to: output, replacing: true)
        #expect(try Data(contentsOf: output.appending(path: "index.html")) == Data("<p>index</p>".utf8))
    }

    @Test func unpackingADamagedFileLeavesTheOneThere() throws {
        let output = FileManager.default.temporaryDirectory.appending(path: "CassetteTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: output) }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: output.appending(path: "a.txt"))
        // The CRC-32 is that of other bytes of the same length.
        let cassette = rawCassette(entries: [
            RawEntry(path: "a.txt", content: Data("new".utf8), original: Data("now".utf8)),
            RawEntry(path: "b.txt", content: Data("new".utf8), original: Data("now".utf8)),
        ])
        #expect(throws: CassetteFormatError.self) {
            try CassetteExtractor.extract(cassette, to: output, replacing: true)
        }
        #expect(try Data(contentsOf: output.appending(path: "a.txt")) == Data("old".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.path) == ["a.txt"])
    }

    @Test func readsHandWrittenCassettes() throws {
        let data = rawCassette(entries: [
            RawEntry(path: "a.txt", content: Data("first".utf8)),
            RawEntry(path: "b/c.js", mimeType: "text/javascript", content: Data()),
        ])
        let reader = try CassetteReader(data)
        #expect(reader.entries.map(\.path) == ["a.txt", "b/c.js"])
        #expect(reader.entries.map(\.length) == [5, 0])
        // A slice that doesn't start at 0 is read the same.
        let slice = (Data("padding".utf8) + data).dropFirst(7)
        let cassette = try Cassette(data: slice)
        #expect(cassette.contents(at: "a.txt") == Data("first".utf8))
    }

    static let malformed: [(String, Data, CassetteFormatError.Kind)] = [
        ("empty", Data(), .malformed),
        ("magic", rawCassette(magic: "CASSETTA", entries: []), .malformed),
        ("no magic", rawCassette(omitted: [0x4101], entries: []), .malformed),
        ("table first", record(0xC002, Data()), .malformed),
        ("version", rawCassette(version: 2, entries: []), .unsupported),
        ("long dictionary", rawCassette(dictionary: Data(count: 65537), entries: []), .malformed),
        ("dictionary after the table", rawCassette(trailing: [record(0xC004, Data())], entries: []), .malformed),
        ("no table length", rawCassette(omitted: [0x4103], entries: []), .malformed),
        ("table length", rawCassette(tableLength: 3, entries: [RawEntry(path: "a")]), .malformed),
        ("no checksum", rawCassette(entries: [RawEntry(path: "a", omitted: [0x0307])]), .malformed),
        (
            "short version",
            rawCassette(omitted: [0x4102], headerExtra: [record(0x4102, Data([1]))], entries: []),
            .malformed
        ),
        ("two versions", rawCassette(headerExtra: [record(0x4102, bigEndian(UInt16(1)))], entries: []), .malformed),
        ("critical in the header", rawCassette(headerExtra: [record(0x4FFF, Data())], entries: []), .unsupported),
        ("critical in the table", rawCassette(tableExtra: [record(0x4FFF, Data())], entries: []), .unsupported),
        (
            "critical in an entry",
            rawCassette(entries: [RawEntry(path: "a", extra: [record(0x4FFF, Data())])]),
            .unsupported
        ),
        ("critical at the end", rawCassette(trailing: [record(0xCFFF, Data())], entries: []), .unsupported),
        ("data in the header", rawCassette(headerExtra: [record(0xC003, Data())], entries: []), .malformed),
        ("entry in the header", rawCassette(headerExtra: [record(0x4201, Data())], entries: []), .malformed),
        ("path in the header", rawCassette(headerExtra: [record(0x4301, Data("a".utf8))], entries: []), .malformed),
        (
            "checksum in the header",
            rawCassette(headerExtra: [record(0x0307, bigEndian(UInt32(0)))], entries: []),
            .malformed
        ),
        (
            "checksum in the table",
            rawCassette(tableExtra: [record(0x0307, bigEndian(UInt32(0)))], entries: []),
            .malformed
        ),
        (
            "magic in the table",
            rawCassette(tableExtra: [record(0x4101, Data("CASSETTE".utf8))], entries: []),
            .malformed
        ),
        (
            "header in an entry",
            rawCassette(entries: [RawEntry(path: "a", extra: [record(0x4001, Data())])]),
            .malformed
        ),
        (
            "version in an entry",
            rawCassette(entries: [RawEntry(path: "a", extra: [record(0x4102, bigEndian(UInt16(1)))])]),
            .malformed
        ),
        ("table in an entry", rawCassette(entries: [RawEntry(path: "a", extra: [record(0xC002, Data())])]), .malformed),
        ("path at the end", rawCassette(trailing: [record(0x4301, Data("a".utf8))], entries: []), .malformed),
        ("checksum at the end", rawCassette(trailing: [record(0x0307, bigEndian(UInt32(0)))], entries: []), .malformed),
        ("second data", rawCassette(trailing: [record(0xC003, Data())], entries: []), .malformed),
        ("no data", rawCassette(entries: []).dropLast(10), .malformed),
        ("no path", rawCassette(entries: [RawEntry(path: "a", omitted: [0x4301])]), .malformed),
        ("no length", rawCassette(entries: [RawEntry(path: "a", omitted: [0x4306])]), .malformed),
        ("method", rawCassette(entries: [RawEntry(path: "a", method: 2)]), .unsupported),
        ("LZ4 of nothing", rawCassette(entries: [RawEntry(path: "a", method: 1, length: 0)]), .malformed),
        ("order", rawCassette(entries: [RawEntry(path: "b"), RawEntry(path: "a")]), .malformed),
        (
            "a file as a directory",
            rawCassette(entries: [RawEntry(path: "a"), RawEntry(path: "a-b"), RawEntry(path: "a/b")]),
            .malformed
        ),
        (
            "a file as a deeper directory",
            rawCassette(entries: [RawEntry(path: "a/b"), RawEntry(path: "a/b/c/d")]),
            .malformed
        ),
        ("repeated", rawCassette(entries: [RawEntry(path: "a"), RawEntry(path: "a")]), .malformed),
        ("dot dot", rawCassette(entries: [RawEntry(path: "../a")]), .malformed),
        ("absolute", rawCassette(entries: [RawEntry(path: "/a")]), .malformed),
        ("empty component", rawCassette(entries: [RawEntry(path: "a//b")]), .malformed),
        ("backslash", rawCassette(entries: [RawEntry(path: "a\\b")]), .malformed),
        ("decomposed", rawCassette(entries: [RawEntry(path: "e\u{301}")]), .malformed),
        (
            "not UTF-8",
            rawCassette(entries: [RawEntry(path: "a", omitted: [0x4301], extra: [record(0x4301, Data([0x61, 0xFF]))])]),
            .malformed
        ),
        ("empty MIME type", rawCassette(entries: [RawEntry(path: "a", mimeType: "")]), .malformed),
        ("MIME type", rawCassette(entries: [RawEntry(path: "a", mimeType: "text/\n")]), .malformed),
        ("past the end", rawCassette(entries: [RawEntry(path: "a", stored: 100, length: 100)]), .malformed),
        ("overlapping", rawCassette(entries: [RawEntry(path: "a"), RawEntry(path: "b", offset: 0)]), .malformed),
        ("stored length", rawCassette(entries: [RawEntry(path: "a", length: 2)]), .malformed),
        ("too large", rawCassette(entries: [RawEntry(path: "a", offset: Int.max)]), .malformed),
    ]

    @Test func skipsRecordsItDoesntKnowUnlessTheyreCritical() throws {
        let unknown = record(0x0FFF, Data("later".utf8))
        let data = rawCassette(
            headerExtra: [unknown],
            tableExtra: [unknown],
            trailing: [record(0x8FFF, Data(count: 3))],
            entries: [RawEntry(path: "a.txt", content: Data("first".utf8), extra: [unknown])]
        )
        let cassette = try Cassette(data: data)
        #expect(cassette.contents(at: "a.txt") == Data("first".utf8))
    }

    @Test func writesBigEndianRecords() throws {
        let fixture = try Fixture()
        let data = try Data(contentsOf: fixture.pack())
        // The header record, of 30 bytes: the magic, 4 + 8; the version, 4 + 2; the table's length, 4 + 8. Its first
        // record is the magic.
        #expect(Array(data.prefix(4)) == [0x40, 0x01, 0x00, 0x1E])
        #expect(Array(data[4 ..< 16]) == [0x41, 0x01, 0x00, 0x08] + Array("CASSETTE".utf8))
    }

    @Test(arguments: malformed)
    func refusesWhatIsntACassette(name: String, data: Data, kind: CassetteFormatError.Kind) {
        #expect(throws: CassetteFormatError.self, "\(name)") {
            try CassetteReader(data)
        }
        #expect((try? CassetteReader(data)) == nil)
        do {
            _ = try CassetteReader(data)
        }
        catch {
            #expect((error as? CassetteFormatError)?.kind == kind, "\(name)")
        }
        #expect(throws: CassetteError.self) {
            try Cassette(data: data)
        }
    }

    @Test func refusesTruncatedCassettes() throws {
        let data = rawCassette(entries: [RawEntry(path: "a.txt", content: Data("first".utf8))])
        for length in 0 ..< data.count {
            #expect(throws: CassetteFormatError.self) {
                try CassetteReader(data.prefix(length))
            }
        }
    }

    @Test func writesTheCSourceThatEmbedsTheCassette() throws {
        let text = try CassetteCSource.text(name: "Ma\"in\\é", cassetteFileName: "Main.cassette")
        #expect(text.contains("#embed \"Main.cassette\""))
        #expect(text.contains("{ \"Ma\\\"in\\\\\\303\\251\", cassette, sizeof cassette, NULL }"))
        #expect(text.contains("__attribute__((constructor, used)) static void register_cassette(void)"))
        #expect(text.contains("swiftduet_cassette_register_v1(&node);"))
        for fileName in [
            "Ma\"in.cassette",
            "Ma'in.cassette",
            "Ma\\in.cassette",
            "a//Main.cassette",
            "a/*Main.cassette",
        ] {
            #expect(throws: CassetteFormatError.self) {
                try CassetteCSource.text(name: "Main", cassetteFileName: fileName)
            }
        }
    }
}

// MARK: - CassettePageTests

struct CassettePageTests {
    /// The response of `page` to a request for `path`.
    private func respond(
        _ page: CassettePage,
        _ path: String,
        method: PageRequest.Method = .get,
        range: PageRange? = nil
    ) async throws -> PageResponse {
        try await page.response(to: PageRequest(
            url: URL(string: "be://be.localhost" + path)!,
            method: method,
            range: range
        ))
    }

    @Test func servesTheFilesOfTheIndexFilesDirectory() async throws {
        let fixture = try Fixture()
        let page = try CassettePage(Cassette(contentsOf: fixture.pack()))
        #expect(page.startPath == "/index.html")

        let index = try await respond(page, "/index.html")
        #expect(index == PageResponse(Data("<p>index</p>".utf8), mimeType: "text/html"))
        let style = try await respond(page, "/assets/a%20b.css")
        #expect(style == PageResponse(Data("p {}".utf8), mimeType: "text/css"))
        let script = try await respond(page, "/./assets//app.js")
        #expect(script.body == Data("let a = 1".utf8))
        #expect(try await respond(page, "/missing.js") == .notFound)
        #expect(try await respond(page, "/assets") == .notFound)
        #expect(try await respond(page, "/") == .notFound)
    }

    @Test func startsWithItsQueryAndServesRequestsWhateverTheirs() async throws {
        let fixture = try Fixture()
        let cassette = try Cassette(contentsOf: fixture.pack())
        let items = [URLQueryItem(name: "tab", value: "general"), URLQueryItem(name: "debug", value: nil)]
        let page = CassettePage(cassette, queryItems: items)
        #expect(page.startQueryItems == items)
        #expect(CassettePage(cassette).startQueryItems.isEmpty)
        #expect(page == CassettePage(cassette, queryItems: items))
        #expect(page.hashValue == CassettePage(cassette, queryItems: items).hashValue)
        #expect(page != CassettePage(cassette))

        #expect(try await respond(page, "/index.html?tab=general&debug").body == Data("<p>index</p>".utf8))
        #expect(try await respond(page, "/assets/app.js?v=2").body == Data("let a = 1".utf8))
        #expect(try await respond(page, "/missing.js?assets/app.js") == .notFound)
    }

    @Test func servesAnIndexFileInASubdirectory() async throws {
        let fixture = try Fixture()
        let page = try CassettePage(Cassette(contentsOf: fixture.pack()), index: "settings/index.html")
        #expect(page.startPath == "/index.html")
        #expect(try await respond(page, "/index.html").body == Data("<p>settings</p>".utf8))
        #expect(try await respond(page, "/assets/app.js") == .notFound)
    }

    @Test(arguments: ["/../index.html", "/%2e%2e/index.html", "/assets%2Fapp.js", "/a%00b", "/settings/../../x"])
    func refusesPathsThatLeaveTheDirectory(path: String) async throws {
        let fixture = try Fixture()
        let page = try CassettePage(Cassette(contentsOf: fixture.pack()), index: "settings/index.html")
        #expect(try await respond(page, path).status == 403)
    }

    @Test func headRequestsHaveNoBody() async throws {
        let fixture = try Fixture()
        let page = try CassettePage(Cassette(contentsOf: fixture.pack()))
        let head = try await respond(page, "/assets/app.js", method: .head)
        #expect(head.status == 200)
        #expect(head.body.isEmpty)
        #expect(head.mimeType == "text/javascript")
    }

    @Test func rangesArePartsOfTheFile() async throws {
        let fixture = try Fixture()
        let page = try CassettePage(Cassette(contentsOf: fixture.pack()))
        let part = try await respond(page, "/assets/app.js", range: .between(4 ... 4))
        #expect(part == .part(Data("a".utf8), at: 4, of: 9, mimeType: "text/javascript"))
        let last = try await respond(page, "/assets/app.js", range: .last(3))
        #expect(last.body == Data("= 1".utf8))
        let none = try await respond(page, "/assets/app.js", range: .from(9))
        #expect(none == .rangeNotSatisfiable(length: 9))
    }

    @Test func partsHaveALimit() async throws {
        let fixture = try Fixture()
        let size = 3 * PageResponse.partLimit
        try Data(repeating: 7, count: size).write(to: fixture.page.appending(path: "movie.mp4"))
        let page = try CassettePage(Cassette(contentsOf: fixture.pack()))
        let part = try await respond(page, "/movie.mp4", range: .from(100))
        #expect(part.body.count == PageResponse.partLimit)
        #expect(part.contentRange == .part(offset: 100, length: size))
        #expect(part.mimeType == "video/mp4")
    }

    @Test func pagesAreEqualWithTheSameCassetteAndIndex() throws {
        let fixture = try Fixture()
        let url = try fixture.pack()
        let cassette = try Cassette(contentsOf: url)
        #expect(CassettePage(cassette) == CassettePage(cassette))
        #expect(CassettePage(cassette) != CassettePage(cassette, index: "settings/index.html"))
        #expect(try CassettePage(cassette) != CassettePage(Cassette(contentsOf: url)))
    }

    @Test func overridesAnswerBeforeTheCassette() async throws {
        let fixture = try Fixture()
        let cassette = try Cassette(contentsOf: fixture.pack())
        let page = CassettePage(cassette) { request in
            switch request.path {
            case "/receipt.json": PageResponse(Data("[1.5]".utf8), fileExtension: "json")
            case "/assets/app.js": PageResponse(status: 410)
            default: nil
            }
        }
        #expect(try await respond(page, "/receipt.json").body == Data("[1.5]".utf8))
        #expect(try await respond(page, "/assets/app.js").status == 410)
        #expect(try await respond(page, "/index.html").body == Data("<p>index</p>".utf8))
        #expect(try await respond(page, "/missing.js") == .notFound)
        #expect(page == CassettePage(cassette))
        #expect(page.hashValue == CassettePage(cassette).hashValue)
    }

    @Test func indexFilesInAnotherNormalisationFormAreTheSame() async throws {
        let fixture = try Fixture()
        let manager = FileManager.default
        try manager.createDirectory(at: fixture.page.appending(path: "caf\u{E9}"), withIntermediateDirectories: true)
        try Data("<p>caf\u{E9}</p>".utf8).write(to: fixture.page.appending(path: "caf\u{E9}/index.html"))
        let cassette = try Cassette(contentsOf: fixture.pack())
        let recorder = ProgrammingErrorRecorder()
        let page = ProgrammingErrors.$recorder.withValue(recorder) {
            CassettePage(cassette, index: "cafe\u{301}/index.html")
        }
        #expect(recorder.messages.isEmpty)
        #expect(page == CassettePage(cassette, index: "caf\u{E9}/index.html"))
        #expect(try await respond(page, "/index.html").body == Data("<p>caf\u{E9}</p>".utf8))
    }

    @Test func aMissingIndexFileIsAProgrammingError() throws {
        let fixture = try Fixture()
        let cassette = try Cassette(contentsOf: fixture.pack())
        let recorder = ProgrammingErrorRecorder()
        ProgrammingErrors.$recorder.withValue(recorder) {
            _ = CassettePage(cassette, index: "missing.html")
            _ = CassettePage(cassette, index: "../index.html")
        }
        #expect(recorder.messages.count == 3)
    }
}

// MARK: - EmbeddedCassetteTests

@Suite(.serialized)
struct EmbeddedCassetteTests {
    /// Registers `data` as an embedded cassette named `name`, as a generated C file does, for the rest of the process.
    private func register(_ data: Data, as name: String) {
        let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: data.count, alignment: 16)
        _ = data.copyBytes(to: bytes.bindMemory(to: UInt8.self))
        #if os(Windows)
            let copiedName = _strdup(name)
        #else
            let copiedName = strdup(name)
        #endif
        let node = UnsafeMutablePointer<swiftduet_cassette_node>.allocate(capacity: 1)
        node.initialize(to: swiftduet_cassette_node(
            name: UnsafePointer(copiedName),
            bytes: UnsafePointer(bytes.baseAddress!.assumingMemoryBound(to: UInt8.self)),
            length: data.count,
            next: nil
        ))
        swiftduet_cassette_register_v1(node)
    }

    @Test func findsEmbeddedCassettesByName() async throws {
        let name = "Embedded-\(UUID().uuidString)"
        register(rawCassette(entries: [RawEntry(path: "index.html", mimeType: "text/html")]), as: name)
        #expect(Cassette.embeddedNames.contains(name))
        let cassette = try #require(Cassette.embedded(name))
        #expect(Cassette.embedded(name) === cassette)
        #expect(cassette.contents(at: "index.html") == Data("x".utf8))
        let page = CassettePage(embedded: name)
        #expect(page.cassette === cassette)
        #expect(Cassette.embedded("Missing-\(UUID().uuidString)") == nil)
    }

    @Test func missingAndDamagedEmbeddedCassettesAreProgrammingErrors() async throws {
        let damaged = "Damaged-\(UUID().uuidString)"
        register(Data("not a cassette".utf8), as: damaged)
        let twice = "Twice-\(UUID().uuidString)"
        register(rawCassette(entries: []), as: twice)
        register(rawCassette(entries: []), as: twice)
        let recorder = ProgrammingErrorRecorder()
        let page = ProgrammingErrors.$recorder.withValue(recorder) {
            #expect(Cassette.embedded(damaged) == nil)
            #expect(Cassette.embedded(twice) != nil)
            return CassettePage(embedded: "Missing-\(UUID().uuidString)")
        }
        #expect(page.cassette == nil)
        let response = try await page.response(to: PageRequest(url: URL(string: "be://be.localhost/index.html")!))
        #expect(response == .notFound)
        #expect(recorder.messages.count == 3)
    }

    @Test func pagesTakeTheCassetteMainByDefault() {
        let recorder = ProgrammingErrorRecorder()
        let page = ProgrammingErrors.$recorder.withValue(recorder) {
            CassettePage()
        }
        #expect(page.index == "index.html")
        // The tests embed no cassette named Main, unless another test registered one.
        if Cassette.embedded("Main") == nil {
            #expect(recorder.messages.count == 1)
            #expect(recorder.messages.first?.contains("named Main") == true)
        }
    }
}

// MARK: - CompressionTests

struct CompressionTests {
    /// A script of `count` lines, which compresses well.
    static func script(_ count: Int, name: String = "app") -> Data {
        Data(
            (0 ..< count).map { "export function \(name)\($0)() { return document.querySelector('#item-\($0)') }\n" }
                .joined().utf8
        )
    }

    /// A page of `count` small, alike HTML files, which a dictionary helps.
    static func pages(_ count: Int, in directory: URL) throws {
        for index in 0 ..< count {
            let html = """
            <!DOCTYPE html>
            <html lang="en"><head><meta charset="utf-8"><link rel="stylesheet" href="../assets/style.css">
            <title>Page \(index)</title></head><body><main class="content"><h1>Page \(index)</h1></main></body></html>
            """
            try Data(html.utf8).write(to: directory.appending(path: "page\(index).html"))
        }
    }

    @Test func compressesTextAndStoresWhatsAlreadyCompressed() throws {
        let fixture = try Fixture()
        let script = Self.script(2000)
        try script.write(to: fixture.page.appending(path: "assets/big.js"))
        try script.write(to: fixture.page.appending(path: "assets/photo.png"))
        let url = try fixture.pack()
        let reader = try CassetteReader(Data(contentsOf: url))
        let entries = Dictionary(uniqueKeysWithValues: reader.entries.map { ($0.path, $0) })
        let big = try #require(entries["assets/big.js"])
        #expect(big.method == .lz4)
        #expect(big.storedRange.count < script.count / 4)
        #expect(entries["assets/photo.png"]?.method == .stored)
        // Too short to be shorter.
        #expect(entries["assets/app.js"]?.method == .stored)
        let cassette = try Cassette(contentsOf: url)
        #expect(cassette.contents(at: "assets/big.js") == script)
        #expect(cassette.contents(at: "assets/photo.png") == script)
    }

    @Test func smallAlikeFilesShareADictionary() throws {
        let fixture = try Fixture()
        let directory = fixture.page.appending(path: "pages")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.pages(60, in: directory)
        let url = try fixture.pack()
        let data = try Data(contentsOf: url)
        let reader = try CassetteReader(data)
        #expect(!reader.dictionary.isEmpty)
        #expect(reader.dictionary.count <= LZ4.dictionaryLimit)
        // The dictionary comes between the header and the table.
        #expect(Array(data[34 ..< 36]) == [0xC0, 0x04])
        let cassette = try Cassette(contentsOf: url)
        for index in 0 ..< 60 {
            let path = "pages/page\(index).html"
            #expect(cassette
                .contents(at: path) == (try? Data(contentsOf: directory.appending(path: "page\(index).html"))))
        }
        #expect(reader.entries.filter { $0.path.hasPrefix("pages/") }.allSatisfy { $0.method == .lz4 })
    }

    @Test func filesThatCompressWellOnTheirOwnShareADictionaryToo() throws {
        let fixture = try Fixture()
        let directory = fixture.page.appending(path: "styles")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Each file repeats its first rule, so that its start compresses to less than half on its own.
        for index in 0 ..< 60 {
            let rule = ".theme-component-wrapper > .card-container { display: grid; gap: 12px; }\n"
            let css = String(repeating: rule, count: 4) + ".page-\(index) { order: \(index); }\n"
            try Data(css.utf8).write(to: directory.appending(path: "page\(index).css"))
        }
        let url = try fixture.pack()
        let reader = try CassetteReader(Data(contentsOf: url))
        #expect(!reader.dictionary.isEmpty)
        let cassette = try Cassette(contentsOf: url)
        for index in 0 ..< 60 {
            let file = directory.appending(path: "page\(index).css")
            #expect(cassette.contents(at: "styles/page\(index).css") == (try? Data(contentsOf: file)))
        }
    }

    @Test func readsHandWrittenLZ4Entries() throws {
        let dictionary = Data("export function shared() { return 'a dictionary' }\n".utf8)
        let original = Self.script(50) + dictionary
        let block = try #require(LZ4.Compressor().compress(original, dictionary: dictionary))
        let data = rawCassette(
            dictionary: dictionary,
            entries: [RawEntry(path: "a.js", method: 1, content: block, original: original)]
        )
        let cassette = try Cassette(data: data)
        #expect(cassette.contents(at: "a.js") == original)
        // Without the dictionary, the block refers to bytes that aren't there.
        let without = try Cassette(data: rawCassette(
            entries: [RawEntry(path: "a.js", method: 1, content: block, original: original)]
        ))
        #expect(without.contents(at: "a.js") == nil)
    }

    @Test func damagedBlocksAreFound() async throws {
        let fixture = try Fixture()
        try Self.script(2000).write(to: fixture.page.appending(path: "assets/big.js"))
        var data = try Data(contentsOf: fixture.pack())
        let entry = try #require(CassetteReader(data).entries.first { $0.path == "assets/big.js" })
        #expect(entry.method == .lz4)
        // Every token asks for more literals than the block has.
        data.replaceSubrange(entry.storedRange, with: Data(repeating: 0xFF, count: entry.storedRange.count))
        let cassette = try Cassette(data: data)
        #expect(cassette.contents(at: "assets/big.js") == nil)
        #expect(cassette.contents(at: "index.html") == Data("<p>index</p>".utf8))
        let page = CassettePage(cassette)
        let response = try await page
            .response(to: PageRequest(url: #require(URL(string: "be://be.localhost/assets/big.js"))))
        #expect(response.status == 500)
        #expect(throws: CassetteFormatError.self) {
            try CassetteExtractor.extract(data, to: fixture.base.appending(path: "Unpacked"), replacing: false)
        }
    }

    @Test func onlyUnpackingChecksTheCRC32() throws {
        let original = Self.script(50)
        let block = try #require(LZ4.Compressor().compress(original))
        var other = original
        other[10] ^= 0x01
        // The entry's CRC-32 and length are those of another content of the same length.
        let data = rawCassette(entries: [RawEntry(path: "a.js", method: 1, content: block, original: other)])
        let cassette = try Cassette(data: data)
        #expect(cassette.contents(at: "a.js") == original)
        let output = FileManager.default.temporaryDirectory.appending(path: "CassetteTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: output) }
        #expect(throws: CassetteFormatError.self) {
            try CassetteExtractor.extract(data, to: output, replacing: false)
        }
    }

    @Test func rangesOfCompressedFilesAreDecompressed() async throws {
        let fixture = try Fixture()
        let script = Self.script(2000)
        try script.write(to: fixture.page.appending(path: "assets/big.js"))
        let page = try CassettePage(Cassette(contentsOf: fixture.pack()))
        let url = try #require(URL(string: "be://be.localhost/assets/big.js"))
        let response = try await page.response(to: PageRequest(url: url, range: .between(100 ... 199)))
        #expect(response == .part(script[100 ..< 200], at: 100, of: script.count, mimeType: "text/javascript"))
        #expect(try await page.response(to: PageRequest(url: url, method: .head)).body.isEmpty)
    }

    /// Ranges are decompressed only up to their end, with and without a dictionary.
    @Test(arguments: [false, true])
    func anyRangeOfACompressedFileIsItsBytes(hasDictionary: Bool) throws {
        let fixture = try Fixture()
        let script = Self.script(300)
        try script.write(to: fixture.page.appending(path: "assets/big.js"))
        if hasDictionary {
            let directory = fixture.page.appending(path: "pages")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Self.pages(30, in: directory)
        }
        let cassette = try Cassette(contentsOf: fixture.pack())
        #expect((cassette.dictionaryLength > 0) == hasDictionary)
        for entry in cassette.reader.entries where entry.method == .lz4 {
            let content = try #require(cassette.contents(at: entry.path))
            for start in Swift.stride(from: 0, to: entry.length, by: max(1, entry.length / 9)) {
                for end in [start + 1, start + (entry.length - start) / 2, entry.length - 1, entry.length]
                    where end > start {
                    let part = cassette.contents(of: entry, in: start ..< end)
                    #expect(part == content.subdata(in: start ..< end), "\(entry.path) \(start) ..< \(end)")
                }
            }
        }
        #expect(cassette.contents(at: "assets/big.js") == script)
    }

    @Test func aRangeThatReachesDamageIsNotServed() throws {
        let fixture = try Fixture()
        try Self.script(2000).write(to: fixture.page.appending(path: "assets/big.js"))
        var data = try Data(contentsOf: fixture.pack())
        let entry = try #require(CassetteReader(data).entries.first { $0.path == "assets/big.js" })
        let half = entry.storedRange.lowerBound + entry.storedRange.count / 2 ..< entry.storedRange.upperBound
        data.replaceSubrange(half, with: Data(repeating: 0xFF, count: half.count))
        let cassette = try Cassette(data: data)
        #expect(cassette.contents(of: entry, in: 100 ..< 200) == Self.script(2000)[100 ..< 200])
        #expect(cassette.contents(of: entry, in: entry.length - 200 ..< entry.length - 100) == nil)
        #expect(cassette.contents(at: "assets/big.js") == nil)
    }

    @Test func unpackingDecompresses() throws {
        let fixture = try Fixture()
        try Self.script(2000).write(to: fixture.page.appending(path: "assets/big.js"))
        let directory = fixture.page.appending(path: "pages")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.pages(30, in: directory)
        let sources = try CassetteWriter.sources(in: fixture.page)
        let output = fixture.base.appending(path: "Unpacked")
        try CassetteExtractor.extract(Data(contentsOf: fixture.pack()), to: output, replacing: false)
        for source in sources {
            #expect(try Data(contentsOf: output.appending(path: source.path)) == Data(contentsOf: source.file))
        }
    }

    @Test func compressedCassettesAreLeftWhenNothingChanged() throws {
        let fixture = try Fixture()
        try Self.script(2000).write(to: fixture.page.appending(path: "assets/big.js"))
        let url = try fixture.pack()
        let before = try Data(contentsOf: url)
        let sources = try CassetteWriter.sources(in: fixture.page)
        #expect(try CassetteWriter.write(sources, to: url) == false)
        #expect(try CassetteWriter.write(sources, to: url, force: true))
        #expect(try Data(contentsOf: url) == before)
    }
}

// MARK: - PublicInterfaceTests

struct PublicInterfaceTests {
    @Test func packsDescribesAndExtracts() throws {
        let fixture = try Fixture()
        try CompressionTests.script(2000).write(to: fixture.page.appending(path: "assets/big.js"))
        let url = fixture.base.appending(path: "Public.cassette")
        #expect(try Cassette.pack(fixture.page, to: url, mimeTypes: ["md": "text/plain"]))
        #expect(try Cassette.pack(fixture.page, to: url, mimeTypes: ["md": "text/plain"]) == false)
        let cassette = try Cassette(contentsOf: url)
        #expect(cassette.entries.map(\.path) == cassette.paths)
        let big = try #require(cassette.entries.first { $0.path == "assets/big.js" })
        #expect(big.isCompressed)
        #expect(big.storedLength < big.length)
        #expect(cassette.entries.first { $0.path == "notes.md" }?.mimeType == "text/plain")
        let output = fixture.base.appending(path: "Out")
        try cassette.extract(to: output)
        #expect(try Data(contentsOf: output.appending(path: "assets/big.js")) == CompressionTests.script(2000))
        #expect(throws: CassetteError.self) {
            try cassette.extract(to: output)
        }
        try cassette.extract(to: output, replacing: true)
        #expect(throws: CassetteError.self) {
            try Cassette.pack(fixture.base.appending(path: "Missing"), to: url)
        }
    }
}
