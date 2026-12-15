import Foundation
import Synchronization
import WindowsLayer

// MARK: - WindowsThread

/// The thread of `WindowsLayer` to which every window, webview and dialog belongs.
///
/// It starts by itself, with the first of them. The main thread never waits for what it does on its own, such as
/// keeping a dialog open, so the main actor goes on meanwhile.
enum WindowsThread {
    /// How serious a problem is.
    enum ProblemLevel: Sendable {
        /// It's only useful to find out what happened.
        case debug
        /// Something wasn't done.
        case warning
    }

    /// What receives the problems.
    private static let problemHandler = Mutex<(@Sendable (ProblemLevel, String) -> Void)?>(nil)

    /// Sets the function that receives the problems of what isn't waited for, such as showing a window. It can be
    /// called on any thread.
    static func reportProblems(to handler: @escaping @Sendable (ProblemLevel, String) -> Void) {
        problemHandler.withLock { $0 = handler }
        WLSetProblemHandler(receiveProblem)
    }

    /// Passes a problem on.
    fileprivate static func report(_ message: String, level: ProblemLevel) {
        let handler = problemHandler.withLock { $0 }
        handler?(level, message)
    }

    /// Closes everything that is open and ends the thread, as the process is about to exit. It waits for the thread a
    /// few seconds at most. Nothing can be created afterwards.
    static func stop() {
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
struct WindowsError: Error, Sendable, Equatable, CustomStringConvertible {
    /// The system's result, an `HRESULT`.
    let result: Int32

    /// Creates the error of a result, an `HRESULT`.
    init(result: Int32) {
        self.result = result
    }

    /// Whether what was needed doesn't exist: `HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND)`.
    var isFileNotFound: Bool {
        result == Int32(bitPattern: 0x8007_0002)
    }

    /// The result of what was abandoned, such as a page that is gone: `E_ABORT`.
    static let aborted = WindowsError(result: Int32(bitPattern: 0x8000_4004))

    /// Whether the user cancelled what was asked: `HRESULT_FROM_WIN32(ERROR_CANCELLED)`.
    var isCancelled: Bool {
        result == Int32(bitPattern: 0x8007_04C7)
    }

    /// The system's description, and the number of the result as it's usually written.
    var description: String {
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

// MARK: - Texts and bytes

extension String {
    /// Creates a text from one of the layer's.
    init(utf16 text: UnsafePointer<UInt16>) {
        self.init(decodingCString: text, as: UTF16.self)
    }

    /// Creates a text from one of the layer's, or `nil` if there's none.
    init?(utf16 text: UnsafePointer<UInt16>?) {
        guard let text else {
            return nil
        }
        self.init(utf16: text)
    }

    /// Creates the texts of an array of the layer's.
    static func array(utf16 texts: UnsafePointer<UnsafePointer<UInt16>>, count: Int) -> [String] {
        (0 ..< count).map { String(utf16: texts[$0]) }
    }

    /// Passes the text to `body` as the layer takes it.
    func withUTF16Text<Result>(_ body: (UnsafePointer<UInt16>) throws -> Result) rethrows -> Result {
        try withCString(encodedAs: UTF16.self, body)
    }
}

/// Texts and bytes as the layer takes them, which live as long as this object, so that a call can be given several.
final class LayerMemory {
    /// The memory given out.
    private var buffers: [UnsafeMutableRawPointer] = []

    /// Creates empty memory.
    init() {
    }

    deinit {
        for buffer in buffers {
            buffer.deallocate()
        }
    }

    /// Adds a text.
    func text(_ text: String) -> UnsafePointer<UInt16> {
        let units = Array(text.utf16) + [0]
        let buffer = UnsafeMutablePointer<UInt16>.allocate(capacity: units.count)
        buffer.initialize(from: units, count: units.count)
        buffers.append(UnsafeMutableRawPointer(buffer))
        return UnsafePointer(buffer)
    }

    /// Adds a text, if there's one.
    func text(_ text: String?) -> UnsafePointer<UInt16>? {
        text.map { self.text($0) }
    }

    /// Adds bytes; `nil` for none.
    func bytes(_ data: Data) -> UnsafePointer<UInt8>? {
        guard !data.isEmpty else {
            return nil
        }
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: data.count)
        data.copyBytes(to: buffer, count: data.count)
        buffers.append(UnsafeMutableRawPointer(buffer))
        return UnsafePointer(buffer)
    }
}

// MARK: - The main actor

/// What a call of the layer's passes its result to, once, on the main actor.
final class Completion<Value: Sendable>: Sendable {
    /// Receives the result.
    private let body: @MainActor @Sendable (Value) -> Void

    /// Creates a completion that passes the result to `body`.
    init(_ body: @escaping @MainActor @Sendable (Value) -> Void) {
        self.body = body
    }

    /// The context to give the layer, which holds the completion until ``finish(_:with:)``.
    var context: UnsafeMutableRawPointer {
        Unmanaged.passRetained(self).toOpaque()
    }

    /// Passes a result to the completion of a context of ``context``, and releases it.
    static func finish(_ context: UnsafeMutableRawPointer, with value: Value) {
        Unmanaged<Completion>.fromOpaque(context).takeRetainedValue().finish(with: value)
    }

    /// Passes a result on.
    func finish(with value: Value) {
        onMainActor { [body] in
            body(value)
        }
    }
}

/// Runs `body` in the main actor, after what was left to it before.
func onMainActor(_ body: @escaping @MainActor @Sendable () -> Void) {
    // Its priority is the same for all, so that they run in order.
    Task(priority: .userInitiated) { @MainActor in
        body()
    }
}

// MARK: - Measures

extension WLSize {
    /// Creates the layer's form of a size; zero for none.
    init(_ size: Size?) {
        self.init(width: size?.width ?? 0, height: size?.height ?? 0)
    }
}

extension WLPoint {
    /// Creates the layer's form of a point.
    init(_ point: Point) {
        self.init(x: point.x, y: point.y)
    }
}

extension WLRect {
    /// Creates the layer's form of a rectangle.
    init(_ rectangle: Rect) {
        self.init(origin: WLPoint(rectangle.origin), size: WLSize(rectangle.size))
    }
}

extension Size {
    /// Creates a size from the layer's form.
    init(_ size: WLSize) {
        self.init(width: size.width, height: size.height)
    }
}

extension Point {
    /// Creates a point from the layer's form.
    init(_ point: WLPoint) {
        self.init(x: point.x, y: point.y)
    }
}

extension Rect {
    /// Creates a rectangle from the layer's form.
    init(_ rectangle: WLRect) {
        self.init(origin: Point(rectangle.origin), size: Size(rectangle.size))
    }
}
