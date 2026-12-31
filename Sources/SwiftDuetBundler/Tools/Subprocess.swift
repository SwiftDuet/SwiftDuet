import Foundation
import PathWorks

// MARK: - Subprocess

/// Subprocess runner for toolchain, git, and OS packaging utilities.
enum Subprocess {
    /// Captured result of running an external command.
    struct Outcome {
        /// Command line rendered for error messages (executable name plus arguments).
        let command: String
        /// Whether the process exited normally with status `0`.
        let succeeded: Bool
        /// Captured standard output.
        let output: String
        /// Trimmed standard error output.
        let errors: String

        /// ``BundlerError`` describing a failed command using its captured stderr, falling back to stdout if stderr is
        /// empty.
        var failure: BundlerError {
            let details = errors.isEmpty ? output.trimmingWhitespace() : errors
            return .init(details.isEmpty ? "\(command) failed" : "\(command) failed:\n\(details)")
        }
    }

    /// Runs `executable` and returns its captured stdout.
    ///
    /// - Parameters:
    ///   - executable: Absolute path to the executable.
    ///   - arguments: Command-line arguments.
    ///   - directory: Optional working directory (defaults to current working directory).
    ///   - environment: Extra environment variables merged over the current process environment.
    ///   - showsOutput: When `true`, streams output directly to `sd-cli`'s stdout/stderr (returning an empty string).
    ///   - secrets: Arguments, such as passwords, replaced with `********` in the command line and the standard error
    ///     that a failure's message shows.
    /// - Returns: Captured standard output.
    /// - Throws: ``BundlerError`` if launching fails or the process exits non-zero.
    @discardableResult
    static func run(
        _ executable: String,
        _ arguments: [String],
        in directory: String? = nil,
        environment: [String: String] = [:],
        showsOutput: Bool = false,
        hiding secrets: [String] = []
    ) throws(BundlerError) -> String {
        let outcome = try complete(
            executable,
            arguments,
            in: directory,
            environment: environment,
            showsOutput: showsOutput,
            hiding: secrets
        )
        guard outcome.succeeded else {
            throw outcome.failure
        }
        return outcome.output
    }

    /// Runs `executable` and returns its ``Outcome`` regardless of exit status (useful when non-zero output carries
    /// structured diagnostics, such as `notarytool`).
    ///
    /// - Parameters:
    ///   - executable: Absolute path to the executable.
    ///   - arguments: Command-line arguments.
    ///   - directory: Optional working directory (defaults to current working directory).
    ///   - environment: Extra environment variables merged over the current process environment.
    ///   - showsOutput: When `true`, streams directly to `sd-cli`'s stdout/stderr (leaving `output` and `errors`
    /// empty).
    ///   - secrets: Arguments, such as passwords, replaced with `********` in the outcome's command line and standard
    ///     error.
    /// - Returns: Process completion outcome.
    /// - Throws: ``BundlerError`` only if the process could not be launched.
    static func complete(
        _ executable: String,
        _ arguments: [String],
        in directory: String? = nil,
        environment: [String: String] = [:],
        showsOutput: Bool = false,
        hiding secrets: [String] = []
    ) throws(BundlerError) -> Outcome {
        let process = Process()
        process.executableURL = Paths.url(executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory.map(Paths.url)
        if !environment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        }
        let output = Pipe()
        let errors = Pipe()
        let errorText = LockedData()
        if !showsOutput {
            process.standardOutput = output
            process.standardError = errors
            errors.fileHandleForReading.readabilityHandler = { handle in
                errorText.append(handle.availableData)
            }
        }
        let shown = arguments.map { !$0.isEmpty && secrets.contains($0) ? Self.hidden : $0 }
        let command = ([executable.fileName] + shown).joined(separator: " ")
        do {
            try process.run()
        }
        catch {
            throw BundlerError("\(executable) can't be run: \(error.localizedDescription)")
        }
        let data = showsOutput ? Data() : output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        errors.fileHandleForReading.readabilityHandler = nil
        if !showsOutput {
            errorText.append(errors.fileHandleForReading.readDataToEndOfFile())
        }
        return .init(
            command: command,
            succeeded: process.terminationReason == .exit && process.terminationStatus == 0,
            output: String(decoding: data, as: UTF8.self),
            errors: hide(secrets, in: String(decoding: errorText.data, as: UTF8.self).trimmingWhitespace())
        )
    }

    /// What a secret is shown as.
    static let hidden = "********"

    /// Replaces every occurrence of each non-empty secret in `text` with ``hidden``.
    static func hide(_ secrets: [String], in text: String) -> String {
        secrets.filter { !$0.isEmpty }.reduce(text) { $0.replacingOccurrences(of: $1, with: hidden) }
    }
}

// MARK: - LockedData

/// Thread-safe data accumulator populated from pipe readability handlers.
private final class LockedData: @unchecked Sendable {
    /// Synchronizes access to `storage`.
    private let lock = NSLock()
    /// Accumulated pipe bytes.
    private var storage = Data()

    /// Snapshot of bytes received so far.
    var data: Data {
        lock.withLock { storage }
    }

    /// Appends received bytes.
    func append(_ data: Data) {
        lock.withLock { storage.append(data) }
    }
}
