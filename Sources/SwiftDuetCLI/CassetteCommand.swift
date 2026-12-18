import ArgumentParser
import CassetteFormat
import CassetteWriting
import Foundation

// MARK: - CassetteCommand

/// `sd-cli cassette`: packs directories into cassettes, lists entries, and unpacks archives.
struct CassetteCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "cassette",
        abstract: "Packs page assets into a cassette archive that can be embedded in an application executable.",
        subcommands: [Pack.self, List.self, Unpack.self]
    )
}

// MARK: - Pack

extension CassetteCommand {
    /// `sd-cli cassette pack`: packs a directory into a cassette and optionally emits the C source file that embeds it.
    struct Pack: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Packs a directory into a cassette.",
            discussion: """
            Packs every file in the directory and its subdirectories (following symlinks), skipping dotfiles. Each file \
            uses the MIME type inferred from its extension (matching SwiftDuet's LocalPage) unless overridden via \
            --mime. Files are compressed with LZ4 at maximum level using a shared dictionary unless their format is \
            already compressed (such as PNG or video), they exceed 16 MiB, or compression does not reduce size. An \
            up-to-date cassette is left untouched to avoid redundant rebuilds; repacking triggers on the first detected \
            difference (added or removed files, length, MIME type, or CRC-32 mismatch).
            """
        )

        @Argument(help: "Directory to pack.")
        var directory: String

        @Option(
            name: [.short, .long],
            help: "Output cassette path (defaults to <directory>.cassette alongside it)."
        )
        var output: String?

        @Flag(
            name: .customLong("c-source"),
            help: """
            Also write the C source file that embeds the cassette alongside it (e.g. Main.cassette.c for Main.cassette).
            """
        )
        var writesCSource = false

        @Option(
            help: """
            Registration symbol name used in the generated C source (defaults to the cassette file name without \
            .cassette).
            """
        )
        var name: String?

        @Flag(
            name: [.short, .long],
            help: "Rewrite the cassette even if its existing contents match."
        )
        var force = false

        @Option(
            help: ArgumentHelp(
                "Override the MIME type for an extension, e.g. --mime md=text/markdown (repeatable).",
                valueName: "extension=type"
            )
        )
        var mime: [String] = []

        /// Packs the directory, or prints an error and exits with failure.
        func run() throws {
            let source = URL(fileURLWithPath: directory, isDirectory: true)
            let cassette = output.map { URL(fileURLWithPath: $0, isDirectory: false) }
                ?? source.deletingLastPathComponent()
                .appendingPathComponent(
                    source.lastPathComponent + "." + CassetteFormat.fileExtension,
                    isDirectory: false
                )
            var mimeTypes: [String: String] = [:]
            for pair in mime {
                let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2, !parts[0].isEmpty else {
                    throw ValidationError("--mime takes an extension and a type, such as md=text/markdown")
                }
                mimeTypes[parts[0].hasPrefix(".") ? String(parts[0].dropFirst()) : parts[0]] = parts[1]
            }
            try reportingFailure {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory),
                      isDirectory.boolValue else {
                    throw CassetteFormatError(.files, "\(directory) isn't a directory")
                }
                let sources = try CassetteWriter.sources(in: source, mimeTypes: mimeTypes)
                let files = "\(sources.count) \(sources.count == 1 ? "file" : "files")"
                if try CassetteWriter.write(sources, to: cassette, force: force) {
                    print(ConsoleStyle.styled("Wrote \(cassette.path), with \(files)", for: .output))
                }
                else {
                    print(ConsoleStyle.styled(
                        "\(cassette.path) already holds the \(files), and is left as it is",
                        for: .output
                    ))
                }
                guard writesCSource else {
                    return
                }
                let fileName = cassette.lastPathComponent
                let suffix = "." + CassetteFormat.fileExtension
                let cassetteName = name
                    ?? (fileName.hasSuffix(suffix) ? String(fileName.dropLast(suffix.count)) : fileName)
                let text = try CassetteCSource.text(name: cassetteName, cassetteFileName: fileName)
                let cFile = cassette.deletingLastPathComponent().appendingPathComponent(
                    fileName + ".c",
                    isDirectory: false
                )
                // Rewriting an unchanged file would make SwiftPM compile it again, with the whole cassette.
                if (try? String(contentsOf: cFile, encoding: .utf8)) != text {
                    do {
                        try text.write(to: cFile, atomically: true, encoding: .utf8)
                    }
                    catch {
                        throw CassetteFormatError(
                            .files,
                            "\(cFile.path) can't be written: \(error.localizedDescription)"
                        )
                    }
                    print(ConsoleStyle.styled("Wrote \(cFile.path)", for: .output))
                }
            }
        }
    }
}

// MARK: - List

extension CassetteCommand {
    /// `sd-cli cassette list`: lists the files inside a cassette archive.
    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Lists the files in a cassette.")

        @Argument(help: "Path to the cassette file.")
        var cassette: String

        @Flag(
            name: [.short, .long],
            help: """
            Show uncompressed length, stored size, CRC-32, compression method, MIME type, and dictionary size.
            """
        )
        var long = false

        /// Prints matching entries, or reports an error and exits with failure.
        func run() throws {
            try reportingFailure {
                let reader = try CassetteReader(read(cassette), file: cassette)
                guard long else {
                    for entry in reader.entries {
                        print(entry.path)
                    }
                    return
                }
                let width = String(reader.entries.map(\.length).max() ?? 0).count
                for entry in reader.entries {
                    let length = String(entry.length).leftPadding(to: width, with: " ")
                    let stored = String(entry.storedRange.count).leftPadding(to: width, with: " ")
                    let crc = String(entry.checksum, radix: 16).leftPadding(to: 8)
                    let method = entry.method.name.padding(toLength: 6, withPad: " ", startingAt: 0)
                    print("\(length)  \(stored)  \(crc)  \(method)  \(entry.mimeType)  \(entry.path)")
                }
                let total = reader.entries.reduce(0) { $0 + $1.length }
                let stored = reader.entries.reduce(0) { $0 + $1.storedRange.count }
                let files = "\(reader.entries.count) \(reader.entries.count == 1 ? "file" : "files")"
                print("\(files), \(total) bytes, stored in \(stored); dictionary, \(reader.dictionary.count) bytes")
            }
        }
    }
}

// MARK: - Unpack

extension CassetteCommand {
    /// `sd-cli cassette unpack`: extracts the files from a cassette archive into a directory.
    struct Unpack: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Extracts the files from a cassette into a directory.",
            discussion: "Existing files are preserved unless --force is passed."
        )

        @Argument(help: "Path to the cassette file.")
        var cassette: String

        @Option(
            name: [.short, .long],
            help: "Output directory (defaults to the cassette name without .cassette alongside it)."
        )
        var output: String?

        @Flag(name: [.short, .long], help: "Overwrite existing files.")
        var force = false

        /// Extracts the files, or reports an error and exits with failure.
        func run() throws {
            let file = URL(fileURLWithPath: cassette, isDirectory: false)
            let directory = output.map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? file.deletingPathExtension()
            try reportingFailure {
                let data = try read(cassette)
                _ = try CassetteReader(data, file: cassette)
                try CassetteExtractor.extract(data, to: directory, replacing: force)
                print(ConsoleStyle.styled("Wrote the files of \(file.path) into \(directory.path)", for: .output))
            }
        }
    }
}

// MARK: - Helpers

/// Runs `body`, printing any thrown ``CassetteFormatError`` to standard error and exiting with failure.
private func reportingFailure(_ body: () throws -> Void) throws {
    do {
        try body()
    }
    catch let error as CassetteFormatError {
        let line = ConsoleStyle.styled("sd-cli cassette: \(error.message)", for: .error)
        FileHandle.standardError.write(Data((line + "\n").utf8))
        throw ExitCode.failure
    }
}

/// Maps the cassette file at `path` into memory.
private func read(_ path: String) throws -> Data {
    do {
        return try Data(contentsOf: URL(fileURLWithPath: path, isDirectory: false), options: .alwaysMapped)
    }
    catch {
        throw CassetteFormatError(.files, "\(path) can't be read: \(error.localizedDescription)")
    }
}

private extension CassetteReader {
    /// Reads the cassette table from `data`, prefixing error messages with `file`.
    init(_ data: Data, file: String) throws {
        do {
            try self.init(data)
        }
        catch let error as CassetteFormatError {
            throw CassetteFormatError(error.kind, "\(file): \(error.message)")
        }
    }
}

extension CassetteMethod {
    /// Display name for the compression method used by `list --long`.
    var name: String {
        switch self {
        case .stored: "stored"
        case .lz4: "lz4"
        }
    }
}

private extension String {
    /// Left-pads the string with `padding` (defaults to `"0"`) up to `length` characters.
    func leftPadding(to length: Int, with padding: Character = "0") -> String {
        String(repeating: padding, count: max(0, length - count)) + self
    }
}
