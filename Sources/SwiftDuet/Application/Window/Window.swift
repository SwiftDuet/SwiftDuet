import Foundation

/// A window that shows a web page, and the controller of that page.
///
/// A `Window` is the *controller* in the Model-View-Controller sense: the *view* is the web page, shown in the system's
/// webview, and the *model* is the state you keep in Swift. You don't use `Window` directly. Instead, you subclass it,
/// override ``page`` to say which page it shows, and override the `did…` methods for the events you care about.
///
/// ```swift
/// @Exposed final class MainWindow: Window {
///     override var page: any Page {
///         LocalPage(index: Bundle.module.url(forResource: "index", withExtension: "html", subdirectory: "Web")!)
///     }
///
///     init() {
///         super.init(title: "Hello")
///     }
///
///     @Ask func canClose() async throws(AskError) -> Bool
///
///     override func shouldClose() async -> Bool {
///         (try? await canClose()) ?? true
///     }
/// }
/// ```
///
/// To share state with the page, receive actions from it and ask it questions, mark the subclass with
/// ``Exposed(_:)``, publish properties with ``Tell(_:emit:)``, expose methods with ``Invocable(_:arguments:)``,
/// and declare questions with ``Ask(_:arguments:timeout:)``.
///
/// The kind of window, such as an ordinary window or a tool window, and the limits of its size are given to the
/// initializer as a ``WindowConfiguration``. The window's own properties, such as ``size`` and ``position``, hold only
/// its current state.
///
/// To let the user choose files or directories in the system's dialogs, use ``present(_:)-(FileDialog<Answer>)``; to
/// print a document, ``present(_:)-(PrintDialog)``; to share something with other applications,
/// ``present(_:)-(ShareSheet)``. To give the window menus of its own, override ``menuBar``.
///
/// ### Lifecycle
///
/// A new window only holds its configuration and its state; nothing native exists yet. Calling
/// ``Desktop/attach(_:)`` creates the native window and the webview, both hidden, reads ``page`` and starts loading it.
/// When the page finishes loading, ``didLoad()`` shows the window, so the user never sees a blank page. To show it at
/// another time, or to keep it hidden, override ``didLoad()``.
///
/// When the user closes the window, ``shouldClose()`` is asked first. Calling ``close()`` closes it without asking.
/// Either way, the windows it owns are closed first, the native objects are destroyed, ``didClose()`` is called, and
/// ``Desktop`` releases the window. The window keeps its configuration and state, and can be attached again, which
/// reads its page again and loads it. The lifecycle never depends on `deinit`.
///
/// ### Threading
///
/// `Window` is isolated to the main actor, because the system's graphics APIs must be used from the main thread.
/// A reference to a window can still be passed between tasks and actors, but its members are used on the main actor.
@MainActor
open class Window {
    /// The size of a window created without one, until its page is measured.
    static let defaultSize = Size(width: 800, height: 600)

    /// The smallest size a window gets when it's sized to fit its page.
    static let smallestFittedSize = Size(width: 200, height: 100)

    /// The default `Content-Security-Policy` header of pages served by SwiftDuet (section 4.2 of the design).
    static let defaultContentSecurityPolicy = "script-src 'self'; object-src 'none'; base-uri 'self'"

    /// The text shown in the window's title bar.
    public var title: String {
        didSet {
            native?.setTitle(title)
        }
    }

    /// The size of the window's content area, where the page is shown.
    ///
    /// The size doesn't include the title bar. Setting it resizes the window. A size outside the limits of the
    /// ``configuration``, set with ``WindowConfiguration/minimumSize(_:)`` and
    /// ``WindowConfiguration/maximumSize(_:)``, is clamped to them.
    ///
    /// When the user resizes the window, this property changes and ``didResize(to:)`` is called.
    ///
    /// A window created without a size is sized to fit its page when the page first loads, before ``didLoad()`` is
    /// called. This is a best effort: the page is measured once, and the window doesn't follow later changes to the
    /// page.
    public var size: Size {
        get {
            native?.contentSize ?? storedSize
        }
        set {
            fitsPageOnFirstLoad = false
            let size = clamped(newValue)
            if let native {
                native.setContentSize(size)
            }
            else {
                storedSize = size
            }
        }
    }

    /// The position of the window's top-left corner, including its frame.
    ///
    /// The position is measured in points from the top-left corner of the main screen, with `y` growing downwards. With
    /// several screens, it can be negative, for example on a screen to the left of the main one.
    ///
    /// Before the window is first attached, this property is `nil`, unless the window was given a
    /// ``WindowPosition/point(_:)``: the window appears where its initial ``WindowPosition`` says. Setting a point
    /// moves the window there; setting `nil` centres it. When the user moves the window, this property changes and
    /// ``didMove(to:)`` is called. A window attached again appears where it was.
    ///
    /// - Note: Some platforms don't let applications know or choose where their windows are. Code that uses the
    /// position must handle `nil`.
    public var position: Point? {
        get {
            guard let native else {
                return placement.point
            }
            return native.position
        }
        set {
            placesAfterFitting = false
            let placement = newValue.map(WindowPosition.point) ?? .center
            if let native {
                // Platforms that do not expose window position also forbid programmatic positioning.
                let current: Point? = native.position
                guard let current else {
                    SDLogger.swiftDuet.warning(
                        "\(type(of: self)) can't be moved, because this platform doesn't let applications "
                            + "choose where their windows are"
                    )
                    return
                }
                native.setPosition(origin(at: placement, of: native) ?? current)
            }
            else {
                self.placement = placement
            }
        }
    }

    /// Platform-specific window configuration defining frame chrome, size bounds, and window ownership.
    ///
    /// Passed to ``init(title:size:position:configuration:)`` and fixed for the lifetime of the window. See
    /// ``WindowConfiguration``.
    public let configuration: WindowConfiguration

    /// `Content-Security-Policy` header sent for HTML pages served directly by SwiftDuet for this window.
    ///
    /// By default, only scripts served by the application may run (blocking inline scripts, `eval`, and external script
    /// origins). Set a custom policy string or `nil` to omit the header; `<meta http-equiv="Content-Security-Policy">`
    /// elements inside the page can only tighten this policy further.
    ///
    /// Applies to SwiftDuet-served HTML; ``ExternalPage`` responses use whatever policy their server sends. Changes
    /// take effect on the next page load.
    public var contentSecurityPolicy: String? = Window.defaultContentSecurityPolicy

    /// Opacity of the webview displaying the page (`0` = invisible, `1` = opaque).
    ///
    /// Applies to the entire webview (including its own background) layered over the window background (or
    /// behind-window transparency for ``WindowConfiguration/transparent(_:)`` windows), without affecting the title
    /// bar. To fade individual elements, use CSS `opacity` instead.
    ///
    /// ```swift
    /// @Invocable func dim(_ isDimmed: Bool) {
    ///     webViewOpacity = isDimmed ? 0.5 : 1
    /// }
    /// ```
    ///
    /// Values outside `0...1` are clamped; assigning `NaN` logs a programming error and preserves the previous value.
    /// The opacity persists while detached and reapplies on re-attachment. Defaults to `1`.
    ///
    /// On Windows, WebView2 cannot render translucently over a parent Win32 HWND, so the webview is hidden below `0.5`
    /// and fully opaque from `0.5` up. While hidden, WebView2 throttles the page's animations and some of its tasks.
    public var webViewOpacity: Double = 1 {
        didSet {
            guard !webViewOpacity.isNaN else {
                programmingError(
                    "\(type(of: self)).webViewOpacity was set to a value that is not a number; it stays \(oldValue)"
                )
                webViewOpacity = oldValue
                return
            }
            webViewOpacity = min(max(webViewOpacity, 0), 1)
            native?.setWebViewOpacity(webViewOpacity)
        }
    }

    /// URL of the page currently displayed in the window, or `nil` if no page has loaded.
    ///
    /// Tracks navigations, server redirects, and client-side updates via `history.pushState` or hash links, calling
    /// ``didChangeLocation(to:)`` on each change. SwiftDuet-served pages use an application origin (such as
    /// `be://be.localhost/index.html` on macOS or `https://be.localhost/index.html` on Windows); ``ExternalPage`` and
    /// ``WebSitePage`` use their own origins.
    ///
    /// During navigation, this may optimistically reflect the target URL and revert if loading fails; intercepted
    /// ``WebSitePage`` callback URLs are never reported here. Returns `nil` before attachment, after closing, and until
    /// the initial page appears.
    public var currentLocation: URL? {
        location
    }

    /// A Boolean value indicating whether the window is currently attached to ``Desktop``.
    ///
    /// An attached window holds a native window and webview even while hidden.
    public var isAttached: Bool {
        native != nil
    }

    /// A Boolean value indicating whether the window is attached and visible (including when minimised).
    public var isVisible: Bool {
        native?.isShown ?? false
    }

    /// A Boolean value indicating whether the window is currently minimised.
    ///
    /// Updates asynchronously when the OS notifies SwiftDuet (just before ``didMinimize()``, ``didMaximize()``, or
    /// ``didRestore()``), rather than synchronously inside ``minimize()``. Always `false` while detached.
    public var isMinimized: Bool {
        displayState == .minimized
    }

    /// A Boolean value indicating whether the window is currently maximised.
    ///
    /// Always `false` while minimised (even if it will unminimise maximised) or detached. On macOS, a window counts as
    /// maximised when full screen or covering more than 90% of its screen's visible frame; see ``didMaximize()``. Like
    /// ``isMinimized``, updates asynchronously when notified by the OS.
    ///
    /// A full-screen window counts as maximised on every platform; ``isFullScreen`` tells the two apart.
    public var isMaximized: Bool {
        displayState == .maximized
    }

    /// A Boolean value indicating whether the window is in full screen, covering the whole of its screen.
    ///
    /// Updates asynchronously when the OS notifies SwiftDuet (just before ``didEnterFullScreen()`` or
    /// ``didExitFullScreen()``), rather than synchronously inside ``enterFullScreen()``, and also when the user enters
    /// or leaves full screen, such as with macOS's green button. ``isMaximized`` is `true` too, except while the window
    /// is minimised, which doesn't take it out of full screen. Always `false` while detached.
    public private(set) var isFullScreen = false

    /// Stored content size used while detached.
    private var storedSize: Size
    /// Initial attachment placement, or the most recent known position while attached.
    private var placement: WindowPosition
    /// Whether initial attachment should size the window to fit its content because no explicit size was given.
    private var fitsPageOnFirstLoad: Bool
    /// Whether placement should be recomputed after initial auto-sizing because no explicit point was given.
    private var placesAfterFitting: Bool
    /// Whether ``shouldClose()`` is being asked, for a close request or the application's termination, so that it isn't
    /// asked twice at once.
    private var isAskingToClose = false
    /// Re-entrancy guard set while evaluating ``menuBar``.
    private var isReadingMenuBar = false
    /// Re-entrancy guard set while evaluating ``hotkeys``.
    private var isReadingHotkeys = false
    /// Re-entrancy guard set while evaluating ``page``.
    private var isReadingPage = false
    /// Re-entrancy guard set while evaluating ``shape(for:)``.
    private var isReadingShape = false
    /// Why the last shape that ``shape(for:)`` returned couldn't be drawn, so that it's reported once, not at every
    /// resize. The problem is kept rather than the shape, since a shape with a NaN is never equal to itself.
    private var reportedShapeProblem: String?
    /// The address of the page shown, while the window is attached.
    private var location: URL?
    /// Last page loaded into the webview so ``updatePage()`` skips redundant reloads when unchanged.
    private var loadedPage: AnyHashable?
    /// Whether the page should reload when shown after the web content process terminated while hidden.
    private var reloadsWhenShown = false
    /// Whether the page was asked to load and hasn't finished, so that a process that ends meanwhile makes it load
    /// again at once, even in a hidden window: its ``didLoad()`` was coming anyway.
    private var isLoadingPage = false
    /// How many times the window asked its native window to load a page, so that a measurement of a page that another
    /// replaced is dropped.
    private var pageLoads = 0
    /// When the page was loaded again after its process ended, while the window is attached.
    private var contentProcessRestarts = ContentProcessRestarts()
    /// Most recent display state reported by the native window while attached.
    private var displayState = WindowDisplayState.normal
    /// Presenter managing modal, file, print, and share dialogs for this window (one at a time).
    let dialogs = DialogPresenter()
    /// Item ID generator for this window's menu bar.
    let menuIdentities = MenuItemIdentities()
    /// Number allocator for this window's hotkeys.
    let hotkeyIdentities = MenuItemIdentities()
    /// The hotkeys last read from ``hotkeys``, while attached.
    private var readHotkeys: [Hotkey] = []
    /// The hotkeys that work, without those that break a rule or have a shortcut of the menu bar's.
    private(set) var resolvedHotkeys = ResolvedHotkeys()
    /// The shortcuts of the window's own menu bar, or `nil` if it has none.
    private var menuShortcuts: Set<KeyboardShortcut>?
    /// Position of the last time this window gained the focus among all the windows' (0 if it never did).
    private(set) var focusOrder = 0
    /// The ``focusOrder`` of the window that gained the focus last.
    private static var lastFocusOrder = 0
    /// Underlying native window and webview while attached.
    private(set) var native: NativeWindow?
    /// Web process group shared by this window while attached in one.
    var webProcessGroup: WebProcessGroup?
    /// Status item owning this popover/tool window, if any.
    weak var statusItem: StatusItem?
    /// Bridge to the active page; replacing or clearing it closes the old bridge and cancels pending calls.
    var bridge: Bridge? {
        didSet {
            if oldValue !== bridge {
                oldValue?.close()
            }
        }
    }

    /// Creates a window.
    ///
    /// The window remains inactive until attached via ``Desktop/attach(_:)``; subclasses supply content by overriding
    /// ``page``.
    ///
    /// ```swift
    /// super.init(
    ///     title: "Library",
    ///     position: .topLeft,
    ///     configuration: .normal.minimumSize(Size(width: 400, height: 300))
    /// )
    /// ```
    ///
    /// - Parameters:
    ///   - title: Text shown in the window title bar.
    ///   - size: Content area size (excluding title bar), or `nil` to size the window to fit its page on initial load
    /// (best effort). Clamped to `configuration` size limits.
    ///   - position: Initial attachment position. Defaults to ``WindowPosition/cascade``, offsetting down and right
    /// from the last attached window.
    ///   - configuration: Platform window style, bounds, and ownership configuration. Defaults to
    ///     ``WindowConfiguration/normal``.
    public init(
        title: String = "",
        size: Size? = nil,
        position: WindowPosition = .cascade,
        configuration: WindowConfiguration = .normal
    ) {
        self.title = title
        self.configuration = configuration
        storedSize = Self.clamp(
            size ?? Self.defaultSize,
            minimum: configuration.platformMinimumSize,
            maximum: configuration.platformMaximumSize
        )
        placement = position
        fitsPageOnFirstLoad = size == nil
        placesAfterFitting = position.point == nil
    }

    // MARK: Showing and closing

    /// Displays the window and makes it key.
    ///
    /// The window must be attached. By default, ``didLoad()`` calls this automatically after initial load, so you only
    /// need to call it explicitly if overriding ``didLoad()`` or revealing a hidden window. If the web content process
    /// terminated while hidden, calling this reloads the page. The window of a ``StatusItem`` whose
    /// ``StatusItem/keepsWindowLoaded`` is `false` is attached only while a click has opened it.
    public func show() {
        guard let native = attachedNative() else {
            return
        }
        native.show()
        if reloadsWhenShown {
            reloadAfterContentProcessEnded()
        }
    }

    /// Brings the window forward and gives it keyboard focus.
    ///
    /// ```swift
    /// override func mouseDidEnter() {
    ///     activate()
    /// }
    /// ```
    ///
    /// Hidden or minimised windows are shown first. Unlike ``show()``, this also asks the OS to activate the
    /// application if another application is currently frontmost (the OS may ignore this if the app lacks recent user
    /// interaction, deferring focus until the user activates the app).
    ///
    /// On Linux Wayland, focus requires a compositor activation token from recent user input; GNOME converts
    /// unsolicited activation requests into "Window is ready" notifications. To avoid unwanted notifications,
    /// already-visible windows on Wayland are not re-presented (X11 skips re-presenting only when active or when no
    /// window of the app is focused). Hidden and minimised windows are still presented.
    ///
    /// Calls ``didGainFocus()`` once keyboard focus arrives. The window must be attached. Like ``show()``, reloads the
    /// page if its web process died while hidden.
    public func activate() {
        guard let native = attachedNative() else {
            return
        }
        native.activate()
        if reloadsWhenShown {
            reloadAfterContentProcessEnded()
        }
    }

    /// Requests the user's attention without stealing focus (for example, when a background export completes).
    ///
    /// ```swift
    /// func exportDidFinish() {
    ///     status = "Exported"
    ///     requestAttention()
    /// }
    /// ```
    ///
    /// Bounces the Dock icon on macOS and flashes the taskbar button on Windows (or the owner's taskbar button for
    /// owned windows); see ``AttentionRequest`` for urgency levels. No-op on Linux because GTK 4 lacks a cross-desktop
    /// API.
    ///
    /// Automatically cancels when the user activates the app (macOS) or window (Windows), or when calling
    /// ``cancelAttentionRequest()``, hiding, or closing the window. Replaces any prior request, and is ignored while
    /// the window is hidden or already active/frontmost. Minimised windows can still request attention.
    ///
    /// The window must be attached.
    ///
    /// - Parameter request: Urgency level; defaults to ``AttentionRequest/informational``.
    public func requestAttention(_ request: AttentionRequest = .informational) {
        guard let native = attachedNative(), native.isShown else {
            return
        }
        native.requestAttention(request)
    }

    /// Cancels an active user-attention request, if still pending (no-op when unattached or inactive).
    ///
    /// Useful when the underlying event has already been handled elsewhere.
    public func cancelAttentionRequest() {
        native?.cancelAttentionRequest()
    }

    /// Hides the window without closing it.
    ///
    /// The window stays attached, keeps its page and state, and can be shown again with ``show()``. Its request for the
    /// user's attention, if any, ends. If the window isn't attached, this method does nothing.
    ///
    /// The window of a ``StatusItem`` whose ``StatusItem/keepsWindowLoaded`` is `false` closes instead, once it has
    /// hidden: a click on the item opens it again.
    public func hide() {
        guard let native else {
            return
        }
        native.cancelAttentionRequest()
        native.hide()
        statusItem?.windowDidHide(self)
    }

    /// Minimises the window, as its minimise button does.
    ///
    /// Use it, with ``maximize()`` and ``restore()``, when the page draws the window's buttons itself, as a window
    /// without a frame must:
    ///
    /// ```swift
    /// @Invocable func minimizeWindow() {
    ///     minimize()
    /// }
    ///
    /// @Invocable func zoomWindow() {
    ///     if isMaximized {
    ///         restore()
    ///     }
    ///     else {
    ///         maximize()
    ///     }
    /// }
    /// ```
    ///
    /// Minimises the window into the Dock (macOS), taskbar (Windows), or desktop panel (Linux, where the compositor may
    /// ignore requests). When minimised, ``isMinimized`` becomes `true` and ``didMinimize()`` runs asynchronously.
    ///
    /// Has no effect if already minimised, hidden, attached to a ``StatusItem``, or configured with
    /// ``WindowConfiguration/minimizable(_:)`` set to `false` (borderless windows keep minimisation enabled). The
    /// window must be attached.
    public func minimize() {
        guard let native = attachedNative(), native.isShown, statusItem == nil else {
            return
        }
        native.minimize()
    }

    /// Maximises the window to fill the available screen work area (excluding the menu bar, Dock, taskbar, or panels),
    /// subject to its maximum size constraints.
    ///
    /// Unminimises a minimised window first. Updates ``isMaximized`` to `true` and calls ``didMaximize()``
    /// asynchronously. Calling ``restore()`` returns the window to its prior bounds.
    ///
    /// On macOS, this zooms the window (matching a title bar double-click) rather than entering full screen, and counts
    /// as maximised only if it then covers over 90% of the screen's visible frame (so small maximum-size windows stay
    /// unmaximised). Linux compositors may ignore the request.
    ///
    /// Has no effect if already maximised, hidden, attached to a ``StatusItem``, or configured with
    /// ``WindowConfiguration/resizable(_:)`` set to `false`. The window must be attached.
    public func maximize() {
        guard let native = attachedNative(), native.isShown, statusItem == nil else {
            return
        }
        native.maximize()
    }

    /// Unminimises a minimised window, takes a window out of full screen, or restores a maximised window to its
    /// previous size and position.
    ///
    /// Minimised windows return to their pre-minimised state (normal, maximised or full screen) and may be activated by
    /// the OS. Full-screen windows return to the state they were in before, as with ``exitFullScreen()``, and maximised
    /// windows to their prior normal bounds. Updates ``isMinimized`` / ``isMaximized`` and calls ``didRestore()`` (or
    /// ``didMaximize()`` if unminimised directly into maximised state) asynchronously.
    ///
    /// On macOS, windows manually dragged to fill the screen without zooming have no prior zoomed frame and stay
    /// unchanged. Linux compositors may ignore the request.
    ///
    /// Has no effect if not minimised, maximised or in full screen, hidden, or attached to a ``StatusItem``. The window
    /// must be
    /// attached.
    public func restore() {
        guard let native = attachedNative(), native.isShown, statusItem == nil else {
            return
        }
        native.restore()
    }

    /// Makes the window cover the whole of its screen, without its title bar and borders.
    ///
    /// Unminimises a minimised window first. Updates ``isFullScreen`` to `true` and calls ``didEnterFullScreen()``
    /// asynchronously, after the system's animation if it has one. ``exitFullScreen()`` returns the window to its
    /// previous bounds. No key leaves full screen by itself on every platform, so give the user a way out, such as a
    /// button in the page or a ``Hotkey``:
    ///
    /// ```swift
    /// @Invocable func toggleFullScreen() {
    ///     if isFullScreen {
    ///         exitFullScreen()
    ///     }
    ///     else {
    ///         enterFullScreen()
    ///     }
    /// }
    /// ```
    ///
    /// On macOS, the window moves to a space of its own, as with its green button. On Windows, its menu bar is hidden
    /// until it leaves full screen, though the shortcuts still work. Linux compositors may ignore the request. While
    /// the window is in full screen, setting ``size`` or ``position`` has no effect.
    ///
    /// Has no effect if already in full screen, hidden, attached to a ``StatusItem``, or configured with
    /// ``WindowConfiguration/resizable(_:)`` set to `false`. The window must be attached.
    public func enterFullScreen() {
        guard let native = attachedNative(), native.isShown, statusItem == nil else {
            return
        }
        native.enterFullScreen()
    }

    /// Takes the window out of full screen, back to the state it was in before, normal or maximised.
    ///
    /// Unminimises a minimised window first. Updates ``isFullScreen`` to `false` and calls ``didExitFullScreen()``
    /// asynchronously. Linux compositors may ignore the request.
    ///
    /// Has no effect if not in full screen, hidden, or attached to a ``StatusItem``. The window must be attached.
    public func exitFullScreen() {
        guard let native = attachedNative(), native.isShown, statusItem == nil else {
            return
        }
        native.exitFullScreen()
    }

    /// Immediately closes the window without calling ``shouldClose()``.
    ///
    /// Destroys the native window and webview, calls ``didClose()``, and detaches the window from ``Desktop``. If this
    /// was the last non-tool window and ``Desktop/terminatesAfterLastWindowClosed`` is `true`, application termination
    /// is requested. Does nothing if not attached.
    public func close() {
        Desktop.shared.detach(self)
    }

    // MARK: File dialogs

    /// Presents a system file or directory chooser dialog and awaits the user's selection.
    ///
    /// ```swift
    /// @Invocable func chooseFolder() {
    ///     Task {
    ///         if let url = await present(.openDirectory.title("Choose the project's folder")) {
    ///             folder = url.path
    ///         }
    ///     }
    /// }
    /// ```
    ///
    /// The dialog is modal to this window while shown (presented as a sheet on macOS); if the window is hidden or
    /// minimised, the dialog opens standalone.
    ///
    /// Only one dialog (file, print, share, or modal) may be shown per window at a time; concurrent presentations log a
    /// warning and resolve as cancelled. Closing the window or cancelling the awaiting task dismisses the dialog as
    /// cancelled.
    ///
    /// The window must be attached (unattached calls log a programming error and resolve as cancelled). For dialogs
    /// without a parent window, use ``Desktop/present(_:)``.
    ///
    /// - Parameter dialog: The dialog to present, such as ``FileDialog/openFile``.
    /// - Returns: Selected URLs, or `nil` / an empty array if cancelled.
    public func present<Answer>(_ dialog: FileDialog<Answer>) async -> Answer {
        guard let native else {
            programmingError("\(type(of: self)) can't present a file dialog: the window is not attached")
            return dialog.answer([])
        }
        let urls = await dialogs.present(dialog.request, on: native, owner: "\(type(of: self))")
        return dialog.answer(urls)
    }

    // MARK: Printing

    /// Presents the system print dialog for this window, prints the document, and awaits the outcome.
    ///
    /// ```swift
    /// @Invocable func printInvoice() {
    ///     Task {
    ///         let pdf = try await invoices.download(invoice.id)
    ///         if await present(.print(.pdf(pdf))) == .failed {
    ///             problem = "The invoice could not be printed."
    ///         }
    ///     }
    /// }
    /// ```
    ///
    /// Prepares the document first (loading ``PrintDocument/page(_:)`` in a hidden webview or reading the PDF), then
    /// presents a window-modal print dialog (a sheet on macOS). Setting ``PrintDialog/showsDialog(_:)`` to `false`
    /// prints directly to the default printer without prompting.
    ///
    /// Only one dialog (file, print, share, or modal) may be shown per window at a time; concurrent calls log a warning
    /// and
    /// return ``PrintOutcome/cancelled``. Closing the window or cancelling the awaiting task aborts printing and
    /// returns
    /// ``PrintOutcome/cancelled``.
    ///
    /// The window must be attached and visible (minimised windows are restored first); otherwise a programming error is
    /// logged and ``PrintOutcome/cancelled`` is returned.
    ///
    /// - Parameter dialog: The print dialog to present, such as `.print(.pdf(data))`.
    /// - Returns: Whether printing succeeded, was cancelled, or failed.
    @discardableResult
    public func present(_ dialog: PrintDialog) async -> PrintOutcome {
        guard let native = shownNative(to: "print") else {
            return .cancelled
        }
        return await dialogs.present(dialog, on: native, owner: self)
    }

    // MARK: Sharing

    /// Presents the system's share sheet for this window and awaits the user's choice.
    ///
    /// ```swift
    /// @Invocable func shareAlbum(x: Double, y: Double, width: Double, height: Double) {
    ///     Task {
    ///         let button = Rect(x: x, y: y, width: width, height: height)
    ///         await present(.share(.link(album.address)).title(album.name).anchor(button))
    ///     }
    /// }
    /// ```
    ///
    /// The sheet isn't modal. It returns ``ShareOutcome/shared`` as soon as the user chooses a destination, without
    /// waiting for it to finish.
    ///
    /// Linux has no share sheet, nor does Windows before Windows 10, version 2004: presenting one there logs a warning
    /// and returns ``ShareOutcome/unavailable``. Check ``ShareSheet/isAvailable`` to leave the button out of the page.
    ///
    /// Only one dialog (file, print, share, or modal) may be shown per window at a time; concurrent calls log a warning
    /// and return ``ShareOutcome/cancelled``. Closing the window or cancelling the awaiting task dismisses the sheet
    /// and
    /// returns ``ShareOutcome/cancelled``; on Windows, and on macOS 12, the system keeps the sheet on the screen until
    /// the user dismisses it.
    ///
    /// The window must be attached and visible (minimised windows are restored first); otherwise a programming error is
    /// logged and ``ShareOutcome/cancelled`` is returned.
    ///
    /// - Parameter sheet: The share sheet to present, such as `.share(.file(url))`.
    /// - Returns: Whether the user chose a destination, or why not.
    @discardableResult
    public func present(_ sheet: ShareSheet) async -> ShareOutcome {
        guard let native = shownNative(to: "share") else {
            return .cancelled
        }
        if let refusal = sheet.refusal(windowName: "\(type(of: self))") {
            return refusal
        }
        return await dialogs.present(sheet, on: native, owner: self)
    }

    // MARK: Modal dialogs

    /// Presents a window-modal alert/input dialog and awaits completion of the user's chosen action.
    ///
    /// ```swift
    /// @Invocable func renameAlbum() {
    ///     Task {
    ///         await present(ModalDialog(
    ///             message: ModalDialogMessage("Rename the album", "The new name is shown in every device."),
    ///             inputs: [ModalDialogField("Name", initialValue: album.name)],
    ///             actions: [
    ///                 ModalDialogAction("Cancel").cancel(),
    ///                 ModalDialogAction("Rename") { values in album.name = values[0] },
    ///             ]
    ///         ))
    ///     }
    /// }
    /// ```
    ///
    /// The dialog blocks input to this window while visible (as a sheet on macOS). Once the user selects a button, the
    /// dialog closes, ``ModalDialog/beforeAnyAction`` executes, and then the selected action executes with the field
    /// values before this method returns.
    ///
    /// Only one dialog (file, print, share, or modal) may be shown per window at a time; concurrent presentations log a
    /// warning, and window closure or task cancellation dismisses the dialog. When dismissed, ignored, or invoked on an
    /// unattached/hidden window (which logs a programming error), any designated ``ModalDialogAction/cancel(_:)``
    /// handler still runs with the latest field values (or initial values if never presented).
    ///
    /// The window must be attached and visible (minimised windows are restored first).
    ///
    /// - Parameter dialog: The modal dialog to present, such as
    /// ``ModalDialog/acknowledgement(title:message:okButtonTitle:)``.
    public func present(_ dialog: ModalDialog) async {
        guard let native = shownNative(to: "present a modal dialog") else {
            await dialog.respond(to: .dismissed, cancelIndex: dialog.cancelIndex)
            return
        }
        await dialog.present(through: dialogs, on: native, owner: "\(type(of: self))")
    }

    // MARK: Page

    /// The web page displayed by this window.
    ///
    /// Subclasses override this property to return their frontend (a bundled cassette, local folder, dev server, HTML
    /// literal, or custom ``Page``). SwiftDuet reads it on attachment and whenever ``updatePage()`` is called, allowing
    /// dynamic page switching:
    ///
    /// ```swift
    /// override var page: any Page {
    ///     #if HotReloadable
    ///         ExternalPage(url: URL(string: "http://localhost:5173/index.html")!)
    ///     #else
    ///         CassettePage()
    ///     #endif
    /// }
    /// ```
    ///
    /// Built-in page types are ``LocalPage``, ``LiteralPage``, ``ExternalPage``, and ``WebSitePage``. Accessed on the
    /// main actor; keep getters fast and side-effect free.
    ///
    /// The default implementation logs a programming error and returns a diagnostic fallback page in release builds.
    open var page: any Page {
        programmingError("\(type(of: self)) doesn't override page, so it has no page to show")
        return Self.missingPage(of: "\(type(of: self))")
    }

    /// Generates an adaptive light/dark diagnostic page shown in release builds when `className` forgets to override
    /// ``page``.
    static func missingPage(of className: String) -> LiteralPage {
        let name = className
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return .init(html: """
        <!doctype html>
        <html lang="en">
        <meta charset="utf-8">
        <meta name="color-scheme" content="light dark">
        <title>No page</title>
        <body style="margin: 0; padding: 16px 20px; font: 13px/1.5 system-ui, sans-serif; max-width: 360px">
        <p style="margin: 0 0 8px; font-weight: 600">This window has no page to show.</p>
        <p style="margin: 0"><code>\(name)</code> doesn't override <code>page</code>. Override it to return the page \
        that the window shows, such as a <code>LocalPage</code> or a <code>CassettePage</code>.</p>
        </body>
        </html>
        """)
    }

    /// Re-evaluates ``page`` and loads the new page if it changed.
    ///
    /// Call after state affecting ``page`` changes. Skips reloading when equal to the currently loaded page, and
    /// automatically pushes window state once the new page runtime starts. Does nothing if detached; calling
    /// re-entrantly from inside ``page`` logs a programming error and is ignored.
    ///
    /// ```swift
    /// @Invocable func showHelp() {
    ///     isShowingHelp = true
    ///     updatePage()
    /// }
    /// ```
    public func updatePage() {
        guard !isReadingPage else {
            programmingError("\(type(of: self)).updatePage() was called while its page was being read")
            return
        }
        guard let native else {
            return
        }
        let page = readPage()
        guard AnyHashable(page) != loadedPage else {
            return
        }
        reloadsWhenShown = false
        load(page, in: native)
    }

    // MARK: Menus

    /// The window's own menu bar, or `nil` to have none.
    ///
    /// Override this property to give the window menus, built from its state. SwiftDuet reads it when the window is
    /// attached, and again each time ``updateMenuBar()`` is called, so call that method after the state that the menus
    /// show changes:
    ///
    /// ```swift
    /// override var menuBar: MenuBar? {
    ///     MenuBar {
    ///         Menu.application
    ///         Menu("&File") {
    ///             MenuItem("&Save", shortcut: "s") { self.save() }
    ///                 .enabled(document.isModified)
    ///             MenuItem.close
    ///         }
    ///         Menu.edit
    ///         Menu.window
    ///     }
    /// }
    ///
    /// @Invocable func rename(_ name: String) {
    ///     document.name = name
    ///     updateMenuBar()
    /// }
    /// ```
    ///
    /// Actions may capture `self` freely because SwiftDuet retains them only while the window remains attached.
    ///
    /// On macOS, a window's menu bar appears in the top screen menu bar while it is the main window (other windows use
    /// ``DesktopDelegate/menuBar``; panels such as ``WindowConfiguration/tool`` never become main, so their menu bar is
    /// not shown). On Windows and Linux, the menu bar is rendered inside the window below its title bar (enlarging the
    /// frame to preserve content height), and borderless windows hide it while keeping shortcuts active; the first
    /// attached window without a custom bar displays the application menu bar instead.
    ///
    /// Returns `nil` by default.
    open var menuBar: MenuBar? {
        nil
    }

    /// Re-reads ``menuBar`` and updates the menus incrementally.
    ///
    /// Does nothing if detached. Calling this re-entrantly from inside ``menuBar`` logs a programming error and is
    /// ignored.
    public func updateMenuBar() {
        guard !isReadingMenuBar else {
            programmingError("\(type(of: self)).updateMenuBar() was called while its menuBar was being read")
            return
        }
        guard let native else {
            return
        }
        native.setMenuBar(resolvedMenuBar())
        resolveHotkeys()
    }

    // MARK: Hotkeys

    /// The keyboard shortcuts that the window responds to by itself, without a menu item.
    ///
    /// Override this property to give the window hotkeys. SwiftDuet reads it when the window is attached, and again
    /// each
    /// time ``updateHotkeys()`` is called:
    ///
    /// ```swift
    /// override var hotkeys: [Hotkey] {
    ///     [
    ///         Hotkey("refill", description: "Refill the machine", shortcut: "r") { self.refill() },
    ///     ]
    /// }
    /// ```
    ///
    /// They work while the window has the focus, and take the keys before the page sees them. Holding the keys down
    /// repeats them, as it does a menu item's shortcut. A hotkey whose shortcut is also in ``Desktop/globalHotkeys``
    /// works from any application too, even while the window is hidden or minimised.
    ///
    /// Actions may capture `self` freely because SwiftDuet retains them only while the window remains attached.
    ///
    /// The menu bar has priority: a hotkey with the shortcut of an item of the menu bar that the window shows is a
    /// programming error, and is left out. See ``Hotkey`` for the other rules.
    ///
    /// Returns an empty array by default.
    open var hotkeys: [Hotkey] {
        []
    }

    /// Re-reads ``hotkeys``, after the state that they depend on changes.
    ///
    /// Does nothing if detached. Calling this re-entrantly from inside ``hotkeys`` logs a programming error and is
    /// ignored.
    public func updateHotkeys() {
        guard !isReadingHotkeys else {
            programmingError("\(type(of: self)).updateHotkeys() was called while its hotkeys were being read")
            return
        }
        guard native != nil else {
            return
        }
        isReadingHotkeys = true
        readHotkeys = hotkeys
        isReadingHotkeys = false
        resolveHotkeys()
    }

    // MARK: Shape

    /// Returns the window mask shape for the given content size.
    ///
    /// Override on a borderless window to clip it to a non-rectangular shape such as rounded corners: everything
    /// outside is hidden and clicks pass through to underlying windows, without needing page transparency or private
    /// macOS APIs.
    ///
    /// ```swift
    /// final class Widget: Window {
    ///     init() {
    ///         super.init(size: Size(width: 320, height: 200), configuration: .normal.frameless(true))
    ///     }
    ///
    ///     override func shape(for size: Size) -> WindowShape {
    ///         .roundedRectangle(cornerRadius: 16, style: .continuous)
    ///     }
    /// }
    /// ```
    ///
    /// Called upon attachment, on every resize (including live resize), and after ``invalidateShape()``. Runs
    /// frequently on the main actor, so keep implementations fast and pure. Returning an unchanged shape is a no-op.
    ///
    /// On resizable windows, a narrow resize margin (4 points along edges, 8 points at corners) stays interactive
    /// outside the shape for AppKit resize handles without forwarding clicks to the web page.
    ///
    /// Full-screen windows revert to `.rectangle` without calling this method. Returning a non-rectangular shape from
    /// framed windows or ``StatusItem`` windows, or returning an invalid shape (such as negative corner radius), logs a
    /// programming error and keeps the previous/rectangular shape. Currently supported on macOS only; Windows and Linux
    /// keep rectangular windows.
    ///
    /// Returns ``WindowShape/rectangle`` by default.
    ///
    /// - Parameter size: Current content area size in points.
    /// - Returns: Window shape to apply at `size`.
    open func shape(for size: Size) -> WindowShape {
        .rectangle
    }

    /// Re-queries ``shape(for:)`` when non-size state affecting the window shape changes.
    ///
    /// ```swift
    /// @Invocable func setRounded(_ isRounded: Bool) {
    ///     self.isRounded = isRounded
    ///     invalidateShape()
    /// }
    /// ```
    ///
    /// Does nothing when detached. Calling re-entrantly from inside ``shape(for:)`` logs a programming error and is
    /// ignored.
    public func invalidateShape() {
        guard !isReadingShape else {
            programmingError("\(type(of: self)).invalidateShape() was called while its shape was being read")
            return
        }
        native?.updateShape()
    }

    // MARK: Extension points

    /// Called after the native window and webview are created and the initial page begins loading (while still hidden).
    ///
    /// Default implementation does nothing.
    open func didAttach() {
    }

    /// Called when the page finishes loading.
    ///
    /// Default implementation calls ``show()`` (except for ``StatusItem`` windows, which open on icon click), revealing
    /// the window only once content is ready. Override to delay showing or keep the window hidden. Also invoked on
    /// subsequent page reloads. A ``StatusItem`` window that a click attached, because the item doesn't keep it loaded,
    /// is already shown when this method is called.
    open func didLoad() {
        if statusItem == nil {
            show()
        }
    }

    /// Called when the window's content area size changes. Default implementation does nothing.
    ///
    /// - Parameter size: New content area dimensions excluding the title bar.
    open func didResize(to size: Size) {
    }

    /// Called when the window moves. Default implementation does nothing.
    ///
    /// - Parameter position: New top-left corner position relative to the main screen's top-left corner.
    open func didMove(to position: Point) {
    }

    /// Called after the window is minimised (``isMinimized`` is already `true`). Default implementation does nothing.
    open func didMinimize() {
    }

    /// Called after the window enters maximised state (``isMaximized`` is already `true`).
    ///
    /// On macOS, a window counts as maximised when full screen or covering over 90% of its screen's visible frame
    /// (evaluated at resize end and screen changes, and fired only on transitions). Default implementation does
    /// nothing.
    ///
    /// A full-screen window counts as maximised on every platform, so this is also called when a window that wasn't
    /// maximised enters full screen, before ``didEnterFullScreen()``.
    open func didMaximize() {
    }

    /// Called when the window returns from minimised or maximised state to normal (``isMinimized`` and ``isMaximized``
    /// are both `false`). Default implementation does nothing.
    open func didRestore() {
    }

    /// Called after the window enters full screen (``isFullScreen`` is already `true`), by ``enterFullScreen()`` or by
    /// the user. Default implementation does nothing.
    ///
    /// ``didMaximize()`` is called first if the window wasn't maximised.
    open func didEnterFullScreen() {
    }

    /// Called after the window leaves full screen (``isFullScreen`` is already `false`), by ``exitFullScreen()``,
    /// ``restore()`` or the user. Default implementation does nothing.
    ///
    /// ``didRestore()`` is called first if the window returns to its normal state rather than to maximised.
    open func didExitFullScreen() {
    }

    /// Called when the window gains keyboard focus. Default implementation does nothing.
    open func didGainFocus() {
    }

    /// Called when the window loses keyboard focus. Default implementation does nothing.
    open func didLoseFocus() {
    }

    /// Called when the pointer enters the window's content area (even if the window or application is inactive, though
    /// not while a mouse button is held or until the cursor moves if a window appeared under it). Default
    /// implementation does nothing.
    open func mouseDidEnter() {
    }

    /// Called when the pointer leaves the content area (paired with ``mouseDidEnter()``, including when hidden,
    /// minimised, or covered, though not when closed—see ``didClose()``). Default implementation does nothing.
    open func mouseDidLeave() {
    }

    /// Tells the window that the address of its page has changed.
    ///
    /// This method is called when the page goes to another one, when a server redirects it, and when the page changes
    /// its own address, with `history.pushState` or a link to one of its sections. ``currentLocation`` is already the
    /// new address. A navigation that the window's ``WebSitePage`` intercepts at its callback never changes the
    /// address: see
    /// ``didReachCallback(_:)``. The default implementation does nothing.
    ///
    /// - Parameter url: The new address of the page.
    open func didChangeLocation(to url: URL) {
    }

    /// Tells the window that the system's appearance changed, from light to dark or back.
    ///
    /// Called on each attached window, in the order of ``Desktop/windows``, after the delegate's
    /// ``DesktopDelegate/didChangeAppearance(to:)``, when the user changes the appearance while the application runs.
    /// ``Desktop/appearance`` is already the new one. The page doesn't need it: CSS's `prefers-color-scheme` follows
    /// the system on its own. Use it for what the page doesn't draw, such as the image of a native overlay:
    ///
    /// ```swift
    /// override func didChangeAppearance(to appearance: Appearance) {
    ///     logo.image = appearance == .dark ? darkLogo : lightLogo
    /// }
    /// ```
    ///
    /// The default implementation does nothing.
    ///
    /// - Parameter appearance: The new appearance.
    open func didChangeAppearance(to appearance: Appearance) {
    }

    /// Tells the window that its ``WebSitePage`` went to the page's callback.
    ///
    /// The navigation was cancelled before anything was loaded, so the URL, with the token or the code that the site
    /// gives in it, never left the application, and the page stays where it was. Read what the site gives from the URL,
    /// then close the window, or show another page:
    ///
    /// ```swift
    /// override func didReachCallback(_ url: URL) {
    ///     let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    ///     token = items.first { $0.name == "code" }?.value
    ///     close()
    /// }
    /// ```
    ///
    /// The default implementation does nothing.
    ///
    /// - Parameter url: The URL that reached the callback, with its query and fragment.
    open func didReachCallback(_ url: URL) {
    }

    /// Tells the window that the user dropped files on one of the page's drop zones.
    ///
    /// Only windows configured with ``WindowConfiguration/acceptsFileDrops(_:)`` receive dropped files. Mark drop zones
    /// in HTML with `data-be-drop`, whose value names the zone; while files hover over the window, the zone under the
    /// pointer receives the `data-be-drop-active` attribute so CSS can highlight it. Files dropped outside a drop zone
    /// are ignored.
    ///
    /// File URLs never reach the page. Keep them in Swift and publish only the state the page should display:
    ///
    /// ```html
    /// <section data-be-drop="attachments">Drop the attachments here</section>
    /// ```
    ///
    /// ```swift
    /// @Tell var attachments: [String] = []
    /// private var files: [URL] = []
    ///
    /// override func didDropFiles(_ urls: [URL], on zone: String) {
    ///     guard zone == "attachments" else { return }
    ///     files += urls
    ///     attachments = files.map(\.lastPathComponent)
    /// }
    /// ```
    ///
    /// The URLs are file URLs (files or directories) in the order provided by the system. Sandboxed macOS applications
    /// may read them. The default implementation does nothing.
    ///
    /// - Parameters:
    ///   - urls: The dropped files and directories; never empty.
    ///   - zone: The value of the `data-be-drop` attribute on the zone that received the drop.
    open func didDropFiles(_ urls: [URL], on zone: String) {
    }

    /// Tells the window that the user dropped a non-file image (such as one dragged from a web page) on one of the
    /// page's drop zones.
    ///
    /// Only windows configured with ``WindowConfiguration/acceptsFileDrops(_:)`` receive dropped images, using the same
    /// `data-be-drop` zones as ``didDropFiles(_:on:)``. An image that is already a file on disk (such as one dragged
    /// from the file manager) is delivered to ``didDropFiles(_:on:)`` instead.
    ///
    /// The bytes are delivered exactly as supplied by the source application, without format conversion, along with
    /// their MIME type:
    ///
    /// ```swift
    /// override func didDropImage(_ data: Data, type: String, on zone: String) {
    ///     guard zone == "photos" else { return }
    ///     let name = UUID().uuidString + "." + (type.split(separator: "/").last ?? "image")
    ///     try? data.write(to: library.appending(path: name))
    /// }
    /// ```
    ///
    /// Platform behaviour:
    /// - **macOS:** selects the drag's first image type (such as WebP or TIFF from Safari).
    /// - **Windows:** reads the bytes from the pathless `File` object in the page.
    /// - **Linux:** selects the first `image/` format offered by the drag, or infers the format of Chromium's
    ///   `application/octet-stream` from its leading bytes (PNG, JPEG, GIF, WebP or BMP); unrecognised data is ignored.
    ///
    /// The default implementation does nothing.
    ///
    /// - Parameters:
    ///   - data: The raw image bytes; never empty.
    ///   - type: The image's MIME type, such as `image/png` or `image/webp`.
    ///   - zone: The value of the `data-be-drop` attribute on the zone that received the drop.
    open func didDropImage(_ data: Data, type: String, on zone: String) {
    }

    /// Asks the window whether it should close.
    ///
    /// SwiftDuet calls this method when the user clicks the close button or presses ⌘W, and before the application
    /// terminates. It isn't called by ``close()``. The method is asynchronous so the answer can depend on the page, for
    /// example to ask whether there are unsaved changes. It's never asked twice at once: a request to close the window
    /// while it's being asked is ignored, and the application doesn't terminate if it's asked to while the window is
    /// being asked for a request to close it.
    ///
    /// - Returns: `true` to let the window close; `false` to cancel closing, or termination. The default implementation
    /// returns `true`.
    open func shouldClose() async -> Bool {
        true
    }

    /// Tells the window that it was closed.
    ///
    /// When this method is called, the native window and the webview no longer exist. The window can be attached again.
    /// The default implementation does nothing.
    open func didClose() {
    }

    // MARK: Generated code

    /// Registers Swift state and methods exposed to JavaScript.
    ///
    /// Implemented automatically by ``Exposed(_:)``; do not call or override manually.
    ///
    /// - Parameter registry: Registry table populated bottom-up (each override invokes `super` first).
    open class func __swiftDuetRegister(_ registry: inout __SwiftDuetRegistry) {
    }

    /// Sends an updated ``Tell(_:emit:)`` property value to the web page.
    ///
    /// Invoked by code generated by ``Tell(_:emit:)``; do not call directly.
    ///
    /// - Parameters:
    ///   - name: JavaScript property name.
    ///   - property: Swift property name used in error messages.
    ///   - value: New property value.
    public final func __swiftDuetTell(_ name: String, property: String, _ value: some Encodable) {
        bridge?.tell(name: name, property: property, value: value)
    }

    /// Invokes a JavaScript question handler registered on the page and awaits its response.
    ///
    /// Called by code generated by ``Ask(_:arguments:timeout:)``; do not call directly.
    ///
    /// If the page runtime has not started yet, waits up to `timeout` for it. Calling on an unattached window or one
    /// whose page cannot host a bridge logs a programming error.
    ///
    /// - Parameters:
    ///   - name: Registered page handler name.
    ///   - arguments: Arguments payload encoded as a JSON object.
    ///   - type: Expected decoded return type (inferred when possible).
    ///   - timeout: Maximum wait duration in seconds, or `nil` for no timeout.
    /// - Returns: Decoded response value.
    /// - Throws: ``AskError`` if the query fails, times out, or produces an invalid response.
    public final func __swiftDuetAsk<Answer: Decodable>(
        _ name: String,
        _ arguments: some Encodable,
        as type: Answer.Type = Answer.self,
        timeout: TimeInterval?
    ) async throws(AskError) -> Answer {
        guard let bridge else {
            let reason = if !isAttached {
                "the window is not attached"
            }
            else if loadedPage?.base is WebSitePage {
                "its page is a web site's, which doesn't talk to the backend"
            }
            else {
                "its page could not be loaded"
            }
            let problem = "\(Swift.type(of: self)) can't ask the question '\(name)': \(reason)"
            programmingError(problem)
            throw .protocolError(problem)
        }
        return try await bridge.ask(name, arguments: arguments, as: type, timeout: timeout)
    }

    /// Invokes a JavaScript question handler registered on the page and awaits its response with a `Duration` timeout.
    ///
    /// Called by code generated by ``Ask(_:arguments:timeout:)-(_,_,Duration)``; do not call directly. Delegates to
    /// ``__swiftDuetAsk(_:_:as:timeout:)-(_,_,_,TimeInterval?)``.
    ///
    /// - Parameters:
    ///   - name: Registered page handler name.
    ///   - arguments: Arguments payload encoded as a JSON object.
    ///   - type: Expected decoded return type (inferred when possible).
    ///   - timeout: Maximum wait duration.
    /// - Returns: Decoded response value.
    /// - Throws: ``AskError`` if the query fails, times out, or produces an invalid response.
    @available(macOS 13, *)
    public final func __swiftDuetAsk<Answer: Decodable>(
        _ name: String,
        _ arguments: some Encodable,
        as type: Answer.Type = Answer.self,
        timeout: Duration
    ) async throws(AskError) -> Answer {
        let (seconds, attoseconds) = timeout.components
        return try await __swiftDuetAsk(
            name,
            arguments,
            as: type,
            timeout: TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
        )
    }

    // MARK: Internal

    /// Native window of another attached window in the same web process group to share processes with, or `nil` if
    /// none.
    private var webProcessPeer: NativeWindow? {
        guard let group = webProcessGroup else {
            return nil
        }
        return Desktop.shared.windows.first { $0 !== self && $0.webProcessGroup === group && $0.isAttached }?.native
    }

    /// Returns the native window for a method that needs the window to be attached, or `nil`, after a programming
    /// error, if it isn't.
    ///
    /// - Parameter method: The calling method, as the message names it, such as `requestAttention(_:)`.
    func attachedNative(for method: String = #function) -> NativeWindow? {
        if native == nil {
            programmingError("\(type(of: self)).\(method) was called on a window that is not attached")
        }
        return native
    }

    /// Returns the native window for a dialog that needs the window to be shown, or `nil`, after a programming error,
    /// if it isn't.
    ///
    /// - Parameter action: What the window can't do while it isn't shown, as the message says it, such as `print`.
    private func shownNative(to action: String) -> NativeWindow? {
        guard let native, native.isShown else {
            let reason = isAttached ? "the window is hidden" : "the window is not attached"
            programmingError("\(type(of: self)) can't \(action): \(reason)")
            return nil
        }
        return native
    }

    /// Creates the native window and webview, applies ``webViewOpacity``, starts loading the page, and calls
    /// ``didAttach()``.
    func attachNative() {
        let native = NativeWindow(
            owner: self,
            size: storedSize,
            configuration: configuration,
            menuBar: resolvedMenuBar(),
            sharingWebProcessWith: webProcessPeer
        ) { native in
            initialOrigin(of: native)
        }
        self.native = native
        updateHotkeys()
        native.setWebViewOpacity(webViewOpacity)
        native.updateShape()
        load(readPage(), in: native)
        didAttach()
    }

    /// Computes the initial top-left placement upon attachment, converting `.cascade` into an explicit coordinate (or
    /// `.center` for the first window) so subsequent auto-fitting stays anchored.
    private func initialOrigin(of native: NativeWindow) -> Point {
        if case let .beside(other, _, _) = placement.kind, other.window == nil {
            // The window to be beside was released, so it's closed: the window goes where it goes without a position.
            placement = .cascade
        }
        if case .cascade = placement.kind {
            // A status item's window is in a popover, or beside its icon, so it isn't one to cascade from.
            let previous = Desktop.shared.windows.last { $0 !== self && $0.isAttached && $0.statusItem == nil }?.native
            let origin = placement.origin(
                of: native.frame.size,
                in: previous?.screenArea ?? native.screenArea,
                reference: previous?.frame
            )
            placement = previous == nil ? .center : .point(origin)
            return origin
        }
        if let origin = origin(at: placement, of: native) {
            return origin
        }
        if case let .beside(other, _, _) = placement.kind, let other = other.window {
            programmingError(
                "\(type(of: self)) was placed beside \(type(of: other)), which is not attached; it is centred instead"
            )
        }
        placement = .center
        return WindowPosition.center.origin(of: native.frame.size, in: native.screenArea, reference: nil)
    }

    /// Computes the top-left origin for `native` at `position`, or `nil` when placed relative to an unattached sibling
    /// window (falling back to `.center` for `.cascade`).
    private func origin(at position: WindowPosition, of native: NativeWindow) -> Point? {
        switch position.kind {
        case let .beside(other, _, _):
            guard let reference = other.window?.native else {
                return nil
            }
            return position.origin(of: native.frame.size, in: reference.screenArea, reference: reference.frame)
        case .cascade:
            return WindowPosition.center.origin(of: native.frame.size, in: native.screenArea, reference: nil)
        case .screen, .point:
            return position.origin(of: native.frame.size, in: native.screenArea, reference: nil)
        }
    }

    /// Cancels active dialogs, saves current size and position, and tears down the native window and bridge.
    func detachNative() {
        guard let native else {
            return
        }
        dialogs.cancel()
        storedSize = native.contentSize
        let position: Point? = native.position
        if let position {
            placement = .point(position)
        }
        native.tearDown()
        self.native = nil
        isAskingToClose = false
        webProcessGroup = nil
        bridge = nil
        loadedPage = nil
        location = nil
        reloadsWhenShown = false
        isLoadingPage = false
        contentProcessRestarts = ContentProcessRestarts()
        displayState = .normal
        isFullScreen = false
        reportedShapeProblem = nil
        menuIdentities.reset()
        menuShortcuts = nil
        readHotkeys = []
        resolvedHotkeys = ResolvedHotkeys()
        hotkeyIdentities.reset()
        focusOrder = 0
    }

    /// Resolves again the hotkeys last read, when they or the menu bar that the window shows change, and gives them to
    /// the native window.
    func resolveHotkeys() {
        guard let native else {
            return
        }
        let applicationMenuBar = Desktop.shared.platform.applicationMenuBar(in: self)
        resolvedHotkeys = ResolvedHotkeys(
            readHotkeys,
            identities: hotkeyIdentities,
            owner: "\(type(of: self))",
            menuShortcuts: menuShortcuts ?? applicationMenuBar?.shortcuts ?? []
        )
        native.setHotkeys(resolvedHotkeys)
    }

    /// Records that the window gained the focus, so that global hotkeys know which window had it last, and calls
    /// ``didGainFocus()``.
    func focusGained() {
        Self.lastFocusOrder += 1
        focusOrder = Self.lastFocusOrder
        didGainFocus()
    }

    /// Records an OS-reported display state transition and invokes the corresponding lifecycle hook.
    func displayStateDidChange(to state: WindowDisplayState) {
        guard native != nil else {
            return
        }
        displayState = state
        switch state {
        case .minimized: didMinimize()
        case .maximized: didMaximize()
        case .normal: didRestore()
        }
    }

    /// Records an OS-reported entry into or exit from full screen and invokes the corresponding lifecycle hook.
    func fullScreenDidChange(to isFullScreen: Bool) {
        guard native != nil, isFullScreen != self.isFullScreen else {
            return
        }
        self.isFullScreen = isFullScreen
        if isFullScreen {
            didEnterFullScreen()
        }
        else {
            didExitFullScreen()
        }
    }

    /// Updates ``currentLocation`` and invokes ``didChangeLocation(to:)`` when the navigated URL changes.
    ///
    /// Intercepted ``WebSitePage`` callback URLs are suppressed so optimistic WebKit provisional URLs never leak here.
    func locationDidChange(to url: URL?) {
        guard native != nil, url != location else {
            return
        }
        if let url, let callback = (loadedPage?.base as? WebSitePage)?.callback,
           NavigationPolicy.reaches(url, callback: callback) {
            return
        }
        location = url
        if let url {
            didChangeLocation(to: url)
        }
    }

    /// Notifies the window that an intercepted ``WebSitePage`` callback URL was reached.
    func callbackReached(_ url: URL) {
        guard native != nil else {
            return
        }
        didReachCallback(url)
    }

    /// Handles termination of the web content process (for instance due to a crash or memory pressure).
    ///
    /// The page loads again at once if the window is shown or its page hadn't finished loading, and when it's next
    /// shown otherwise, so that a hidden window doesn't appear by itself when ``didLoad()`` shows it. A page that makes
    /// its process end over and over isn't loaded again after ``ContentProcessRestarts/limit`` times within
    /// ``ContentProcessRestarts/period``: the window stays blank, with an error in the log, and its bridge is closed,
    /// so that its questions end.
    func contentProcessDidEnd() {
        bridge?.navigationStarted()
        guard let native else {
            return
        }
        if native.isShown || isLoadingPage {
            reloadAfterContentProcessEnded()
        }
        else {
            reloadsWhenShown = true
        }
    }

    /// Reloads the page after content-process termination unless restart rate limits have been exceeded.
    private func reloadAfterContentProcessEnded() {
        reloadsWhenShown = false
        guard let native else {
            return
        }
        guard contentProcessRestarts.allowsRestart(at: ProcessInfo.processInfo.systemUptime) else {
            SDLogger.swiftDuet.error(
                "\(type(of: self)): the page isn't loaded again, because the process that showed it ended more than "
                    + "\(ContentProcessRestarts.limit) times in \(Int(ContentProcessRestarts.period)) seconds"
            )
            // No page will say hello to it: the questions waiting, and those asked until a page loads, are cancelled.
            bridge = nil
            return
        }
        load(readPage(), in: native)
    }

    /// Has `native` load `page`, noting that it's the page shown and that it's loading.
    private func load(_ page: any Page, in native: NativeWindow) {
        loadedPage = AnyHashable(page)
        isLoadingPage = true
        pageLoads += 1
        native.load(page)
    }

    /// Evaluates ``page`` under the re-entrancy guard.
    private func readPage() -> any Page {
        isReadingPage = true
        defer { isReadingPage = false }
        return page
    }

    /// Calls ``shape(for:)``, noting meanwhile that it's being called. A shape that can't be drawn is a programming
    /// error, reported once while the window keeps returning shapes with the same problem, and becomes a rectangle.
    func readShape(for size: Size) -> WindowShape {
        isReadingShape = true
        let shape = shape(for: size)
        isReadingShape = false
        guard let problem = shape.problem else {
            reportedShapeProblem = nil
            return shape
        }
        if problem != reportedShapeProblem {
            reportedShapeProblem = problem
            programmingError("\(type(of: self)).shape(for:) returned \(problem), so the window stays rectangular")
        }
        return .rectangle
    }

    /// Evaluates ``menuBar`` under the re-entrancy guard and resolves item IDs for this window.
    private func resolvedMenuBar() -> ResolvedMenuBar? {
        isReadingMenuBar = true
        let bar = menuBar
        isReadingMenuBar = false
        let resolved = bar.map { ResolvedMenuBar($0, identities: menuIdentities, owner: "\(type(of: self))") }
        menuShortcuts = resolved?.shortcuts
        return resolved
    }

    /// The page finished loading: sizes the window to fit it the first time, if needed, then calls ``didLoad()``.
    ///
    /// The window is fitted only once a measurement arrives: one that arrives after the window was closed, or another
    /// page loaded, is dropped, and the next load measures again; a size set meanwhile wins over the page's.
    func pageDidLoad() {
        isLoadingPage = false
        guard fitsPageOnFirstLoad, let native else {
            pageIsReady()
            return
        }
        let load = pageLoads
        let smallest = clamped(Self.smallestFittedSize)
        native.measurePage(minimum: smallest, maximum: configuration.platformMaximumSize) { [weak self] measured in
            guard let self, self.native === native, pageLoads == load else {
                return
            }
            if fitsPageOnFirstLoad, let measured {
                size = measured
                if placesAfterFitting, placement.point == nil, let origin = origin(at: placement, of: native) {
                    native.setPosition(origin)
                }
            }
            fitsPageOnFirstLoad = false
            pageIsReady()
        }
    }

    /// Shows the window if a click on its status item is waiting for the page, then calls ``didLoad()``, so that the
    /// window opens even if ``didLoad()`` is overridden without calling the superclass's.
    private func pageIsReady() {
        statusItem?.windowDidLoad(self)
        didLoad()
    }

    /// The user asked to close the window (close button, ⌘W).
    ///
    /// The answer of ``shouldClose()`` counts only if the window is still in the same attachment: one that was closed
    /// and attached again meanwhile is another, which the user hasn't asked to close.
    func requestClose() {
        guard !isAskingToClose, let native else {
            return
        }
        isAskingToClose = true
        Task {
            let answer = await shouldClose()
            guard self.native === native else {
                return
            }
            isAskingToClose = false
            if answer {
                close()
            }
        }
    }

    /// Asks ``shouldClose()`` for the application's termination.
    ///
    /// - Returns: The answer; `false` if the window is already being asked, by a request to close it, so that
    /// termination doesn't wait for that answer nor ask twice; `true` if the window isn't attached, or was closed
    /// meanwhile; and `false` if it was attached again meanwhile, since that attachment wasn't asked.
    func shouldCloseForTermination() async -> Bool {
        guard let native else {
            return true
        }
        guard !isAskingToClose else {
            return false
        }
        isAskingToClose = true
        let answer = await shouldClose()
        guard self.native === native else {
            return self.native == nil
        }
        isAskingToClose = false
        return answer
    }

    /// The page pressed one of its drag regions, the elements marked with `data-be-drag`, with the given number of
    /// clicks.
    func dragRegionPressed(clicks: Int) {
        native?.dragRegionPressed(clicks: clicks)
    }

    /// A drag that carries files, which the port took before the web engine, moved over the page to `point`, in the
    /// page's CSS pixels, or left it when `point` is `nil`; the page highlights the drop zone under it.
    ///
    /// - Returns: Whether the page can take the files: `false` while it hasn't said `hello`, or if the window doesn't
    ///   accept file drops.
    @discardableResult
    func fileDragMoved(to point: Point?) -> Bool {
        guard configuration.platformAcceptsFileDrops, let bridge else {
            return false
        }
        return bridge.fileDragMoved(to: point)
    }

    /// The user dropped files or an image on the page at `point`, in the page's CSS pixels, in a drag that the port
    /// took before the web engine; the page says which drop zone is there, and ``didDropFiles(_:on:)`` or
    /// ``didDropImage(_:type:on:)`` receives them.
    ///
    /// - Returns: Whether the page can take them: `false` while it hasn't said `hello`, if the window doesn't accept
    ///   file drops, or if there's nothing to give.
    @discardableResult
    func dropped(_ dropped: Dropped, at point: Point) -> Bool {
        guard configuration.platformAcceptsFileDrops, let bridge else {
            return false
        }
        return bridge.dropped(dropped, at: point)
    }

    /// Presents a file/directory picker for an `<input type="file">` element and returns the selected URLs.
    ///
    /// - Returns: Selected URLs, or an empty array if cancelled, blocked by another dialog, or the window closed.
    func chooseFilesForPage(allowsMultiple: Bool, allowsDirectories: Bool) async -> [URL] {
        guard let native else {
            return []
        }
        let request = switch (allowsDirectories, allowsMultiple) {
        case (false, false): FileDialog.openFile.request
        case (false, true): FileDialog.openFiles.request
        case (true, false): FileDialog.openDirectory.request
        case (true, true): FileDialog.openDirectories.request
        }
        return await dialogs.present(request, on: native, owner: "\(type(of: self))")
    }

    /// Clamps `size` to this window's platform minimum and maximum bounds.
    private func clamped(_ size: Size) -> Size {
        Self.clamp(size, minimum: configuration.platformMinimumSize, maximum: configuration.platformMaximumSize)
    }

    /// Clamps `size` between `minimum` and `maximum` (`minimum` wins if bounds conflict).
    static func clamp(_ size: Size, minimum: Size?, maximum: Size?) -> Size {
        var width = size.width
        var height = size.height
        if let maximum {
            width = min(width, maximum.width)
            height = min(height, maximum.height)
        }
        if let minimum {
            width = max(width, minimum.width)
            height = max(height, minimum.height)
        }
        return Size(width: width, height: height)
    }
}

// MARK: - Window? + Log messages

@MainActor
extension Window? {
    /// The window's class name for log messages, or `Window` if the window no longer exists.
    var logName: String {
        map { String(describing: type(of: $0)) } ?? "Window"
    }
}
