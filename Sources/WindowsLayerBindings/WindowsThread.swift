import Foundation
import Synchronization
import WindowsLayer

// MARK: - WindowsThread

/// The thread to which every window, webview and dialog belongs.
///
/// It starts by itself, with the first of them. The main thread never waits for what it does on its own, such as
/// keeping a dialog open, so the main actor goes on meanwhile.
public enum WindowsThread {
    /// How serious a problem is.
    public enum ProblemLevel: Sendable {
        /// It's only useful to find out what happened.
        case debug
        /// Something wasn't done.
        case warning
    }

    /// What receives the problems.
    private static let problemHandler = Mutex<(@Sendable (ProblemLevel, String) -> Void)?>(nil)

    /// Sets the function that receives the problems of what isn't waited for, such as showing a window.
    ///
    /// - Parameter handler: The function, which can be called on any thread.
    public static func reportProblems(to handler: @escaping @Sendable (ProblemLevel, String) -> Void) {
        problemHandler.withLock { $0 = handler }
        WLSetProblemHandler(receiveProblem)
    }

    /// Passes a problem on.
    fileprivate static func report(_ message: String, level: ProblemLevel) {
        let handler = problemHandler.withLock { $0 }
        handler?(level, message)
    }

    /// Closes everything that is open and ends the thread, as the process is about to exit.
    ///
    /// It waits for the thread a few seconds at most. Nothing can be created afterwards.
    public static func stop() {
        WLStop()
    }
}

/// Receives the problems of the layer.
private func receiveProblem(_ level: WLProblemLevel, _ message: UnsafePointer<UInt16>) {
    switch level {
    case .debug: WindowsThread.report(String(utf16: message), level: .debug)
    case .warning: WindowsThread.report(String(utf16: message), level: .warning)
    }
}

// MARK: - WindowsError

/// A call to the system that failed.
public struct WindowsError: Error, Sendable, Equatable, CustomStringConvertible {
    /// The system's result, an `HRESULT`.
    public let result: Int32

    /// Creates the error of a result.
    ///
    /// - Parameter result: The system's result, an `HRESULT`.
    public init(result: Int32) {
        self.result = result
    }

    /// Whether what was needed doesn't exist: `HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND)`.
    public var isFileNotFound: Bool {
        result == Int32(bitPattern: 0x8007_0002)
    }

    /// The result of what was abandoned, such as a page that is gone: `E_ABORT`.
    static let aborted = Int32(bitPattern: 0x8000_4004)

    /// Whether the user cancelled what was asked: `HRESULT_FROM_WIN32(ERROR_CANCELLED)`.
    public var isCancelled: Bool {
        result == Int32(bitPattern: 0x8007_04C7)
    }

    /// The system's description, and the number of the result as it's usually written.
    public var description: String {
        let number = "0x" + String(UInt32(bitPattern: result), radix: 16, uppercase: true)
        var buffer = [UInt16](repeating: 0, count: 512)
        let length = WLDescribe(result, &buffer, buffer.count)
        guard length > 0 else {
            return "error \(number)"
        }
        return "\(String(decoding: buffer.prefix(length), as: UTF16.self)) (error \(number))"
    }

    /// Throws the error of a result, if it's a failure.
    static func check(_ result: WLResult) throws(WindowsError) {
        if result < 0 {
            throw WindowsError(result: result)
        }
    }
}

// MARK: - The main actor

/// Runs `body` in the main actor, after what was left to it before.
func onMainActor(_ body: @escaping @MainActor @Sendable () -> Void) {
    // Its priority is the same for all, so that they run in order.
    Task(priority: .userInitiated) { @MainActor in
        body()
    }
}
