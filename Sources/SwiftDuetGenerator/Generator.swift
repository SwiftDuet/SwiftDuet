import Foundation

// MARK: - GeneratedFile

/// A file written by the generator.
package struct GeneratedFile: Equatable, Sendable {
    /// Where the file goes.
    package let url: URL
    /// The file's contents.
    package let contents: String
}

// MARK: - Generator

/// Reads Swift files and generates, for each `@Exposed("path")` class, a typed TypeScript or JavaScript file.
///
/// ```swift
/// let generator = Generator(language: .typeScript, emitRoot: "Web")
/// let result = generator.generate(["Sources"])
/// if result.diagnostics.isEmpty {
///     try Generator.write(result.files)
/// }
/// ```
package struct Generator {
    /// The language to write.
    package var language: OutputLanguage
    /// The directory that paths starting with `/` are relative to.
    package var emitRoot: URL
    /// The directory that relative inputs are relative to.
    package var currentDirectory: URL
    /// The directory that every file goes to, with only the file name of its `@Exposed` path, or `nil` to write each
    /// file where its path says. A relative path is relative to `currentDirectory`.
    ///
    /// The build-tool plugin uses it, because a build command can only write inside the plugin's work directory.
    package var outputDirectory: String?
    /// The names of the files that must be generated, no more and no fewer, or `nil` not to check.
    ///
    /// The build-tool plugin declares its output files before the generator runs, so it finds their names itself and
    /// has the generator check them.
    package var expectedFileNames: [String]?

    /// Creates a generator.
    ///
    /// - Parameters:
    ///   - language: The language to write. The default is TypeScript.
    ///   - emitRoot: The directory that paths starting with `/` are relative to, itself relative to
    ///     `currentDirectory` unless it's absolute. The default is `currentDirectory`.
    ///   - currentDirectory: The directory that relative inputs are relative to. The default is the process's current
    /// directory.
    package init(
        language: OutputLanguage = .typeScript,
        emitRoot: String? = nil,
        currentDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    ) {
        self.language = language
        self.currentDirectory = currentDirectory
        self.emitRoot = Paths.canonical(Paths.url(Paths.absolute(emitRoot ?? ".", from: currentDirectory)))
    }

    /// The files to write for the Swift code in `inputs`, or the errors found.
    ///
    /// When there's any error, no file is returned, so that nothing is written from code the generator didn't fully
    /// understand.
    ///
    /// - Parameter inputs: Swift files and directories, read recursively.
    /// - Returns: The files and the errors. At most one of them is not empty.
    package func generate(_ inputs: [String]) -> (files: [GeneratedFile], diagnostics: [GeneratorDiagnostic]) {
        var diagnostics: [GeneratorDiagnostic] = []
        var sources: [SourceFile] = []
        for url in SourceCollector.collect(inputs, currentDirectory: currentDirectory, diagnostics: &diagnostics) {
            do {
                try sources.append(SourceFile(url: url, text: String(contentsOf: url, encoding: .utf8)))
            }
            catch {
                diagnostics.append(GeneratorDiagnostic(
                    path: url.path,
                    message: "can't read the file: \(error.localizedDescription)"
                ))
            }
        }

        let index = SourceIndex(files: sources)
        diagnostics += index.diagnostics
        let resolver = TypeResolver(index: index)
        let built = WindowModelBuilder(
            index: index,
            resolver: resolver,
            language: language,
            emitRoot: emitRoot,
            outputDirectory: outputDirectory.map { path in
                Paths.canonical(Paths.url(Paths.absolute(path, from: currentDirectory)))
            }
        ).build()
        diagnostics += built.diagnostics

        var groups: [(output: URL, models: [WindowModel])] = []
        for model in built.models {
            if let position = groups.firstIndex(where: { $0.output == model.output }) {
                groups[position].models.append(model)
            }
            else {
                groups.append((model.output, [model]))
            }
        }
        let emitter = Emitter(language: language, declarations: resolver.declarations)
        var files: [GeneratedFile] = []
        for group in groups {
            switch emitter.file(for: group.models, at: group.output) {
            case let .success(contents):
                files.append(GeneratedFile(url: group.output, contents: contents))
            case let .failure(failure):
                diagnostics += failure.diagnostics
            }
        }

        if let expectedFileNames, diagnostics.isEmpty {
            diagnostics += unexpected(files, expected: expectedFileNames)
        }

        var seen: Set<GeneratorDiagnostic> = []
        diagnostics = diagnostics.filter { seen.insert($0).inserted }
        return (diagnostics.isEmpty ? files : [], diagnostics)
    }

    /// The errors for the inputs that don't exist.
    ///
    /// - Parameter inputs: Swift files and directories.
    /// - Returns: One error for each input that doesn't exist.
    package func missingInputs(_ inputs: [String]) -> [GeneratorDiagnostic] {
        var diagnostics: [GeneratorDiagnostic] = []
        _ = SourceCollector.collection(of: inputs, currentDirectory: currentDirectory, diagnostics: &diagnostics)
        return diagnostics
    }

    /// How to show the path of a file to the user.
    ///
    /// - Parameter url: The file.
    /// - Returns: The path relative to `currentDirectory` when the file is inside it, otherwise the whole path.
    package func displayPath(_ url: URL) -> String {
        let relative = Paths.relative(url, from: currentDirectory)
        return relative.hasPrefix("..") ? url.path : relative
    }

    /// The errors for generated files that weren't expected, and for expected files that weren't generated.
    private func unexpected(_ files: [GeneratedFile], expected: [String]) -> [GeneratorDiagnostic] {
        let generated = Set(files.map(\.url.lastPathComponent))
        let expected = Set(expected)
        let path = outputDirectory.map { Paths.system(Paths.absolute($0, from: currentDirectory)) }
            ?? currentDirectory.path
        return generated.subtracting(expected).sorted().map { name in
            GeneratorDiagnostic(
                path: path,
                message: "'\(name)' was generated, but the build-tool plugin didn't find the @Exposed path that names it"
            )
        } + expected.subtracting(generated).sorted().map { name in
            GeneratorDiagnostic(
                path: path,
                message: "the build-tool plugin found an @Exposed path for '\(name)', but no file of that name was "
                    + "generated; write the path as a plain string literal"
            )
        }
    }

    /// Writes `files`, creating the directories they need, and leaves alone those whose contents haven't changed.
    ///
    /// - Parameter files: The files to write.
    /// - Returns: The files that were written.
    @discardableResult
    package static func write(_ files: [GeneratedFile]) throws -> [URL] {
        var written: [URL] = []
        for file in files {
            if let existing = try? String(contentsOf: file.url, encoding: .utf8), existing == file.contents {
                continue
            }
            try FileManager.default.createDirectory(
                at: file.url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(file.contents.utf8).write(to: file.url, options: .atomic)
            written.append(file.url)
        }
        return written
    }
}
