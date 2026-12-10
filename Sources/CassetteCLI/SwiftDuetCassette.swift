import ArgumentParser
import CassetteFormat
import Foundation
import SwiftDuetVersion

// MARK: - SwiftDuetCassette

/// `sdcassette`: packs directories into cassettes, lists them and unpacks them.
@main
struct SwiftDuetCassette: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sdcassette",
        abstract: "Packs the files of a page into a cassette, which an application can embed in its executable.",
        version: swiftDuetVersion,
        subcommands: [Pack.self, List.self, Unpack.self]
    )
}

// MARK: - Pack

extension SwiftDuetCassette {
    /// `sdcassette pack`: packs a directory into a cassette, and writes the C file that embeds it.
    struct Pack: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Packs a directory into a cassette.",
            discussion: """
            Every file in the directory and its subdirectories is packed, following symbolic links, except those \
            whose names start with a dot. Each file gets the MIME type of its extension, as SwiftDuet's LocalPage \
            serves it, unless --mime gives another. Each file is compressed with LZ4 at its highest level, sharing \
            a dictionary with the others, unless it's of a type that's already compressed, such as PNG or video, \
            longer than 16 MiB, or wouldn't be shorter. A cassette that already holds the files is left as it is, \
            so that the build doesn't embed it again; it's packed again at the first difference, checked in this \
            order: a new file, a removed one, a file of another length, of another MIME type, of another CRC-32.
            """
        )

        @Argument(help: "The directory to pack.")
        var directory: String

        @Option(
            name: [.short, .long],
            help: "The cassette to write. The default is the directory's name with .cassette, beside it."
        )
        var output: String?

        @Flag(
            name: .customLong("c-source"),
            help: """
            Also writes the C file that embeds the cassette in the executable, beside it, with .c added to its \
            name: Main.cassette.c for Main.cassette.
            """
        )
        var writesCSource = false

        @Option(
            help: """
            The name under which the C file registers the cassette. The default is the cassette's file name \
            without .cassette.
            """
        )
        var name: String?

        @Flag(
            name: [.short, .long],
            help: "Writes the cassette even if the one there already holds the same files."
        )
        var force = false

        @Option(
            help: ArgumentHelp(
                "A MIME type for an extension, such as --mime md=text/markdown; repeat it for each one.",
                valueName: "extension=type"
            )
        )
        var mime: [String] = []

        /// Packs the directory, or prints the error and fails.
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
                    print("Wrote \(cassette.path), with \(files)")
                }
                else {
                    print("\(cassette.path) already holds the \(files), and is left as it is")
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
                    print("Wrote \(cFile.path)")
                }
            }
        }
    }
}

// MARK: - List

extension SwiftDuetCassette {
    /// `sdcassette list`: lists the files of a cassette.
    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Lists the files of a cassette.")

        @Argument(help: "The cassette.")
        var cassette: String

        @Flag(
            name: [.short, .long],
            help: """
            Also shows each file's length, stored length, CRC-32, method and MIME type, and the length of the \
            dictionary.
            """
        )
        var long = false

        /// Prints the paths, or the error and fails.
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

extension SwiftDuetCassette {
    /// `sdcassette unpack`: writes the files of a cassette to a directory.
    struct Unpack: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Writes the files of a cassette to a directory.",
            discussion: "Nothing is written if a file is already there, unless --force is given."
        )

        @Argument(help: "The cassette.")
        var cassette: String

        @Option(
            name: [.short, .long],
            help: "The directory to write into. The default is the cassette's name without .cassette, beside it."
        )
        var output: String?

        @Flag(name: [.short, .long], help: "Replaces the files that are already there.")
        var force = false

        /// Writes the files, or prints the error and fails.
        func run() throws {
            let file = URL(fileURLWithPath: cassette, isDirectory: false)
            let directory = output.map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? file.deletingPathExtension()
            try reportingFailure {
                let data = try read(cassette)
                _ = try CassetteReader(data, file: cassette)
                try CassetteExtractor.extract(data, to: directory, replacing: force)
                print("Wrote the files of \(file.path) into \(directory.path)")
            }
        }
    }
}

// MARK: - Helpers

/// Runs `body`, and prints its ``CassetteFormatError`` to the standard error and fails, if it throws one.
private func reportingFailure(_ body: () throws -> Void) throws {
    do {
        try body()
    }
    catch let error as CassetteFormatError {
        FileHandle.standardError.write(Data("sdcassette: \(error.message)\n".utf8))
        throw ExitCode.failure
    }
}

/// The cassette at `path`, mapped into memory.
private func read(_ path: String) throws -> Data {
    do {
        return try Data(contentsOf: URL(fileURLWithPath: path, isDirectory: false), options: .alwaysMapped)
    }
    catch {
        throw CassetteFormatError(.files, "\(path) can't be read: \(error.localizedDescription)")
    }
}

private extension CassetteReader {
    /// Reads the table of the cassette in `data`, whose errors name `file`.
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
    /// The method's name, as `list --long` shows it.
    var name: String {
        switch self {
        case .stored: "stored"
        case .lz4: "lz4"
        }
    }
}

private extension String {
    /// The string with `padding`, zeros by default, before it, up to `length` characters.
    func leftPadding(to length: Int, with padding: Character = "0") -> String {
        String(repeating: padding, count: max(0, length - count)) + self
    }
}
