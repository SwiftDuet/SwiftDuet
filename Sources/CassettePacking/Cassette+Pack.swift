import Cassette
import CassetteFormat
import CassetteWriting
import Foundation

// MARK: - Cassette + Pack

public extension Cassette {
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
    /// The method is in a module of its own so that an application that only shows cassettes doesn't carry the
    /// compressor. Depend on the `CassettePacking` product, beside `Cassette`, and import both.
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
