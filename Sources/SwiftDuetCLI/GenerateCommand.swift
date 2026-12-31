import ArgumentParser
import Foundation
import SwiftDuetGenerator
#if os(Windows)
    import WinSDK
#endif

// MARK: - GenerateCommand

/// `sd-cli generate`: generates typed TypeScript or JavaScript bindings for `@Exposed` windows in Swift sources.
struct GenerateCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "generate",
        abstract: "Generates TypeScript or JavaScript bindings for `@Exposed` windows in Swift sources.",
        discussion: """
        Each class annotated with @Exposed("path") emits a file at that path containing its typed state, methods, and \
        questions. Paths are resolved relative to the declaring Swift file, or relative to --emit-root when starting \
        with "/". Extensions are replaced to match the target language. Classes without a path emit nothing.
        
        With --emit swift, generates SwiftDuetTesting TestPage extensions for every @Exposed window (with or without a \
        path) in the module specified by --module, writing a single file <module>TestPages.swift into \
        --output-directory (or the current directory). In test targets, SwiftDuetTestPagePlugin runs this automatically.
        """
    )

    @Argument(
        help: "Swift source files or directories to scan (directories are traversed recursively, following symlinks)."
    )
    var inputs: [String]

    @Option(
        name: [.short, .long],
        help: """
        Output format: ts (TypeScript bindings), js (JavaScript bindings with JSDoc types), or swift (TestPage \
        extensions for SwiftDuetTesting; requires --module).
        """
    )
    var emit: Emission = .ts

    @Option(help: "Module declaring the windows (required with --emit swift; names <module>TestPages.swift).")
    var module: String?

    @Flag(help: "With --emit swift: emit @testable import <module> for test targets.")
    var testable = false

    @Option(
        name: [.customShort("r"), .long],
        help: "Base directory for paths starting with \"/\" (defaults to the current directory)."
    )
    var emitRoot: String?

    @Option(
        name: [.short, .long],
        help: "Write all generated files directly into this directory using only each @Exposed path's file name."
    )
    var outputDirectory: String?

    @Flag(
        name: [.short, .long],
        help: "Watch input files and directories and regenerate on change until Ctrl+C or SIGTERM."
    )
    var watch = false

    @Option(help: ArgumentHelp(
        "Expected output file name for the build-tool plugin (repeatable).",
        visibility: .hidden
    ))
    var expectedFile: [String] = []

    @OptionGroup
    var output: OutputOptions

    /// Validates that at least one input path was supplied, and that `--module` and `--testable` come with
    /// `--emit swift`, which needs the first.
    mutating func validate() throws {
        guard !inputs.isEmpty else {
            throw ValidationError("Give at least one Swift file or directory.")
        }
        if emit == .swift {
            guard let module, !module.isEmpty else {
                throw ValidationError("--emit swift needs --module, the module that declares the windows.")
            }
        }
        else if module != nil || testable {
            throw ValidationError("--module and --testable are for --emit swift.")
        }
    }

    /// Generates the files, or prints errors and exits with failure.
    func run() throws {
        var generator = Generator(language: emit.language ?? .typeScript, emitRoot: emitRoot)
        generator.outputDirectory = outputDirectory
        generator.expectedFileNames = expectedFile.isEmpty ? nil : expectedFile
        if emit == .swift, let module {
            generator.testPages = TestPageOptions(module: module, isTestable: testable)
        }
        let console = output.console
        guard watch else {
            let result = generator.generate(inputs)
            guard result.diagnostics.isEmpty else {
                if output.json {
                    console.writeJSON(GenerateJSON(
                        ok: false,
                        written: nil,
                        diagnostics: result.diagnostics.map(DiagnosticJSON.init),
                        error: nil
                    ))
                }
                else {
                    report(result.diagnostics, to: console, timestamped: false)
                }
                throw ExitCode.failure
            }
            let written: [URL]
            do {
                written = try Generator.write(result.files)
            }
            catch {
                if output.json {
                    console.writeJSON(GenerateJSON(
                        ok: false,
                        written: nil,
                        diagnostics: nil,
                        error: error.localizedDescription
                    ))
                }
                else {
                    console.error(error.localizedDescription)
                }
                throw ExitCode.failure
            }
            if output.json {
                console.writeJSON(GenerateJSON(
                    ok: true,
                    written: written.map { generator.displayPath($0) },
                    diagnostics: nil,
                    error: nil
                ))
            }
            else {
                for url in written {
                    console.progress("Wrote \(generator.displayPath(url))")
                }
            }
            return
        }
        MainActor.assumeIsolated {
            watchForChanges(with: generator, console: console)
        }
    }

    /// Generates bindings initially and regenerates whenever inputs change, exiting 0 on SIGINT/SIGTERM or parent exit.
    @MainActor
    private func watchForChanges(with generator: Generator, console: ConsoleStyle) -> Never {
        // What's printed is seen at once: line by line or, on Windows, which can't do that, as it's written. On Linux,
        // where Swift can't reach `stdout` safely, ``regenerate(with:console:)`` flushes what it printed.
        #if os(Windows)
            setvbuf(stdout, nil, _IONBF, 0)
        #elseif canImport(Darwin)
            setvbuf(stdout, nil, _IOLBF, 0)
        #endif
        let missing = generator.missingInputs(inputs)
        guard missing.isEmpty else {
            if output.json {
                console.writeJSON(
                    WatchEventJSON(
                        event: "diagnostics",
                        timestamp: nil,
                        inputs: nil,
                        files: nil,
                        diagnostics: missing.map(DiagnosticJSON.init),
                        message: nil
                    ),
                    compact: true
                )
            }
            else {
                report(missing, to: console, timestamped: false)
            }
            Foundation.exit(1)
        }

        // The watcher starts before the first run, so that a change made during it causes another.
        var watcher: SourceWatcher?
        watcher = SourceWatcher(inputs: inputs, currentDirectory: generator.currentDirectory) {
            regenerate(with: generator, console: console)
            watcher?.refresh()
        }
        watcher?.start()
        if output.json {
            if !output.quiet {
                console.writeJSON(
                    WatchEventJSON(
                        event: "watching",
                        timestamp: nil,
                        inputs: inputs,
                        files: nil,
                        diagnostics: nil,
                        message: nil
                    ),
                    compact: true
                )
            }
        }
        else {
            console.progress("Watching \(inputs.joined(separator: ", ")) for changes. Press Ctrl+C to stop.")
        }
        regenerate(with: generator, console: console)

        let sources = makeStopSources()
        // The main run loop, unlike dispatchMain(), runs the main queue on the main thread, which the main actor needs.
        // The timer only keeps the run loop from returning when it has nothing else to wait for.
        let timer = Timer(timeInterval: 24 * 60 * 60, repeats: true) { _ in
        }
        RunLoop.main.add(timer, forMode: .default)
        while true {
            withExtendedLifetime((watcher, sources, timer)) {
                _ = RunLoop.main.run(mode: .default, before: .distantFuture)
            }
        }
    }

    /// Registers termination triggers for SIGINT/SIGTERM (Ctrl+C on Windows) and parent process exit.
    ///
    /// - Returns: Active dispatch sources, which remain active while retained.
    @MainActor
    private func makeStopSources() -> [any DispatchSourceProtocol] {
        var sources: [any DispatchSourceProtocol] = []
        #if os(Windows)
            SetConsoleCtrlHandler({ _ in Foundation.exit(0) }, true)
        #else
            for number in [SIGINT, SIGTERM] {
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
                source.setEventHandler {
                    Foundation.exit(0)
                }
                source.resume()
                sources.append(source)
            }
        #endif
        // Run by the command plugin, the generator is in a process group of its own, so Ctrl+C doesn't reach it; it
        // stops when the process that started it is gone.
        let parent = ParentProcess()
        let orphanCheck = DispatchSource.makeTimerSource(queue: .main)
        orphanCheck.schedule(deadline: .now() + 1, repeating: 1)
        orphanCheck.setEventHandler {
            if parent.isGone {
                Foundation.exit(0)
            }
        }
        orphanCheck.resume()
        sources.append(orphanCheck)
        return sources
    }

    /// Regenerates bindings once and prints timestamped write summaries or diagnostics.
    @MainActor
    private func regenerate(with generator: Generator, console: ConsoleStyle) {
        defer { fflush(nil) }
        let result = generator.generate(inputs)
        guard result.diagnostics.isEmpty else {
            if output.json {
                console.writeJSON(
                    WatchEventJSON(
                        event: "diagnostics",
                        timestamp: Self.clockTime(),
                        inputs: nil,
                        files: nil,
                        diagnostics: result.diagnostics.map(DiagnosticJSON.init),
                        message: nil
                    ),
                    compact: true
                )
            }
            else {
                report(result.diagnostics, to: console, timestamped: true)
            }
            return
        }
        do {
            let written = try Generator.write(result.files)
            if output.json {
                if written.isEmpty {
                    if !output.quiet {
                        console.writeJSON(
                            WatchEventJSON(
                                event: "upToDate",
                                timestamp: Self.clockTime(),
                                inputs: nil,
                                files: nil,
                                diagnostics: nil,
                                message: nil
                            ),
                            compact: true
                        )
                    }
                }
                else {
                    console.writeJSON(
                        WatchEventJSON(
                            event: "written",
                            timestamp: Self.clockTime(),
                            inputs: nil,
                            files: written.map { generator.displayPath($0) },
                            diagnostics: nil,
                            message: nil
                        ),
                        compact: true
                    )
                }
            }
            else {
                let ts = Self.timestamp()
                if written.isEmpty {
                    console.progress("Up to date", timestamp: ts)
                }
                for url in written {
                    console.progress("Wrote \(generator.displayPath(url))", timestamp: ts)
                }
            }
        }
        catch {
            if output.json {
                console.writeJSON(
                    WatchEventJSON(
                        event: "error",
                        timestamp: Self.clockTime(),
                        inputs: nil,
                        files: nil,
                        diagnostics: nil,
                        message: error.localizedDescription
                    ),
                    compact: true
                )
            }
            else {
                console.error(error.localizedDescription, timestamp: Self.timestamp())
            }
        }
    }

    /// Prints `diagnostics` to standard error using clang-style formatting, optionally prefixed with timestamps.
    private func report(_ diagnostics: [GeneratorDiagnostic], to console: ConsoleStyle, timestamped: Bool) {
        let ts = timestamped ? Self.timestamp() : nil
        for diagnostic in diagnostics {
            console.diagnostic(diagnostic, timestamp: ts)
        }
    }

    /// Returns a clock string such as `14:03:12`.
    private static func clockTime() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date())
    }

    /// Returns a bracketed timestamp prefix such as `[14:03:12]`.
    private static func timestamp() -> String {
        "[\(clockTime())]"
    }
}

// MARK: - Emission

/// What `sd-cli generate` writes: the bindings, in a language, or the `TestPage` members, in Swift.
enum Emission: String, CaseIterable, ExpressibleByArgument {
    /// TypeScript bindings.
    case ts
    /// JavaScript bindings, with JSDoc types.
    case js
    /// The `TestPage` members of the windows, for SwiftDuetTesting.
    case swift

    /// The language of the bindings, or `nil` for the `TestPage` members.
    var language: OutputLanguage? {
        switch self {
        case .ts: .typeScript
        case .js: .javaScript
        case .swift: nil
        }
    }
}

// MARK: - JSON Payloads

/// JSON payload for a single ``GeneratorDiagnostic``.
private struct DiagnosticJSON: Encodable {
    /// Severity level (`"error"`).
    let severity: String
    /// Source file path.
    let path: String
    /// Optional 1-based line number.
    let line: Int?
    /// Optional 1-based column number.
    let column: Int?
    /// Diagnostic message.
    let message: String

    /// Creates a JSON diagnostic from `diagnostic`.
    init(_ diagnostic: GeneratorDiagnostic) {
        severity = "error"
        path = diagnostic.path
        line = diagnostic.line
        column = diagnostic.column
        message = diagnostic.message
    }
}

/// JSON result emitted by `sd-cli generate --json`.
private struct GenerateJSON: Encodable {
    /// Whether generation succeeded.
    let ok: Bool
    /// Display paths of files written on success.
    let written: [String]?
    /// Diagnostics reported on failure.
    let diagnostics: [DiagnosticJSON]?
    /// I/O error message if writing failed.
    let error: String?
}

/// NDJSON event emitted by `sd-cli generate --watch --json`.
private struct WatchEventJSON: Encodable {
    /// Event kind (`"watching"`, `"upToDate"`, `"written"`, `"diagnostics"`, `"error"`).
    let event: String
    /// Wall-clock time (`HH:mm:ss`), when applicable.
    let timestamp: String?
    /// Watched inputs for `"watching"`.
    let inputs: [String]?
    /// Written file paths for `"written"`.
    let files: [String]?
    /// Diagnostics for `"diagnostics"`.
    let diagnostics: [DiagnosticJSON]?
    /// Error message for `"error"`.
    let message: String?
}
