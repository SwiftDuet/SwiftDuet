import CassetteFormat
import CassetteRegistry
import Foundation
import SwiftDuet

// MARK: - Cassette

/// An archive of the files of one or more pages, such as one embedded in the executable.
///
/// A cassette holds files by their paths, such as `index.html` and `assets/app.js`, each with its MIME type, in a small
/// format of SwiftDuet's own. Most files are compressed with LZ4, which decompresses faster than a disk reads; media
/// are stored as they are. ``CassettePage`` serves a page from one.
///
/// `sd-cli cassette` packs a directory into a cassette, and writes a C file beside it that embeds it in the
/// executable with `#embed` and registers it under its name before `main` runs. The C compiler copies the bytes without
/// reading them as code, so cassettes of hundreds of mebibytes are embedded in seconds. Keep the cassette and its C
/// file in a C target of the package, which the application's target depends on:
///
/// ```text
/// Sources/WebCassette/
///     Main/                  the page's files, excluded from the target
///     Main.cassette          written by sd-cli cassette
///     Main.cassette.c        written by sd-cli cassette
///     include/               needed by SwiftPM, even if empty
/// ```
///
/// ```swift
/// .target(
///     name: "WebCassette",
///     dependencies: [.product(name: "Cassette", package: "SwiftDuet")],
///     exclude: ["Main"]
/// ),
/// .executableTarget(name: "App", dependencies: [
///     .product(name: "SwiftDuet", package: "SwiftDuet"),
///     .product(name: "Cassette", package: "SwiftDuet"),
///     "WebCassette",
/// ]),
/// ```
///
/// Pack the directories again whenever their files change, from the package's directory:
///
/// ```text
/// swift package --allow-writing-to-package-directory sd-cli cassette
/// ```
///
/// The application then finds the cassette by its name:
///
/// ```swift
/// let cassette = Cassette.embedded("Main")
/// ```
///
/// A cassette can also be read from a file, such as one beside the executable, with ``init(contentsOf:)``.
///
/// Two cassettes are equal only if they're the same instance: ``embedded(_:)`` gives the same one for a name every
/// time.
public final class Cassette: Sendable, Hashable, CustomStringConvertible {
    /// The cassette's bytes.
    let data: Data
    /// The cassette's table, read.
    let reader: CassetteReader
    /// The entries, by path.
    private let entriesByPath: [String: CassetteEntry]
    /// A short description of where the cassette comes from, for messages.
    private let origin: String

    /// The paths of the cassette's files, such as `assets/app.js`, sorted by their bytes.
    public let paths: [String]

    /// Reads the cassette in the given data.
    ///
    /// The cassette's table is read and checked at once, so a damaged cassette is refused here rather than answered
    /// wrongly later. The data is kept, without being copied.
    ///
    /// ```swift
    /// let cassette = try Cassette(data: downloaded)
    /// ```
    ///
    /// - Parameter data: The bytes of a cassette.
    /// - Throws: ``CassetteError`` if the data isn't a cassette, is damaged, or uses what this version of SwiftDuet
    /// doesn't know, such as a compression method that came later.
    public convenience init(data: Data) throws {
        try self.init(data: data, origin: "a cassette of \(data.count) bytes")
    }

    /// Reads the cassette in the given file, which is mapped into memory rather than read whole.
    ///
    /// ```swift
    /// let file = Bundle.main.url(forResource: "Main", withExtension: "cassette")!
    /// let cassette = try Cassette(contentsOf: file)
    /// ```
    ///
    /// - Parameter url: The file URL of a cassette.
    /// - Throws: ``CassetteError`` if the file can't be read, or isn't a cassette that this version of SwiftDuet reads.
    public convenience init(contentsOf url: URL) throws {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .alwaysMapped)
        }
        catch {
            throw CassetteError(description: "\(url.path) can't be read: \(error.localizedDescription)")
        }
        try self.init(data: data, origin: url.path)
    }

    /// Reads the cassette in `data`, which comes from `origin`.
    fileprivate init(data: Data, origin: String) throws {
        let reader: CassetteReader
        do {
            reader = try CassetteReader(data)
        }
        catch let error as CassetteFormatError {
            throw CassetteError(description: "\(origin): \(error.message)")
        }
        self.data = data
        self.reader = reader
        self.origin = origin
        paths = reader.entries.map(\.path)
        entriesByPath = Dictionary(reader.entries.map { ($0.path, $0) }) { first, _ in first }
    }

    /// A description of the cassette, with where it comes from and its number of files.
    public var description: String {
        "Cassette(\(origin), \(paths.count) files)"
    }

    /// Returns the content of the file at the given path, or `nil` if the cassette has none there, or its compressed
    /// content can't be decompressed.
    ///
    /// The content is copied out of the cassette, or decompressed. It isn't checked against the CRC-32 that the
    /// cassette records for it, which is there to compare files: a damaged block that still decompresses to the file's
    /// length gives what it decompresses to.
    ///
    /// ```swift
    /// let script = cassette.contents(at: "assets/app.js")
    /// ```
    ///
    /// - Parameter path: The file's path, such as `assets/app.js`, without a `/` at its start.
    /// - Returns: The file's content, or `nil`.
    public func contents(at path: String) -> Data? {
        entry(at: path).flatMap { contents(of: $0, in: 0 ..< $0.length) }
    }

    /// Returns the MIME type of the file at the given path, or `nil` if the cassette has none there.
    ///
    /// `sd-cli cassette` records each file's type when it packs it, from its extension, as ``LocalPage`` would
    /// serve it, or as its `--mime` option says.
    ///
    /// - Parameter path: The file's path, such as `assets/app.js`, without a `/` at its start.
    /// - Returns: The file's MIME type, such as `text/javascript`, or `nil`.
    public func mimeType(at path: String) -> String? {
        entry(at: path)?.mimeType
    }

    /// The entry at `path`, or `nil`. Paths are compared as Swift compares strings, so a path in another Unicode
    /// normalisation finds the same entry.
    func entry(at path: String) -> CassetteEntry? {
        entriesByPath[path]
    }

    /// The bytes `range` of `entry`'s content: copied out of the cassette, or, for a compressed entry, decompressed
    /// whole. `nil` if the entry's block can't be decompressed to its length.
    func contents(of entry: CassetteEntry, in range: Range<Int>) -> Data? {
        switch entry.method {
        case .stored:
            let start = data.startIndex + entry.storedRange.lowerBound
            return data.subdata(in: start + range.lowerBound ..< start + range.upperBound)
        case .lz4:
            guard let content = reader.decompress(entry, in: data) else {
                return nil
            }
            return range == 0 ..< entry.length ? content : content.subdata(in: range)
        }
    }

    /// Returns a Boolean value that indicates whether two cassettes are the same instance.
    ///
    /// - Parameters:
    ///   - lhs: A cassette.
    ///   - rhs: Another cassette.
    /// - Returns: `true` if they're the same instance.
    public static func == (lhs: Cassette, rhs: Cassette) -> Bool {
        lhs === rhs
    }

    /// Hashes the cassette's identity into the given hasher.
    ///
    /// - Parameter hasher: The hasher to use.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

// MARK: - Cassette + Entries

public extension Cassette {
    /// A file of a cassette, as its table describes it.
    struct Entry: Sendable, Hashable {
        /// The file's path, such as `assets/app.js`.
        public let path: String
        /// The file's MIME type, such as `text/javascript`.
        public let mimeType: String
        /// The file's length, in bytes.
        public let length: Int
        /// The bytes that the file takes in the cassette: its length, or less if it's compressed.
        public let storedLength: Int
        /// Whether the file is compressed, with LZ4.
        public let isCompressed: Bool
        /// The CRC-32 of the file's content, that of zlib, PNG and ZIP.
        public let crc32: UInt32
    }

    /// The cassette's files, sorted by their paths' bytes, as ``paths`` is.
    ///
    /// ```swift
    /// let saved = cassette.entries.reduce(0) { $0 + $1.length - $1.storedLength }
    /// ```
    var entries: [Entry] {
        reader.entries.map { entry in
            Entry(
                path: entry.path,
                mimeType: entry.mimeType,
                length: entry.length,
                storedLength: entry.storedRange.count,
                isCompressed: entry.method != .stored,
                crc32: entry.checksum
            )
        }
    }

    /// The length of the dictionary that the cassette's compressed files share, in bytes, or 0 if it has none.
    var dictionaryLength: Int {
        reader.dictionary.count
    }

    /// Writes every file of the cassette into the given directory, creating it and the subdirectories that the paths
    /// need, as `sd-cli cassette unpack` does.
    ///
    /// Each file's content is checked against its CRC-32 as it's written.
    ///
    /// ```swift
    /// try cassette.extract(to: URL(filePath: "/tmp/Main"))
    /// ```
    ///
    /// - Parameters:
    ///   - directory: The directory to write into.
    ///   - replacing: Whether to replace the files that are already there; otherwise, a file that's there stops the
    /// extraction before anything is written. `false` by default.
    /// - Throws: ``CassetteError`` if a file is already there and `replacing` is `false`, a file's content is damaged,
    /// or a file can't be written.
    func extract(to directory: URL, replacing: Bool = false) throws {
        do {
            try CassetteExtractor.extract(data, to: directory, replacing: replacing)
        }
        catch let error as CassetteFormatError {
            throw CassetteError(description: error.message)
        }
    }

    /// Packs the files of a directory into a cassette file, as `sd-cli cassette pack` does, unless the cassette there
    /// already holds them.
    ///
    /// Every file in the directory and its subdirectories is packed, following symbolic links, except those whose names
    /// start with a dot. Each gets the MIME type of its extension, as ``LocalPage`` serves it, unless
    /// `mimeTypes` gives another, and is compressed with LZ4 unless it's of a type that's already compressed, such as
    /// PNG or video. Compression takes most of the time, so call this method away from the main actor:
    ///
    /// ```swift
    /// let wrote = try await Task.detached {
    ///     try Cassette.pack(directory, to: destination)
    /// }.value
    /// ```
    ///
    /// - Parameters:
    ///   - directory: The directory to pack.
    ///   - destination: The cassette file to write, which is replaced.
    ///   - mimeTypes: MIME types by file name extension, without the dot, such as `["md": "text/markdown"]`, that take
    /// the place of SwiftDuet's.
    ///   - force: Whether to write the cassette even if the one at `destination` already holds the same files.
    /// - Returns: `true` if the cassette was written, or `false` if the one at `destination` already held the files.
    /// - Throws: ``CassetteError`` if the directory can't be read, a name can't be a path in a cassette, or the
    /// cassette can't be written.
    @discardableResult
    static func pack(
        _ directory: URL,
        to destination: URL,
        mimeTypes: [String: String] = [:],
        force: Bool = false
    ) throws -> Bool {
        do {
            let sources = try CassetteWriter.sources(in: directory, mimeTypes: mimeTypes)
            return try CassetteWriter.write(sources, to: destination, force: force)
        }
        catch let error as CassetteFormatError {
            throw CassetteError(description: error.message)
        }
    }
}

// MARK: - Cassette + Embedded

public extension Cassette {
    /// The cassettes embedded in the executable, read once each.
    private static let embeddedCassettes = EmbeddedCassettes()

    /// The names of the cassettes embedded in the executable, sorted.
    ///
    /// They're the names of the cassettes whose C files, written by `sd-cli cassette`, are linked into the executable,
    /// such as `Main` for `Main.cassette.c`.
    static var embeddedNames: [String] {
        embeddedCassettes.names
    }

    /// Returns the cassette embedded in the executable under the given name, or `nil` if there's none.
    ///
    /// The cassette is read the first time it's asked for, and the same instance is given every time after. Its bytes
    /// stay where they are in the executable, without being copied.
    ///
    /// ```swift
    /// guard let cassette = Cassette.embedded("Main") else { … }
    /// ```
    ///
    /// Two embedded cassettes with the same name are a programming error: one of them is given. An embedded cassette
    /// that can't be read, which only a damaged executable or a C file from another version of SwiftDuet gives, is a
    /// programming error too, and gives `nil`.
    ///
    /// - Parameter name: The cassette's name, its file's name without `.cassette`, such as `Main`.
    /// - Returns: The cassette, or `nil` if the executable has none with that name.
    static func embedded(_ name: String) -> Cassette? {
        embeddedCassettes.cassette(named: name)
    }
}

// MARK: - EmbeddedCassettes

/// The cassettes registered by the C files linked into the executable, read when they're first asked for.
private final class EmbeddedCassettes: @unchecked Sendable {
    /// Guards ``read``.
    private let lock = NSLock()
    /// The cassettes read so far, by name; `nil` for a name whose cassette can't be read.
    private var read: [String: Cassette?] = [:]

    /// The registered nodes, from the last registered to the first.
    private var nodes: [UnsafePointer<swiftduet_cassette_node>] {
        var nodes: [UnsafePointer<swiftduet_cassette_node>] = []
        var node = swiftduet_cassette_last()
        while let current = node {
            nodes.append(current)
            node = UnsafePointer(current.pointee.next)
        }
        return nodes
    }

    /// The names of the registered cassettes, sorted, each once.
    var names: [String] {
        Set(nodes.map { String(cString: $0.pointee.name) }).sorted()
    }

    /// The cassette registered as `name`, read the first time it's asked for.
    func cassette(named name: String) -> Cassette? {
        lock.withLock { () -> Cassette? in
            if let cassette = read[name] {
                return cassette
            }
            let matches = nodes.filter { String(cString: $0.pointee.name) == name }
            guard let node = matches.first else {
                return nil
            }
            if matches.count > 1 {
                programmingError("the executable embeds \(matches.count) cassettes named \(name)")
            }
            let data = Data(
                bytesNoCopy: UnsafeMutableRawPointer(mutating: node.pointee.bytes),
                count: node.pointee.length,
                deallocator: .none
            )
            let cassette: Cassette?
            do {
                cassette = try Cassette(data: data, origin: "the embedded cassette \(name)")
            }
            catch {
                programmingError("\(error)")
                cassette = nil
            }
            read[name] = .some(cassette)
            return cassette
        }
    }
}

// MARK: - CassetteError

/// The error of a cassette that can't be read.
public struct CassetteError: Error, Hashable, CustomStringConvertible {
    /// What's wrong, such as `Main.cassette: the data isn't a cassette`.
    public let description: String
}
