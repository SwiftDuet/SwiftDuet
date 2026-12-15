import WindowsLayer
import WinSDK

// MARK: - Win32Overlay

/// A native view above the page on Windows: a window of Win32's, the host, which the application fills.
///
/// What Windows calls controls are windows, and what draws by itself, such as a video player or a scene of Direct3D,
/// draws in a window that it's given, an `HWND`. SwiftDuet makes that window, places it above the page and keeps it
/// there, and the application puts in it what it wants: controls, as children of the host, or the host's handle in the
/// library that draws there.
///
/// ```swift
/// import WinSDK
///
/// @Exposed final class AgendaWindow: Window {
///     private let calendar = Win32Overlay { host in
///         // A month calendar, the host's only child, as large as the host.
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
/// ## The windows' thread
///
/// Windows of Win32's belong to the thread that creates them, and SwiftDuet's belong to a thread of its own, not to the
/// main one. A window above the page must belong to that thread too, which is why the application fills a host instead
/// of giving SwiftDuet a window of its own: create the windows that go in the host in `fill`, which runs there.
///
/// Both closures run on the windows' thread, while the main actor may be waiting for it, so they mustn't wait for the
/// main actor: start a `Task` to tell the window something. To change what is in the host from the window's code, send
/// the host a message of the application's, from `WM_APP` on, with `PostMessageW` and ``handle``, and handle it in
/// `handleMessage`.
///
/// ## The life of the host
///
/// The host is created when the overlay is first added to a window, with ``Window/addOverlay(_:)``, and destroyed, with
/// the windows in it, some time after the overlay is released. Meanwhile it goes on existing, even if the overlay is
/// removed or its window closes, so an overlay added again, to the same window or another, has what it had. What plays
/// goes on playing too: pause it in ``Window/didClose()``. Handle `WM_DESTROY` to release what belongs to the windows'
/// thread.
///
/// The host is opaque, and draws the system's window colour where the application draws nothing.
@MainActor
public final class Win32Overlay {
    /// The layer's overlay.
    private let layerOverlay: OpaquePointer
    /// The native window that shows the overlay, or `nil`.
    private weak var native: NativeWindow?
    /// The host's rectangle, from the top-left corner of the content area.
    private var frame = Rect(origin: Point(x: 0, y: 0), size: Size(width: 0, height: 0))

    /// Whether the overlay isn't seen, although a window has it; `false` by default.
    ///
    /// The clicks in its place then reach the page. If the overlay had the keyboard, the page has it.
    public var isHidden = false {
        didSet {
            if isHidden != oldValue, handle != nil {
                WLOverlaySetHidden(layerOverlay, isHidden)
            }
        }
    }

    /// Creates an overlay, which has no host until it's first added to a window.
    ///
    /// Both closures are called on the windows' thread, and mustn't wait for the main actor.
    ///
    /// - Parameters:
    ///   - fill: A closure that puts what the overlay shows in its host. It's called once, with the host, before the
    /// host is seen, when the overlay is first added to a window. The host's size is still empty then, even if the
    /// overlay has a frame: `WM_SIZE` gives it afterwards.
    ///   - handleMessage: A closure that receives the messages of the host, from then on, as a window procedure does:
    /// the host, the message and its two parameters. Return the answer to the message, or `nil` to leave it to the
    /// system. `WM_SIZE` says that the host has another size, in pixels, and `WM_COMMAND` and `WM_NOTIFY` what happened
    /// to the controls in it. Without a closure, the default, the system handles every message.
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

    /// The host, a window of Win32's, or `nil` until the overlay is first added to a window.
    ///
    /// It's the same one for the overlay's life. Use it with what can be called on any thread, such as `PostMessageW`,
    /// or a library that draws in a window that it's given. Don't move it, show it or change its parent: use
    /// ``setFrame(x:y:width:height:)``, ``isHidden`` and ``Window/addOverlay(_:)``.
    public var handle: HWND? {
        WLOverlayGetHandle(layerOverlay)?.assumingMemoryBound(to: HWND__.self)
    }

    /// Moves and resizes the overlay to a rectangle of the content area, such as the one that the page's
    /// `getBoundingClientRect()` returns for the element that leaves room for it.
    ///
    /// The rectangle is empty until it's set, so the overlay isn't seen. The overlay keeps it, in points, if it's
    /// removed and added again, and if the window moves to a screen of another scale, where it has another number of
    /// pixels.
    ///
    /// - Parameters:
    ///   - x: The left edge, in points from the left edge of the content area.
    ///   - y: The top edge, in points from the top edge of the content area.
    ///   - width: The width, in points.
    ///   - height: The height, in points.
    public func setFrame(x: Double, y: Double, width: Double, height: Double) {
        frame = Rect(origin: Point(x: x, y: y), size: Size(width: width, height: height))
        if handle != nil {
            WLOverlaySetFrame(layerOverlay, WLRect(frame))
        }
    }

    /// Shows the overlay in a native window, whose layer's window is `layerWindow`, above its page and its other
    /// overlays, after taking it away from the one that had it.
    func add(to native: NativeWindow, layerWindow: OpaquePointer) {
        if self.native !== native {
            self.native?.forgetOverlay(self)
        }
        self.native = native
        WLWindowAddOverlay(layerWindow, layerOverlay, WLRect(frame), isHidden)
    }

    /// Takes the overlay away from the native window that has it.
    func remove() {
        native = nil
        WLOverlayRemove(layerOverlay)
    }
}

// MARK: - OverlayContent

/// What an application does in an overlay's host, on the windows' thread, which the layer keeps until the host no
/// longer exists.
private final class OverlayContent: Sendable {
    /// Fills the host.
    let fill: @Sendable (HWND) -> Void
    /// Handles the host's messages, if the application does.
    let handleMessage: (@Sendable (HWND, UINT, WPARAM, LPARAM) -> LRESULT?)?

    /// Creates the content from the application's closures.
    init(
        fill: @escaping @Sendable (HWND) -> Void,
        handleMessage: (@Sendable (HWND, UINT, WPARAM, LPARAM) -> LRESULT?)?
    ) {
        self.fill = fill
        self.handleMessage = handleMessage
    }
}

/// Has the application fill an overlay's host, on the windows' thread.
private func fillOverlay(_ context: UnsafeMutableRawPointer, _ host: UnsafeMutableRawPointer) {
    let content = Unmanaged<OverlayContent>.fromOpaque(context).takeUnretainedValue()
    content.fill(host.assumingMemoryBound(to: HWND__.self))
}

/// Gives the application a message of an overlay's host, on the windows' thread.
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

/// Releases the content of an overlay that no longer exists.
private func releaseOverlay(_ context: UnsafeMutableRawPointer) {
    Unmanaged<OverlayContent>.fromOpaque(context).release()
}
