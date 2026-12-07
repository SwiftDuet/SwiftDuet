@testable import SwiftDuetGenerator
import Foundation

/// A temporary directory where a test writes Swift files and runs the generator.
final class Sandbox {
    /// The directory's real path.
    let root: URL

    /// Creates an empty directory.
    init() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftDuetGeneratorTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        root = Paths.realPath(Paths.text(of: url)).map { Paths.url($0) } ?? url
    }

    /// Removes the directory.
    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    /// The URL of `path` inside the directory.
    func url(_ path: String) -> URL {
        root.appendingPathComponent(path)
    }

    /// Writes `contents` to `path`, creating the directories it needs.
    func write(_ path: String, _ contents: String) throws {
        let url = url(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    /// Creates a symbolic link at `path` that points to `destination`, as written.
    func link(_ path: String, to destination: String) throws {
        try FileManager.default.createSymbolicLink(atPath: url(path).path, withDestinationPath: destination)
    }

    /// Runs the generator in the directory.
    func generate(
        _ inputs: [String] = ["."],
        language: OutputLanguage = .typeScript,
        emitRoot: String? = nil
    ) -> (files: [GeneratedFile], diagnostics: [GeneratorDiagnostic]) {
        Generator(language: language, emitRoot: emitRoot, currentDirectory: root).generate(inputs)
    }

    /// The generated files' paths relative to the directory, sorted.
    func paths(_ files: [GeneratedFile]) -> [String] {
        files.map { Paths.relative($0.url, from: root) }.sorted()
    }

    /// The contents of the generated file at `path`, relative to the directory.
    func contents(_ files: [GeneratedFile], _ path: String) -> String? {
        files.first { Paths.relative($0.url, from: root) == path }?.contents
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
