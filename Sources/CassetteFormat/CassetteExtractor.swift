import Foundation

// MARK: - CassetteExtractor

/// Extracts all files from a cassette archive onto disk.
package enum CassetteExtractor {
    /// I/O chunk size when streaming uncompressed entries.
    private static let chunkLength = 1 << 20

    /// Writes every file of the cassette in `data` into `directory`, creating it and the subdirectories that the paths
    /// need.
    ///
    /// The paths were checked when the table was read, so none leaves `directory`; each is checked again before it's
    /// written. Each file's content, decompressed if it's compressed, is checked against its CRC-32. Each file is
    /// written beside its place first, and moved there only once it's checked, so that a damaged file leaves the one
    /// that was there, if any, and nothing in its place otherwise.
    ///
    /// - Parameters:
    ///   - data: Raw cassette bytes.
    ///   - directory: Destination directory.
    ///   - replacing: Whether to overwrite existing files; when `false`, any collision aborts extraction before writes.
    /// - Throws: ``CassetteFormatError`` if the cassette is malformed, a collision occurs when `replacing` is `false`,
    /// a CRC check fails, or writing fails.
    package static func extract(_ data: Data, to directory: URL, replacing: Bool) throws {
        let reader = try CassetteReader(data)
        let root = directory.standardizedFileURL
        let files = try reader.entries.map { entry in
            let file = root.appendingPathComponent(entry.path, isDirectory: false).standardizedFileURL
            guard file.path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/") else {
                throw CassetteFormatError(.malformed, "the entry \(entry.path) is outside the directory")
            }
            return (entry, file)
        }
        if !replacing {
            for (_, file) in files where FileManager.default.fileExists(atPath: file.path) {
                throw CassetteFormatError(.files, "\(file.path) is already there")
            }
        }
        for (entry, file) in files {
            // Each file is written beside its place, and moved there only once its content is checked, so that a
            // damaged one leaves neither an empty nor a damaged file, nor takes the place of the one there.
            let partial = file.deletingLastPathComponent()
                .appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString).partial", isDirectory: false)
            do {
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                guard FileManager.default.createFile(atPath: partial.path, contents: nil) else {
                    throw CassetteFormatError(.files, "\(file.path) can't be created")
                }
                let output = try FileHandle(forWritingTo: partial)
                defer { try? output.close() }
                switch entry.method {
                case .stored:
                    var crc = CRC32()
                    var start = entry.storedRange.lowerBound
                    while start < entry.storedRange.upperBound {
                        let end = min(start + chunkLength, entry.storedRange.upperBound)
                        let chunk = data[data.startIndex + start ..< data.startIndex + end]
                        chunk.withUnsafeBytes { crc.update($0) }
                        try output.write(contentsOf: chunk)
                        start = end
                    }
                    guard crc.value == entry.checksum else {
                        throw CassetteFormatError(.malformed, "the content of \(entry.path) is damaged")
                    }
                case .lz4:
                    guard let content = reader.decompress(entry, in: data) else {
                        throw CassetteFormatError(.malformed, "the content of \(entry.path) is damaged")
                    }
                    var crc = CRC32()
                    content.withUnsafeBytes { crc.update($0) }
                    guard crc.value == entry.checksum else {
                        throw CassetteFormatError(.malformed, "the content of \(entry.path) is damaged")
                    }
                    try output.write(contentsOf: content)
                }
                try output.close()
                try FileReplacement.move(partial, to: file)
            }
            catch let error as CassetteFormatError {
                try? FileManager.default.removeItem(at: partial)
                throw error
            }
            catch {
                try? FileManager.default.removeItem(at: partial)
                throw CassetteFormatError(.files, "\(file.path) can't be written: \(error.localizedDescription)")
            }
        }
    }
}
