import ArgumentParser
import Foundation
import SwiftDuetGenerator
import SwiftDuetVersion
#if os(Windows)
    import WinSDK
#endif

/// `sdgen`: generates the typed frontend code of the `@Exposed` windows in Swift files.
@main
struct SwiftDuetGen: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sdgen",
        abstract: "Generates TypeScript or JavaScript for the @Exposed windows in Swift files.",
        discussion: """
        Each class marked with @Exposed("path") gets a file at that path, with its state, methods and questions, \
        typed. A path is relative to the Swift file that declares the class, or, when it starts with "/", to the \
        emit root. Its extension is replaced with the emitted language's. Classes without a path generate nothing.
        """,
        version: swiftDuetVersion
    )

    @Argument(
        help: "The Swift files and directories to read. Directories are read recursively, following symbolic links."
    )
    var inputs: [String]

    @Option(name: [.short, .long], help: "The language to emit: ts (TypeScript) or js (JavaScript with JSDoc types).")
    var emit: OutputLanguage = .typeScript

    @Option(
        name: [.customShort("r"), .long],
        help: "The directory that paths starting with \"/\" are relative to. The default is the current directory."
    )
    var emitRoot: String?

    @Option(
        name: [.short, .long],
        help: "Writes every file into this directory, with only the file name of its @Exposed path."
    )
    var outputDirectory: String?

    @Flag(
        name: [.short, .long],
        help: """
        Keeps running, and generates the files again whenever a Swift file or a directory among the inputs \
        changes, until Ctrl+C or SIGTERM.
        """
    )
    var watch = false

    @Option(help: ArgumentHelp("A file the build-tool plugin expects; repeat it for each one.", visibility: .hidden))
    var expectedFile: [String] = []

    /// Checks that there's something to read.
    mutating func validate() throws {
        guard !inputs.isEmpty else {
            throw ValidationError("Give at least one Swift file or directory.")
        }
    }

    /// Generates the files, or prints the errors and fails.
    func run() throws {
        var generator = Generator(language: emit, emitRoot: emitRoot)
        generator.outputDirectory = outputDirectory
        generator.expectedFileNames = expectedFile.isEmpty ? nil : expectedFile
        guard watch else {
            let result = generator.generate(inputs)
            report(result.diagnostics, timestamped: false)
            guard result.diagnostics.isEmpty else {
                throw ExitCode.failure
            }
            for url in try Generator.write(result.files) {
                print("Wrote \(generator.displayPath(url))")
            }
            return
        }
        MainActor.assumeIsolated {
            watchForChanges(with: generator)
        }
    }

    /// Generates the files, then again whenever the inputs change, until the process gets SIGINT or SIGTERM, or the
    /// process that started it ends, when it exits with status 0.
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
        print("Watching \(inputs.joined(separator: ", ")) for changes. Press Ctrl+C to stop.")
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

    /// Makes the process exit with status 0 when it gets SIGINT or SIGTERM, or Ctrl+C on Windows, which has no signals,
    /// or when the process that started it ends.
    ///
    /// - Returns: The sources of those events, which stop when they're released.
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

    /// Generates and writes the files once, printing, with the time, what was written or the errors found.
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
                print("\(Self.timestamp()) Up to date")
            }
            for url in written {
                print("\(Self.timestamp()) Wrote \(generator.displayPath(url))")
            }
        }
        catch {
            var standardError = StandardError()
            print("\(Self.timestamp()) error: \(error.localizedDescription)", to: &standardError)
        }
    }

    /// Prints `diagnostics` to standard error, each after the time when `timestamped` is true.
    private func report(_ diagnostics: [GeneratorDiagnostic], timestamped: Bool) {
        var standardError = StandardError()
        for diagnostic in diagnostics {
            print((timestamped ? Self.timestamp() + " " : "") + diagnostic.description, to: &standardError)
        }
    }

    /// The current time, such as `[14:03:12]`.
    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return "[\(formatter.string(from: Date()))]"
    }
}

extension OutputLanguage: ExpressibleByArgument {
}

/// The process's standard error, as a place to print to.
struct StandardError: TextOutputStream {
    /// Writes `text` to standard error.
    mutating func write(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }
}
