import Foundation

// MARK: - LogPrinter + File

extension LogPrinter {
    /// Returns the shared ``LogPrinter`` that appends to the file at `url`.
    ///
    /// All loggers targeting the same standardized file path share a single printer and serial queue so lines never
    /// interleave. Any buffered messages are flushed when the process exits.
    ///
    /// - Parameter url: URL of the destination log file.
    /// - Returns: The shared ``LogPrinter`` for `url`.
    static func file(at url: URL) -> LogPrinter {
        filePrinters.printer(for: url)
    }
}

// MARK: - FilePrinters

/// Registry of file-backed ``LogPrinter`` instances keyed by standardized file path, flushed on process exit.
private final class FilePrinters: @unchecked Sendable {
    /// Protects `printers`.
    private let lock = NSLock()

    /// Cached printers keyed by standardized file path.
    private var printers: [String: LogPrinter] = [:]

    /// Returns the shared printer for `url`, creating it on first use.
    func printer(for url: URL) -> LogPrinter {
        _ = Self.flushRegistered
        let key = url.standardizedFileURL.path
        return lock.withLock {
            if let printer = printers[key] {
                return printer
            }
            let writer = FileWriter(url: url)
            let printer = LogPrinter { writer.write($0) }
            printers[key] = printer
            return printer
        }
    }

    /// Flushes all registered file printers from an `atexit` handler, as ``LogPrinter/flushAtExit()`` does.
    func flushAllAtExit() {
        let all = lock.withLock { Array(printers.values) }
        for printer in all {
            printer.flushAtExit()
        }
    }

    /// Registers an `atexit` handler once on first use to flush all file printers before the process exits.
    private static let flushRegistered: Void = {
        atexit {
            filePrinters.flushAllAtExit()
        }
    }()
}

/// Shared registry of file-backed log printers.
private let filePrinters = FilePrinters()

// MARK: - FileWriter

/// Appends formatted log batches to a file, opening the file lazily on the first write.
///
/// Always invoked sequentially from its owning ``LogPrinter``'s serial queue.
private final class FileWriter: @unchecked Sendable {
    /// Destination file URL.
    private let url: URL

    /// Open file handle positioned at the end of the file, or `nil` until opened or after a write failure.
    private var handle: FileHandle?

    /// Whether a write/open failure has already been reported since the last successful write.
    private var hasReported = false

    /// Creates a writer for `url` without touching the filesystem until the first write.
    init(url: URL) {
        self.url = url
    }

    /// Appends `text` to the file.
    ///
    /// On failure, closes any open handle, emits at most one warning to standard output per failure streak, and
    /// discards `text`; the next call attempts to reopen the file.
    func write(_ text: String) {
        do {
            let handle = try handle ?? open()
            self.handle = handle
            try handle.write(contentsOf: Data(text.utf8))
            hasReported = false
        }
        catch {
            try? handle?.close()
            handle = nil
            report(error)
        }
    }

    /// Creates missing parent directories and the file if needed, then opens a handle positioned at the end.
    private func open() throws -> FileHandle {
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !manager.fileExists(atPath: url.path), !manager.createFile(atPath: url.path, contents: nil) {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        return handle
    }

    /// Emits a single warning to standard output when writing fails, suppressing repeats until a write succeeds.
    private func report(_ error: any Error) {
        guard !hasReported else {
            return
        }
        hasReported = true
        let entry = LogPrinter.Entry(
            date: Date(),
            level: .warning,
            label: LogPrinter.label,
            message: "\(url.path) can't be written, so its messages are discarded: \(error)"
        )
        LogPrinter.standardOutput.enqueue(entry)
    }
}
