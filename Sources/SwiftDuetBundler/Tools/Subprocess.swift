import Foundation
import PathWorks

// MARK: - Subprocess

/// Runs the tools that sdbundler uses: the toolchain, git and the system's utilities.
enum Subprocess {
    /// Runs a program and returns what it writes to the standard output.
    ///
    /// - Parameters:
    ///   - executable: The absolute path of the program.
    ///   - arguments: Its arguments.
    ///   - directory: The absolute path of the working directory, or `nil` for the current one.
    ///   - environment: Variables to set for the program, over sdbundler's own environment.
    ///   - showsOutput: Whether the program writes to sdbundler's own standard output and error, as `swift build` does
    /// so that its progress shows; the returned text is then empty.
    /// - Returns: The standard output.
    /// - Throws: ``BundlerError`` if the program can't start or doesn't end with status 0, with what it wrote to the
    /// standard error.
    @discardableResult
    static func run(
        _ executable: String,
        _ arguments: [String],
        in directory: String? = nil,
        environment: [String: String] = [:],
        showsOutput: Bool = false
    ) throws(BundlerError) -> String {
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
        let command = ([executable.lastPathComponent ?? executable] + arguments).joined(separator: " ")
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
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            var message = "\(command) failed"
            let details = String(decoding: errorText.data, as: UTF8.self).trimmingWhitespace()
            if !details.isEmpty {
                message += ":\n\(details)"
            }
            throw BundlerError(message)
        }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - LockedData

/// Bytes that a pipe's handler appends to on another thread.
private final class LockedData: @unchecked Sendable {
    /// The lock of ``storage``.
    private let lock = NSLock()
    /// The bytes.
    private var storage = Data()

    /// The bytes so far.
    var data: Data {
        lock.withLock { storage }
    }

    /// Appends bytes.
    func append(_ data: Data) {
        lock.withLock { storage.append(data) }
    }
}
