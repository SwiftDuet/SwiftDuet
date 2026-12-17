import Cassette
import CassetteFormat
import CassetteWriting
import Foundation

// MARK: - Cassette + Pack

public extension Cassette {
    /// Packs all files under `directory` into a cassette archive at `destination` (matching `sd-cli cassette pack`),
    /// skipping writes if `destination` already matches.
    ///
    /// Traverses subdirectories and follows symlinks while ignoring dotfiles. Infers MIME types from extensions
    /// identically to ``LocalPage`` (unless overridden in `mimeTypes`), compressing eligible files with LZ4 and storing
    /// pre-compressed media uncompressed. Run compression off the main actor:
    ///
    /// ```swift
    /// let wrote = try await Task.detached {
    ///     try Cassette.pack(directory, to: destination)
    /// }.value
    /// ```
    ///
    /// Provided in the separate `CassettePacking` product so apps that only read cassettes omit the encoder dependency.
    ///
    /// - Parameters:
    ///   - directory: Directory tree to pack.
    ///   - destination: Output cassette file URL (replaced if rewritten).
    ///   - mimeTypes: Extension-to-MIME-type overrides (extensions without leading dots, such as `["md":
    /// "text/markdown"]`).
    ///   - force: Whether to rewrite `destination` even when its contents already match.
    /// - Returns: `true` if `destination` was written, or `false` if an existing cassette already matched.
    /// - Throws: ``CassetteError`` on unreadable inputs, invalid cassette paths, or write failures.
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
