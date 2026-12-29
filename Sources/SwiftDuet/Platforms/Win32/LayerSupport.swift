import Foundation
import Synchronization
import WindowsLayer

// MARK: - WindowsThread

/// Manages the dedicated WindowsLayer UI thread that owns all native windows, webviews, and dialogs.
///
/// The thread starts lazily on first use. Modal loops (such as open dialogs or window dragging) run exclusively on this
/// thread, keeping the main actor responsive.
enum WindowsThread {
    /// Severity level for asynchronous diagnostic messages from WindowsLayer.
    enum ProblemLevel: Sendable {
        /// Informational diagnostic useful for debugging.
        case debug
        /// Recoverable failure or unexpected condition.
        case warning
    }

    /// Registered problem callback.
    private static let problemHandler = Mutex<(@Sendable (ProblemLevel, String) -> Void)?>(nil)

    /// Registers a callback to receive asynchronous diagnostics from WindowsLayer. Safe to call from any thread.
    static func reportProblems(to handler: @escaping @Sendable (ProblemLevel, String) -> Void) {
        problemHandler.withLock { $0 = handler }
        WLSetProblemHandler(receiveProblem)
    }

    /// Forwards a diagnostic message to the registered handler.
    fileprivate static func report(_ message: String, level: ProblemLevel) {
        let handler = problemHandler.withLock { $0 }
        handler?(level, message)
    }

    /// Closes all open UI resources and stops the windows thread before process exit (waiting up to a few seconds). No
    /// further WindowsLayer objects can be created afterwards.
    static func stop() {
        WLStop()
    }

    /// Whether the process is ending and Windows has already terminated every other thread, so waiting for one would
    /// never end.
    static var isProcessEnding: Bool {
        WLIsProcessEnding()
    }
}

/// C callback forwarding asynchronous WindowsLayer diagnostics to ``WindowsThread``.
private func receiveProblem(_ level: WLProblemLevel, _ message: UnsafePointer<UInt16>) {
    switch level {
    case .debug: WindowsThread.report(String(utf16: message), level: .debug)
    case .warning: WindowsThread.report(String(utf16: message), level: .warning)
    }
}

// MARK: - WindowsError

/// A failed Win32 or COM call represented by its `HRESULT`.
struct WindowsError: Error, Sendable, Equatable, CustomStringConvertible {
    /// Underlying Windows `HRESULT` code.
    let result: Int32

    /// Creates a `WindowsError` from an `HRESULT`.
    init(result: Int32) {
        self.result = result
    }

    /// Whether the error is `HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND)`.
    var isFileNotFound: Bool {
        result == Int32(bitPattern: 0x8007_0002)
    }

    /// Error representing an aborted operation (`E_ABORT`), such as a request cancelled when a page closes.
    static let aborted = WindowsError(result: Int32(bitPattern: 0x8000_4004))

    /// Whether the user cancelled the operation (`HRESULT_FROM_WIN32(ERROR_CANCELLED)`).
    var isCancelled: Bool {
        result == Int32(bitPattern: 0x8007_04C7)
    }

    /// Human-readable system message and hexadecimal `HRESULT` code.
    var description: String {
        let number = "0x" + String(UInt32(bitPattern: result), radix: 16, uppercase: true)
        var buffer = [UInt16](repeating: 0, count: 512)
        let length = WLDescribe(result, &buffer, buffer.count)
        guard length > 0 else {
            return "error \(number)"
        }
        return "\(String(decoding: buffer.prefix(length), as: UTF16.self)) (error \(number))"
    }

    /// Throws ``WindowsError`` if `result` indicates failure (`result < 0`).
    static func check(_ result: WLResult) throws(WindowsError) {
        if result < 0 {
            throw WindowsError(result: result)
        }
    }
}

// MARK: - UTF-16 strings and temporary buffers

extension String {
    /// Decodes a null-terminated UTF-16 C string from WindowsLayer.
    init(utf16 text: UnsafePointer<UInt16>) {
        self.init(decodingCString: text, as: UTF16.self)
    }

    /// Decodes an optional null-terminated UTF-16 C string from WindowsLayer.
    init?(utf16 text: UnsafePointer<UInt16>?) {
        guard let text else {
            return nil
        }
        self.init(utf16: text)
    }

    /// Decodes a C array of `count` null-terminated UTF-16 strings.
    static func array(utf16 texts: UnsafePointer<UnsafePointer<UInt16>>, count: Int) -> [String] {
        (0 ..< count).map { String(utf16: texts[$0]) }
    }

    /// Passes a null-terminated UTF-16 pointer to `body`.
    func withUTF16Text<Result>(_ body: (UnsafePointer<UInt16>) throws -> Result) rethrows -> Result {
        try withCString(encodedAs: UTF16.self, body)
    }
}

/// Scoped arena allocating temporary null-terminated UTF-16 strings and byte buffers for C calls that need multiple
/// pointers alive simultaneously; all buffers are freed on `deinit`.
final class LayerMemory {
    /// Allocated raw buffers freed on deallocation.
    private var buffers: [UnsafeMutableRawPointer] = []

    /// Creates an empty temporary buffer arena.
    init() {
    }

    deinit {
        for buffer in buffers {
            buffer.deallocate()
        }
    }

    /// Allocates a null-terminated UTF-16 copy of `text` valid for the lifetime of this `LayerMemory`.
    func text(_ text: String) -> UnsafePointer<UInt16> {
        let units = Array(text.utf16) + [0]
        let buffer = UnsafeMutablePointer<UInt16>.allocate(capacity: units.count)
        buffer.initialize(from: units, count: units.count)
        buffers.append(UnsafeMutableRawPointer(buffer))
        return UnsafePointer(buffer)
    }

    /// Allocates a null-terminated UTF-16 copy of `text` if non-`nil`.
    func text(_ text: String?) -> UnsafePointer<UInt16>? {
        text.map { self.text($0) }
    }

    /// Allocates a copy of `data`, or returns `nil` if empty.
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

// MARK: - Main-actor bridging

/// One-shot callback wrapper marshalling a result from a WindowsLayer C callback back onto the main actor.
final class Completion<Value: Sendable>: Sendable {
    /// Main-actor closure invoked with the result.
    private let body: @MainActor @Sendable (Value) -> Void

    /// Creates a completion wrapper invoking `body`.
    init(_ body: @escaping @MainActor @Sendable (Value) -> Void) {
        self.body = body
    }

    /// Retained opaque pointer to pass as a C `context` argument until ``finish(_:with:)`` consumes it.
    var context: UnsafeMutableRawPointer {
        Unmanaged.passRetained(self).toOpaque()
    }

    /// Consumes the retained `context` pointer and delivers `value` on the main actor.
    static func finish(_ context: UnsafeMutableRawPointer, with value: Value) {
        Unmanaged<Completion>.fromOpaque(context).takeRetainedValue().finish(with: value)
    }

    /// Schedules delivery of `value` to `body` on the main actor.
    func finish(with value: Value) {
        onMainActor { [body] in
            body(value)
        }
    }
}

/// Enqueues `body` on the main actor while preserving FIFO ordering across calls.
func onMainActor(_ body: @escaping @MainActor @Sendable () -> Void) {
    // Use a fixed priority so enqueued main-actor tasks execute in submission order.
    Task(priority: .userInitiated) { @MainActor in
        body()
    }
}

// MARK: - Geometry conversions

extension WLSize {
    /// Converts an optional `Size` to `WLSize` (defaulting `nil` to zero).
    init(_ size: Size?) {
        self.init(width: size?.width ?? 0, height: size?.height ?? 0)
    }
}

extension WLPoint {
    /// Converts a `Point` to `WLPoint`.
    init(_ point: Point) {
        self.init(x: point.x, y: point.y)
    }
}

extension WLRect {
    /// Converts a `Rect` to `WLRect`.
    init(_ rectangle: Rect) {
        self.init(origin: WLPoint(rectangle.origin), size: WLSize(rectangle.size))
    }
}

extension Size {
    /// Converts a `WLSize` to `Size`.
    init(_ size: WLSize) {
        self.init(width: size.width, height: size.height)
    }
}

extension Point {
    /// Converts a `WLPoint` to `Point`.
    init(_ point: WLPoint) {
        self.init(x: point.x, y: point.y)
    }
}

extension Rect {
    /// Converts a `WLRect` to `Rect`.
    init(_ rectangle: WLRect) {
        self.init(origin: Point(rectangle.origin), size: Size(rectangle.size))
    }
}

// MARK: - Colour conversions

extension Color {
    /// The colour as `0xRRGGBB` for `WindowsLayer`, without its alpha channel.
    var rgb: UInt32 {
        argb & 0x00FF_FFFF
    }
}
