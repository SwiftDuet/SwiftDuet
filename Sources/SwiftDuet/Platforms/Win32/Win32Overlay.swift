import WindowsLayer
import WinSDK

// MARK: - Win32Overlay

/// A native Win32 child host window layered above a ``Window``'s webview on Windows.
///
/// Windows controls are themselves `HWND`s, and custom renderers (such as a video player or Direct3D swap chain) also
/// draw into an `HWND`. SwiftDuet creates and positions this host window above the page, and your application populates
/// it either with child controls or by passing ``handle`` to a rendering library.
///
/// ```swift
/// import WinSDK
///
/// @Exposed final class AgendaWindow: Window {
///     private let calendar = Win32Overlay { host in
///         // Add a month calendar control as the host's single child, matching its size.
///         _ = "SysMonthCal32".withCString(encodedAs: UTF16.self) { name in
///             CreateWindowExW(0, name, nil, DWORD(WS_CHILD | WS_VISIBLE), 0, 0, 0, 0, host, nil, nil, nil)
///         }
///     } handleMessage: { host, message, _, lParam in
///         if message == UINT(WM_SIZE) {
///             let size = UInt32(truncatingIfNeeded: lParam)
///             MoveWindow(GetWindow(host, UINT(GW_CHILD)), 0, 0, Int32(size & 0xFFFF), Int32(size >> 16), true)
///         }
///         return nil
///     }
///
///     override func didAttach() {
///         addOverlay(calendar)
///     }
///
///     @Invocable func placeCalendar(x: Double, y: Double, width: Double, height: Double) {
///         calendar.setFrame(x: x, y: y, width: width, height: height)
///     }
/// }
/// ```
///
/// ## The windows thread
///
/// Win32 windows belong to the thread that creates them, and SwiftDuet runs all native windows on a dedicated windows
/// thread rather than the main thread. Any child controls placed inside an overlay must live on that same thread, which
/// is why SwiftDuet provides the host `HWND` inside `fill` instead of adopting an externally created `HWND`.
///
/// Both `fill` and `handleMessage` execute on the windows thread while the main actor may be blocked waiting on it, so
/// they must never wait on the main actor (use `Task { @MainActor in ... }` to notify your window). To update the
/// overlay from main-actor code, post an application-defined message (`WM_APP` or above) to ``handle`` with
/// `PostMessageW` and handle it in `handleMessage`.
///
/// ## Host lifetime
///
/// The host `HWND` is created when the overlay is first added to a window via ``Window/addOverlay(_:)`` and destroyed
/// (along with its child windows) after the `Win32Overlay` is deallocated. Removing an overlay or closing its window
/// keeps the host alive so it can be re-added later with its state intact. Any active playback continues across
/// removal, so pause or stop it in ``Window/didClose()``. Handle `WM_DESTROY` in `handleMessage` to release resources
/// tied to the windows thread.
///
/// The host window is opaque and fills unpainted areas with the system window background colour.
@MainActor
public final class Win32Overlay {
    /// Underlying `WLOverlay` pointer.
    private let layerOverlay: OpaquePointer
    /// Currently attached native window, or `nil` when detached.
    private weak var native: NativeWindow?
    /// Overlay bounds in points relative to the top-left corner of the window's content area.
    private var frame = Rect(origin: Point(x: 0, y: 0), size: Size(width: 0, height: 0))

    /// Whether the overlay is hidden while attached (`false` by default).
    ///
    /// When hidden, pointer clicks pass through to the page underneath, and focus returns to the page if the overlay
    /// held keyboard focus.
    public var isHidden = false {
        didSet {
            if isHidden != oldValue, handle != nil {
                WLOverlaySetHidden(layerOverlay, isHidden)
            }
        }
    }

    /// Creates an overlay; its native host `HWND` is not created until first added to a window.
    ///
    /// Both closures execute on the windows thread and must never block waiting on the main actor.
    ///
    /// - Parameters:
    ///   - fill: Called once with the host `HWND` when the overlay is first attached, before the host becomes visible.
    /// Its initial size is zero even if ``setFrame(x:y:width:height:)`` was already called; the frame arrives right
    /// after via `WM_SIZE`.
    ///   - handleMessage: Optional window procedure hook for the host `HWND`. Return an `LRESULT` to handle the
    /// message, or `nil` to pass it to `DefWindowProcW`. Typically used for `WM_SIZE` (pixel dimensions), `WM_COMMAND`,
    /// and
    ///     `WM_NOTIFY`. When `nil` (the default), all messages go to the system.
    public init(
        fill: @escaping @Sendable (HWND) -> Void,
        handleMessage: (@Sendable (HWND, UINT, WPARAM, LPARAM) -> LRESULT?)? = nil
    ) {
        let content = OverlayContent(fill: fill, handleMessage: handleMessage)
        var handlers = WLOverlayHandlers(
            fill: fillOverlay,
            message: handleMessage == nil ? nil : handleOverlayMessage,
            release: releaseOverlay
        )
        layerOverlay = WLOverlayCreate(&handlers, Unmanaged.passRetained(content).toOpaque())
    }

    isolated deinit {
        WLOverlayDestroy(layerOverlay)
    }

    /// Win32 `HWND` of the overlay's host window, or `nil` until first added to a window.
    ///
    /// Remains the same `HWND` for the lifetime of the overlay. Do not move, show, hide, or reparent it directly; use
    /// ``setFrame(x:y:width:height:)``, ``isHidden``, and ``Window/addOverlay(_:)``.
    public var handle: HWND? {
        WLOverlayGetHandle(layerOverlay)?.assumingMemoryBound(to: HWND__.self)
    }

    /// Sets the overlay's bounds in points relative to the window's content area (for example, matching an HTML slot's
    /// `getBoundingClientRect()`).
    ///
    /// The frame starts empty, keeping the overlay invisible until set. The bounds are remembered in points across
    /// detach/reattach and automatically rescaled if the window moves to a monitor with a different DPI.
    ///
    /// - Parameters:
    ///   - x: Left edge in points from the content area's left edge.
    ///   - y: Top edge in points from the content area's top edge.
    ///   - width: Width in points.
    ///   - height: Height in points.
    public func setFrame(x: Double, y: Double, width: Double, height: Double) {
        frame = Rect(origin: Point(x: x, y: y), size: Size(width: width, height: height))
        if handle != nil {
            WLOverlaySetFrame(layerOverlay, WLRect(frame))
        }
    }

    /// Attaches the overlay to `native` (`layerWindow`) above its webview and existing overlays, detaching it from any
    /// previous window.
    func add(to native: NativeWindow, layerWindow: OpaquePointer) {
        if self.native !== native {
            self.native?.forgetOverlay(self)
        }
        self.native = native
        WLWindowAddOverlay(layerWindow, layerOverlay, WLRect(frame), isHidden)
    }

    /// Detaches the overlay from its current native window while keeping its host `HWND` alive.
    func remove() {
        native = nil
        WLOverlayRemove(layerOverlay)
    }
}

// MARK: - OverlayContent

/// Retained callback container kept alive by WindowsLayer until the overlay is destroyed.
private final class OverlayContent: Sendable {
    /// Host population closure.
    let fill: @Sendable (HWND) -> Void
    /// Optional host message hook.
    let handleMessage: (@Sendable (HWND, UINT, WPARAM, LPARAM) -> LRESULT?)?

    /// Stores the overlay closures.
    init(
        fill: @escaping @Sendable (HWND) -> Void,
        handleMessage: (@Sendable (HWND, UINT, WPARAM, LPARAM) -> LRESULT?)?
    ) {
        self.fill = fill
        self.handleMessage = handleMessage
    }
}

/// C callback invoking the overlay's `fill` closure on the windows thread.
private func fillOverlay(_ context: UnsafeMutableRawPointer, _ host: UnsafeMutableRawPointer) {
    let content = Unmanaged<OverlayContent>.fromOpaque(context).takeUnretainedValue()
    content.fill(host.assumingMemoryBound(to: HWND__.self))
}

/// C callback forwarding a host window message to `handleMessage` on the windows thread.
private func handleOverlayMessage(
    _ context: UnsafeMutableRawPointer,
    _ host: UnsafeMutableRawPointer,
    _ message: UInt32,
    _ wParam: UInt,
    _ lParam: Int,
    _ answer: UnsafeMutablePointer<Int>
) -> Bool {
    let content = Unmanaged<OverlayContent>.fromOpaque(context).takeUnretainedValue()
    let result = content.handleMessage?(
        host.assumingMemoryBound(to: HWND__.self),
        message,
        WPARAM(wParam),
        LPARAM(lParam)
    )
    guard let result else {
        return false
    }
    answer.pointee = Int(result)
    return true
}

/// C callback releasing the retained `OverlayContent` once the overlay is destroyed.
private func releaseOverlay(_ context: UnsafeMutableRawPointer) {
    Unmanaged<OverlayContent>.fromOpaque(context).release()
}
