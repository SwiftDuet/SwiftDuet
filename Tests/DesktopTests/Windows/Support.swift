@testable import SwiftDuet
import Foundation
import Synchronization
import Testing
import WindowsLayer
import WinSDK

/// What the tests need to know about the session they run in.
enum Session {
    /// Whether the process's window station is one that the user sees.
    static var hasScreen: Bool {
        var flags = USEROBJECTFLAGS()
        var needed: DWORD = 0
        let isKnown = GetUserObjectInformationW(
            GetProcessWindowStation(),
            UOI_FLAGS,
            &flags,
            DWORD(MemoryLayout<USEROBJECTFLAGS>.size),
            &needed
        )
        return isKnown && flags.dwFlags & DWORD(WSF_VISIBLE) != 0
    }

    /// Whether the dialog for opening files is Windows's own, whose window the tests find and close.
    ///
    /// Applications that replace it register a library of their own for its class, for the user only, which the process
    /// takes in place of the system's. A replacement may not close when the dialog is cancelled, and its call then
    /// never returns, which stops the windows' thread from handling the menus' shortcuts.
    static var hasSystemFileDialog: Bool {
        // CLSID_FileOpenDialog's library, as the process sees it, with the user's classes over the system's.
        let key = Array(#"CLSID\{DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7}\InprocServer32"#.utf16) + [0]
        let flags = DWORD(RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ | RRF_NOEXPAND)
        var size: DWORD = 0
        guard RegGetValueW(HKEY_CLASSES_ROOT, key, nil, flags, nil, nil, &size) == ERROR_SUCCESS, size > 0 else {
            return false
        }
        var path = [WCHAR](repeating: 0, count: Int(size) / MemoryLayout<WCHAR>.size)
        guard RegGetValueW(HKEY_CLASSES_ROOT, key, nil, flags, nil, &path, &size) == ERROR_SUCCESS else {
            return false
        }
        let library = String(decoding: path.prefix { $0 != 0 }, as: UTF16.self)
        return library.split(separator: "\\").last?.lowercased() == "comdlg32.dll"
    }

    /// Prepares the process for the tests' windows, the first time it's called.
    @MainActor
    static func prepare() {
        _ = isPrepared
    }

    /// Gives the browser a directory of its own.
    @MainActor
    private static let isPrepared: Void = {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        WebView2.dataFolder = FileManager.default.temporaryDirectory.appending(path: "SwiftDuetTests.WebView2")
    }()
}

/// Waits until `condition` is true, or the time is over.
///
/// - Returns: Whether the condition became true.
@MainActor
func wait(atMost limit: Duration = .seconds(20), until condition: () -> Bool) async -> Bool {
    let end = ContinuousClock.now + limit
    while !condition() {
        guard ContinuousClock.now < end else {
            return false
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

extension NativeWindow {
    /// Win32's handle of the window.
    var handle: HWND? {
        layerWindow.flatMap(WLWindowGetHandle)?.assumingMemoryBound(to: HWND__.self)
    }

    /// Waits for what was asked of the window, and for its events.
    func settle() async {
        _ = contentSize
        await Task(priority: .userInitiated) { @MainActor in
        }.value
    }
}

/// A window of the layer's that belongs to no ``Window``, whose events are ignored, for the tests of the layer itself.
@MainActor
final class LayerWindow {
    /// The layer's window, or `nil` once it's closed.
    private(set) var pointer: OpaquePointer?

    /// Creates a hidden window: an ordinary one, unless `change` says otherwise.
    init(_ change: (inout WLWindowOptions) -> Void = { _ in }) throws {
        pointer = try NativeWindow.createLayerWindow(change)
    }

    isolated deinit {
        close()
    }

    /// Win32's handle of the window.
    var handle: HWND? {
        pointer.flatMap(WLWindowGetHandle)?.assumingMemoryBound(to: HWND__.self)
    }

    /// Where the window is, with what was asked before taken into account; all zero once it's closed.
    var geometry: WLWindowGeometry {
        pointer.map(WLWindowGetGeometry) ?? WLWindowGeometry()
    }

    /// Shows the window and makes it the active one, and waits until it's shown.
    func show() {
        if let pointer {
            WLWindowShow(pointer)
        }
        _ = geometry
    }

    /// Waits until the windows' thread has done what was asked before.
    func settle() {
        _ = geometry
    }

    /// Destroys the window.
    func close() {
        if let pointer {
            self.pointer = nil
            WLWindowDestroy(pointer)
        }
    }
}

/// Collects the problems of the windows' thread.
final class ProblemRecorder: Sendable {
    private let recorded = Mutex<[String]>([])

    /// The problems, in order.
    var messages: [String] {
        recorded.withLock { $0 }
    }

    /// Starts collecting.
    init() {
        WindowsThread.reportProblems { [self] _, message in
            recorded.withLock { $0.append(message) }
        }
    }

    /// Stops collecting.
    func stop() {
        WindowsThread.reportProblems { _, message in
            SDLogger.swiftDuet.warning(message)
        }
    }
}
