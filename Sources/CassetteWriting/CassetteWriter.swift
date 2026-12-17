import CassetteFormat
import Foundation
import MIMETypes

// MARK: - CassetteWriter

/// Packs directory contents into cassettes.
package enum CassetteWriter {
    /// A source file to pack into a cassette.
    package struct Source: Hashable, Sendable {
        /// The entry's normalised path within the cassette, such as `assets/app.js`.
        package let path: String
        /// The entry's MIME type.
        package let mimeType: String
        /// The file URL to read.
        package let file: URL

        /// Creates a source with the given path, MIME type, and file URL.
        package init(path: String, mimeType: String, file: URL) {
            self.path = path
            self.mimeType = mimeType
            self.file = file
        }
    }

    /// The chunk size, in bytes, used when streaming file contents.
    private static let chunkLength = 1 << 20
    /// The maximum file size, in bytes, eligible for compression. Larger files are stored uncompressed so byte-range
    /// requests can serve slices without decompressing the entire file.
    package static let compressionLimit = 16 << 20
    /// The maximum number of leading bytes sampled from a file for the shared dictionary.
    private static let sampleLimit = 4 << 10
    /// The minimum sample size, in bytes, taken from a file for the shared dictionary.
    private static let sampleMinimum = 256
    /// Lowercase MIME types (without parameters) whose payloads are already compressed and stored without attempting
    /// LZ4 compression. Audio and video types are also excluded by top-level type prefix.
    private static let compressedTypes: Set = [
        "image/png",
        "image/apng",
        "image/jpeg",
        "image/gif",
        "image/webp",
        "image/avif",
        "image/heic",
        "image/heif",
        "image/jxl",
        "image/jp2",
        "font/woff",
        "font/woff2",
        "application/zip",
        "application/gzip",
        "application/zstd",
        "application/x-7z-compressed",
        "application/x-bzip2",
        "application/x-xz",
        "application/vnd.rar",
    ]

    /// Recursively collects the files under `directory`, sorted in cassette table order and paired with their MIME
    /// types.
    ///
    /// Symbolic links are followed. Names that start with a dot, such as `.DS_Store`, are left out. Each path is in
    /// normalisation form C, as a cassette's paths are. The MIME types are SwiftDuet's own, never the system's type
    /// database's, so that packing the same files gives the same cassette on every machine; an extension that SwiftDuet
    /// doesn't know is `application/octet-stream`, unless `mimeTypes` gives its type.
    ///
    /// - Parameters:
    ///   - directory: The root directory to pack.
    ///   - mimeTypes: Extension-to-MIME-type overrides, keyed by extension without a leading dot.
    /// - Returns: The discovered sources sorted by cassette path order.
    /// - Throws: ``CassetteFormatError`` if the directory cannot be read, a file name cannot form a valid cassette
    /// path, two files collapse to the same path after normalisation, or a symbolic link forms a cycle.
    package static func sources(in directory: URL, mimeTypes: [String: String] = [:]) throws -> [Source] {
        let overrides = Dictionary(mimeTypes.map { ($0.key.lowercased(), $0.value) }) { _, last in last }
        for (fileExtension, type) in overrides where !CassetteFormat.isValidMIMEType(type) {
            throw CassetteFormatError(.files, "the MIME type \"\(type)\" for .\(fileExtension) isn't printable ASCII")
        }
        var sources: [Source] = []
        try collect(directory, path: [], visited: [], into: &sources) { name in
            let fileExtension = URL(fileURLWithPath: name, isDirectory: false).pathExtension.lowercased()
            // Only SwiftDuet's own types, not the system's, so that the cassette is the same on every machine.
            return overrides[fileExtension] ?? MIMEType.forExtension(fileExtension, consultsSystem: false)
        }
        sources.sort { CassetteFormat.precedes($0.path, $1.path) }
        for (previous, next) in zip(sources, sources.dropFirst()) where previous.path == next.path {
            throw CassetteFormatError(
                .files,
                "\(previous.file.path) and \(next.file.path) have the same path once normalised: \(next.path)"
            )
        }
        return sources
    }

    /// Recursively appends files under `directory` (at cassette path segments `path`) to `sources`. `visited` tracks
    /// resolved ancestor directories to detect symbolic link cycles.
    private static func collect(
        _ directory: URL,
        path: [String],
        visited: Set<String>,
        into sources: inout [Source],
        mimeType: (String) -> String
    ) throws {
        let resolved = directory.resolvingSymlinksInPath().standardizedFileURL.path
        guard !visited.contains(resolved) else {
            throw CassetteFormatError(.files, "\(directory.path) is a symbolic link to a directory above it")
        }
        let contents: [URL]
        do {
            contents = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        }
        catch {
            throw CassetteFormatError(
                .files,
                "the directory \(directory.path) can't be read: \(error.localizedDescription)"
            )
        }
        for item in contents {
            let name = item.lastPathComponent
            guard !name.hasPrefix(".") else {
                continue
            }
            let itemPath = path + [name.precomposedStringWithCanonicalMapping]
            let joined = itemPath.joined(separator: "/")
            guard CassetteFormat.isValidPath(joined) else {
                throw CassetteFormatError(.files, "\(item.path) has a name that a cassette can't hold")
            }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: item.path, isDirectory: &isDirectory) else {
                throw CassetteFormatError(.files, "\(item.path) is a symbolic link to nothing")
            }
            if isDirectory.boolValue {
                try collect(
                    item,
                    path: itemPath,
                    visited: visited.union([resolved]),
                    into: &sources,
                    mimeType: mimeType
                )
            }
            else {
                sources.append(Source(path: joined, mimeType: mimeType(name), file: item))
            }
        }
    }

    /// Writes a cassette containing `sources` to `destination`, unless an existing cassette there already matches them.
    ///
    /// If `destination` already holds a cassette matching all sources (and `force` is `false`), it is left untouched so
    /// its modification timestamp does not trigger unnecessary rebuilds. Differences are checked from cheapest to most
    /// expensive: missing source entries, extra cassette entries, file size mismatches (from file-system metadata
    /// without reading the file), MIME type mismatches, and finally CRC-32 mismatches computed one file at a time.
    /// Packing is deterministic, so an identical cassette requires no rewrite.
    ///
    /// Eligible files are compressed in parallel using LZ4 at its highest compression level (decompression speed does
    /// not depend on compression level). Empty files, files exceeding ``compressionLimit``, already-compressed formats
    /// (such as PNG, WOFF2, audio, or video), and files that do not shrink under compression are stored verbatim.
    /// Compressed blocks may reference a shared dictionary of up to 64 KiB built from leading file samples, which
    /// improves compression across many small web assets; the dictionary is emitted only when it yields a net size
    /// reduction.
    ///
    /// The stored files are copied a mebibyte at a time, so the cassette is never in memory whole: only the blocks are.
    /// It's written beside `destination` first and then moved there in one step, replacing the one before, so a
    /// cassette that fails to be written leaves the one before. A directory at `destination` is never replaced.
    ///
    /// - Parameters:
    ///   - sources: The files, sorted by their paths, with no two alike, as ``sources(in:mimeTypes:)`` gives them.
    ///   - destination: Where to write the cassette.
    ///   - force: Whether to write the cassette even if the one at `destination` already holds the files.
    /// - Returns: `true` if the cassette was written, or `false` if the one at `destination` already held the files.
    /// - Throws: ``CassetteFormatError`` when a source is invalid, out of order, inside another source's path, can't be
    /// read or changes while it's read, or the cassette can't be written.
    @discardableResult
    package static func write(_ sources: [Source], to destination: URL, force: Bool = false) throws -> Bool {
        for source in sources {
            guard CassetteFormat.isValidPath(source.path) else {
                throw CassetteFormatError(.files, "\"\(source.path)\" can't be a path in a cassette")
            }
            guard CassetteFormat.isValidMIMEType(source.mimeType) else {
                throw CassetteFormatError(.files, "the MIME type of \(source.path) isn't printable ASCII")
            }
        }
        for (previous, next) in zip(sources, sources.dropFirst()) where !CassetteFormat.precedes(
            previous.path,
            next.path
        ) {
            throw CassetteFormatError(.files, "the sources \(previous.path) and \(next.path) are out of order")
        }
        var paths = CassettePaths()
        for source in sources {
            if let file = paths.insert(source.path) {
                throw CassetteFormatError(.files, "the source \(source.path) is inside \(file), which is a file")
            }
        }
        let lengths = try sources.map(length(of:))
        var known = [UInt32?](repeating: nil, count: sources.count)
        if !force, try holds(sources, lengths: lengths, checksums: &known, at: destination) {
            return false
        }
        let checksums = try sources.indices.map { index in
            try known[index] ?? checksum(of: sources[index], length: lengths[index])
        }
        let (dictionary, blocks) = try compress(sources, lengths: lengths, checksums: checksums)
        var table = Data()
        var offset = 0
        for (index, source) in sources.enumerated() {
            let block = blocks[index]
            let stored = block?.count ?? lengths[index]
            var fields = Data()
            try fields.appendRecord(.path, Data(source.path.utf8))
            try fields.appendRecord(.mimeType, Data(source.mimeType.utf8))
            try fields.appendRecord(.method, Data([(block == nil ? CassetteMethod.stored : .lz4).rawValue]))
            try fields.appendRecord(.offset, .bigEndian(UInt64(offset)))
            try fields.appendRecord(.storedLength, .bigEndian(UInt64(stored)))
            try fields.appendRecord(.length, .bigEndian(UInt64(lengths[index])))
            try fields.appendRecord(.checksum, .bigEndian(checksums[index]))
            do {
                try table.appendRecord(.entry, fields)
            }
            catch {
                throw CassetteFormatError(
                    .files,
                    "the path and MIME type of \(source.path) are too long for a cassette"
                )
            }
            offset += stored
        }
        var fields = Data()
        try fields.appendRecord(.magic, Data(CassetteFormat.magic))
        try fields.appendRecord(.version, .bigEndian(CassetteFormat.version))
        try fields.appendRecord(.tableLength, .bigEndian(UInt64(table.count)))
        var header = Data()
        try header.appendRecord(.header, fields)
        if !dictionary.isEmpty {
            try header.appendRecord(.dictionary, dictionary)
        }
        try header.appendRecord(.table, table)
        // The data record's tag and length; its value, the files, is written after them.
        header.append(.bigEndian(CassetteTag.data.rawValue))
        header.append(.bigEndian(UInt64(offset)))

        let partial = destination.deletingLastPathComponent()
            .appendingPathComponent("." + destination.lastPathComponent + ".partial", isDirectory: false)
        guard FileManager.default.createFile(atPath: partial.path, contents: nil) else {
            throw CassetteFormatError(.files, "\(partial.path) can't be created")
        }
        do {
            let output = try FileHandle(forWritingTo: partial)
            defer { try? output.close() }
            try output.write(contentsOf: header)
            for (index, source) in sources.enumerated() {
                if let block = blocks[index] {
                    try output.write(contentsOf: block)
                    continue
                }
                let (length, checksum) = (lengths[index], checksums[index])
                try withHandle(source.file) { input in
                    var crc = CRC32()
                    var remaining = length
                    while remaining > 0 {
                        let chunk = try input.read(upToCount: min(chunkLength, remaining)) ?? Data()
                        guard !chunk.isEmpty else {
                            throw CassetteFormatError(.files, "\(source.file.path) changed while it was packed")
                        }
                        chunk.withUnsafeBytes { crc.update($0) }
                        try output.write(contentsOf: chunk)
                        remaining -= chunk.count
                    }
                    guard try input.read(upToCount: 1)?.isEmpty ?? true, crc.value == checksum else {
                        throw CassetteFormatError(.files, "\(source.file.path) changed while it was packed")
                    }
                }
            }
            try output.synchronize()
            try output.close()
            try FileReplacement.move(partial, to: destination)
            return true
        }
        catch {
            try? FileManager.default.removeItem(at: partial)
            if let error = error as? CassetteFormatError {
                throw error
            }
            throw CassetteFormatError(.files, "\(destination.path) can't be written: \(error.localizedDescription)")
        }
    }

    /// Builds an optional shared LZ4 dictionary and compresses each eligible source in `sources`, returning `nil` for
    /// sources that should be stored verbatim. Sources must still match `lengths` and `checksums`.
    private static func compress(
        _ sources: [Source],
        lengths: [Int],
        checksums: [UInt32]
    ) throws -> (dictionary: Data, blocks: [Data?]) {
        let candidates = sources.indices.filter { index in
            lengths[index] > 0 && lengths[index] <= compressionLimit && isCompressible(sources[index].mimeType)
        }
        let samples = try dictionary(of: candidates.map { (sources[$0], lengths[$0]) })
        // Each iteration initialises only its own element.
        nonisolated(unsafe) let results = UnsafeMutableBufferPointer<Result<(plain: Data?, shared: Data?), any Error>>
            .allocate(capacity: candidates.count)
        defer { results.deallocate() }
        DispatchQueue.concurrentPerform(iterations: candidates.count) { position in
            let index = candidates[position]
            let source = sources[index]
            let result = Result<(plain: Data?, shared: Data?), any Error> {
                let content = try withHandle(source.file) { input in
                    try input.read(upToCount: lengths[index] + 1) ?? Data()
                }
                var crc = CRC32()
                content.withUnsafeBytes { crc.update($0) }
                guard content.count == lengths[index], crc.value == checksums[index] else {
                    throw CassetteFormatError(.files, "\(source.file.path) changed while it was packed")
                }
                let compressor = LZ4.Compressor()
                let plain = compressor.compress(content)
                let shared = samples.isEmpty ? nil : compressor.compress(content, dictionary: samples)
                return (plain, shared)
            }
            (results.baseAddress! + position).initialize(to: result)
        }
        defer { results.baseAddress!.deinitialize(count: candidates.count) }
        var plain = [Data?](repeating: nil, count: sources.count)
        var shared = plain
        for (position, index) in candidates.enumerated() {
            (plain[index], shared[index]) = try results[position].get()
        }
        // The dictionary is kept only if the blocks that use it, with it, are shorter than those that don't.
        func total(_ blocks: [Data?]) -> Int {
            zip(blocks, lengths).reduce(0) { $0 + ($1.0?.count ?? $1.1) }
        }
        if !samples.isEmpty, total(shared) + samples.count < total(plain) {
            return (samples, shared)
        }
        return (Data(), plain)
    }

    /// Builds a shared LZ4 dictionary (up to 64 KiB) from evenly distributed leading samples of `files`.
    ///
    /// Samples that already compress well against the dictionary so far are skipped so near-identical files do not
    /// crowd out useful patterns. Returns empty data when fewer than two files are eligible. Leading bytes of web
    /// assets share common prologues such as `<!DOCTYPE html>`, licence headers, and imports that LZ4 cannot otherwise
    /// match within a single file.
    private static func dictionary(of files: [(source: Source, length: Int)]) throws -> Data {
        guard files.count >= 2 else {
            return Data()
        }
        let sampleLength = min(max(LZ4.dictionaryLimit / files.count, sampleMinimum), sampleLimit)
        let count = min(files.count, LZ4.dictionaryLimit / sampleLength)
        let compressor = LZ4.Compressor()
        var dictionary = Data()
        for position in 0 ..< count {
            let (source, length) = files[position * files.count / count]
            let sample = try withHandle(source.file) { input in
                try input.read(upToCount: min(sampleLength, length)) ?? Data()
            }
            guard dictionary.count + sample.count <= LZ4.dictionaryLimit else {
                break
            }
            // A start that the dictionary so far already holds most of compresses, against it, to less than half of
            // what it compresses to on its own: a start that's only repetitive in itself still goes in.
            if !dictionary.isEmpty, let shared = compressor.compress(sample, dictionary: dictionary),
               shared.count < (compressor.compress(sample)?.count ?? sample.count) / 2 {
                continue
            }
            dictionary.append(sample)
        }
        return dictionary
    }

    /// Returns `true` if files of `mimeType` are worth attempting to compress (that is, not already a compressed
    /// format).
    private static func isCompressible(_ mimeType: String) -> Bool {
        let type = mimeType.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces).lowercased()
        return !type.hasPrefix("audio/") && !type.hasPrefix("video/") && !compressedTypes.contains(type)
    }

    /// Returns the byte length of `source`'s file from file-system metadata (following symbolic links) without reading
    /// its contents.
    private static func length(of source: Source) throws -> Int {
        do {
            let attributes = try FileManager.default
                .attributesOfItem(atPath: source.file.resolvingSymlinksInPath().path)
            guard let size = (attributes[.size] as? NSNumber)?.intValue else {
                throw CassetteFormatError(.files, "\(source.file.path) has no length")
            }
            return size
        }
        catch let error as CassetteFormatError {
            throw error
        }
        catch {
            throw CassetteFormatError(.files, "\(source.file.path) can't be read: \(error.localizedDescription)")
        }
    }

    /// Computes the CRC-32 checksum of `source`'s file in 1 MiB chunks, verifying that it still contains `length`
    /// bytes.
    private static func checksum(of source: Source, length: Int) throws -> UInt32 {
        try withHandle(source.file) { input in
            var crc = CRC32()
            var read = 0
            while let chunk = try input.read(upToCount: chunkLength), !chunk.isEmpty {
                chunk.withUnsafeBytes { crc.update($0) }
                read += chunk.count
            }
            guard read == length else {
                throw CassetteFormatError(.files, "\(source.file.path) changed while it was packed")
            }
            return crc.value
        }
    }

    /// Returns `true` if the cassette at `destination` already matches `sources` and `lengths`.
    ///
    /// Returns `false` if `destination` does not exist, cannot be parsed, or differs in missing sources, extra entries,
    /// file lengths, MIME types, or CRC-32 checksums (checked in that order). CRC-32 checksums are computed lazily one
    /// file at a time only if all earlier checks pass, and computed checksums are cached in `checksums`.
    private static func holds(
        _ sources: [Source],
        lengths: [Int],
        checksums: inout [UInt32?],
        at destination: URL
    ) throws -> Bool {
        guard let data = try? Data(contentsOf: destination, options: .alwaysMapped),
              let reader = try? CassetteReader(data) else {
            return false
        }
        let entries = Dictionary(reader.entries.map { ($0.path, $0) }) { first, _ in first }
        // 1. New files.
        guard sources.allSatisfy({ entries[$0.path] != nil }) else {
            return false
        }
        // 2. Removed files: every source has an entry, so there's none if the counts are the same.
        guard entries.count == sources.count, reader.entries.count == sources.count else {
            return false
        }
        // 3. Lengths.
        guard sources.indices.allSatisfy({ entries[sources[$0].path]?.length == lengths[$0] }) else {
            return false
        }
        // 4. MIME types.
        guard sources.allSatisfy({ entries[$0.path]?.mimeType == $0.mimeType }) else {
            return false
        }
        // 5. CRC-32s.
        for index in sources.indices {
            let checksum = try checksum(of: sources[index], length: lengths[index])
            checksums[index] = checksum
            guard entries[sources[index].path]?.checksum == checksum else {
                return false
            }
        }
        return true
    }

    /// Opens `file` for reading at offset 0 and passes its `FileHandle` to `body`.
    private static func withHandle<T>(_ file: URL, _ body: (FileHandle) throws -> T) throws -> T {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: file)
        }
        catch {
            throw CassetteFormatError(.files, "\(file.path) can't be read: \(error.localizedDescription)")
        }
        defer { try? handle.close() }
        do {
            return try body(handle)
        }
        catch let error as CassetteFormatError {
            throw error
        }
        catch {
            throw CassetteFormatError(.files, "\(file.path) can't be read: \(error.localizedDescription)")
        }
    }
}

// MARK: - Data + Records

private extension Data {
    /// Returns the big-endian byte representation of `value`.
    static func bigEndian(_ value: some FixedWidthInteger) -> Data {
        Swift.withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }

    /// Appends a TLV record with `tag` and `value`, encoding the length as a 16-bit or 64-bit integer as required by
    /// the tag.
    ///
    /// Throws ``CassetteFormatError`` if `value` exceeds the maximum length for a 16-bit length field.
    mutating func appendRecord(_ tag: CassetteTag, _ value: Data) throws {
        append(.bigEndian(tag.rawValue))
        if CassetteFormat.hasLongLength(tag.rawValue) {
            append(.bigEndian(UInt64(value.count)))
        }
        else {
            guard let length = UInt16(exactly: value.count) else {
                throw CassetteFormatError(.files, "a \(tag) record of \(value.count) bytes is too long for a cassette")
            }
            append(.bigEndian(length))
        }
        append(value)
    }
}
