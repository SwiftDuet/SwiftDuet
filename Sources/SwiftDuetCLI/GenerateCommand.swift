import ArgumentParser
import Foundation
import SwiftDuetGenerator
#if os(Windows)
    import WinSDK
#endif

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
        guard watch else {
            let result = generator.generate(inputs)
            report(result.diagnostics, timestamped: false)
            guard result.diagnostics.isEmpty else {
                throw ExitCode.failure
            }
            for url in try Generator.write(result.files) {
                ConsoleStyle.print("Wrote \(generator.displayPath(url))")
            }
            return
        }
        MainActor.assumeIsolated {
            watchForChanges(with: generator)
        }
    }

    /// Generates bindings initially and regenerates whenever inputs change, exiting 0 on SIGINT/SIGTERM or parent exit.
    @MainActor
    private func watchForChanges(with generator: Generator) -> Never {
        // What's printed is seen at once: line by line or, on Windows, which can't do that, as it's written. On Linux,
        // where Swift can't reach `stdout` safely, ``regenerate(with:)`` flushes what it printed.
        #if os(Windows)
            setvbuf(stdout, nil, _IONBF, 0)
        #elseif canImport(Darwin)
            setvbuf(stdout, nil, _IOLBF, 0)
        #endif
        let missing = generator.missingInputs(inputs)
        guard missing.isEmpty else {
            report(missing, timestamped: false)
            Foundation.exit(1)
        }

        // The watcher starts before the first run, so that a change made during it causes another.
        var watcher: SourceWatcher?
        watcher = SourceWatcher(inputs: inputs, currentDirectory: generator.currentDirectory) {
            regenerate(with: generator)
            watcher?.refresh()
        }
        watcher?.start()
        ConsoleStyle.print("Watching \(inputs.joined(separator: ", ")) for changes. Press Ctrl+C to stop.")
        regenerate(with: generator)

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
    private func regenerate(with generator: Generator) {
        defer { fflush(nil) }
        let result = generator.generate(inputs)
        guard result.diagnostics.isEmpty else {
            report(result.diagnostics, timestamped: true)
            return
        }
        do {
            let written = try Generator.write(result.files)
            if written.isEmpty {
                ConsoleStyle.print("\(Self.timestamp()) Up to date")
            }
            for url in written {
                ConsoleStyle.print("\(Self.timestamp()) Wrote \(generator.displayPath(url))")
            }
        }
        catch {
            ConsoleStyle.print("\(Self.timestamp()) error: \(error.localizedDescription)", to: .error)
        }
    }

    /// Prints `diagnostics` to standard error, optionally prefixed with timestamps.
    private func report(_ diagnostics: [GeneratorDiagnostic], timestamped: Bool) {
        for diagnostic in diagnostics {
            ConsoleStyle.print((timestamped ? Self.timestamp() + " " : "") + diagnostic.description, to: .error)
        }
    }

    /// Returns a timestamp prefix such as `[14:03:12]`.
    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return "[\(formatter.string(from: Date()))]"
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
