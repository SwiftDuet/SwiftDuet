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
/// print a document, ``present(_:)-(PrintDialog)``. To give the window menus of its own, override ``menuBar``.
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
                // A platform that doesn't say where a window is doesn't let applications choose either.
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

    /// The kind of window, described for each platform: its frame and buttons, the limits of its size, and the window
    /// that owns it.
    ///
    /// The configuration is given to the initializer and doesn't change afterwards. See ``WindowConfiguration``.
    public let configuration: WindowConfiguration

    /// The `Content-Security-Policy` header of the HTML that SwiftDuet serves for this window.
    ///
    /// By default, only scripts served by the application run: inline scripts, `eval`, and scripts from other servers
    /// are blocked. Set another policy to change that, or `nil` to send no header. A
    /// `<meta http-equiv="Content-Security-Policy">` element in the page can only add restrictions to this policy.
    ///
    /// The header applies to the HTML of every page that SwiftDuet serves. An ``ExternalPage`` gets whatever policy its
    /// server sends. A change takes effect the next time the page loads.
    public var contentSecurityPolicy: String? = Window.defaultContentSecurityPolicy

    /// The opacity of the webview that shows the page, from 0, invisible, to 1, opaque.
    ///
    /// The whole webview is drawn with this opacity, the page and the background that the webview draws under it, over
    /// what is behind it: the window's background, or, in a window whose configuration makes it
    /// ``WindowConfiguration/transparent(_:)``, what is behind the window. The title bar isn't affected. To fade only
    /// part of the page, use CSS's `opacity` in the page instead.
    ///
    /// ```swift
    /// @Invocable func dim(_ isDimmed: Bool) {
    ///     webViewOpacity = isDimmed ? 0.5 : 1
    /// }
    /// ```
    ///
    /// A value outside 0...1 is clamped to it. Setting a value that isn't a number is a programming error, and leaves
    /// the opacity as it was. The opacity is kept while the window is detached, and applied when it's attached again.
    /// The default is 1.
    ///
    /// On Windows, the webview stays opaque, whatever this property says: WebView2, which shows the page in a window of
    /// its own inside the content area, can't be drawn translucent there.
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

    /// The address of the page that the window shows, or `nil` if it shows none.
    ///
    /// The location follows the page: it changes when the page goes to another one, when a server redirects it, and
    /// when the page changes its own address, with `history.pushState` or a link to one of its sections. Each change
    /// calls ``didChangeLocation(to:)``. The pages that SwiftDuet serves are at its own origin, such as
    /// `be://be.localhost/index.html` on macOS and `https://be.localhost/index.html` on Windows; an ``ExternalPage``
    /// and a ``WebSitePage`` are at their own.
    ///
    /// During a navigation, the location may already be the address of the page that is loading, and goes back if the
    /// navigation fails. It's never a URL that reaches the callback of a ``WebSitePage``. The location is `nil` before
    /// the window is attached, after it closes, and until the webview shows its first page.
    public var currentLocation: URL? {
        location
    }

    /// A Boolean value that indicates whether the window is attached to ``Desktop``.
    ///
    /// An attached window has a native window and a webview, even if it isn't visible.
    public var isAttached: Bool {
        native != nil
    }

    /// A Boolean value that indicates whether the window is attached and shown.
    ///
    /// A minimised window is still considered visible.
    public var isVisible: Bool {
        native?.isShown ?? false
    }

    /// A Boolean value that indicates whether the window is minimised.
    ///
    /// The property changes when the window is told, just before ``didMinimize()``, ``didMaximize()`` or
    /// ``didRestore()`` is called. So it doesn't change as soon as ``minimize()`` returns: the system minimises the
    /// window a moment later, after its animation. A window that isn't attached isn't minimised.
    public var isMinimized: Bool {
        displayState == .minimized
    }

    /// A Boolean value that indicates whether the window is maximised.
    ///
    /// A minimised window isn't maximised, even if it comes back maximised. On macOS, a window counts as maximised when
    /// it's in full screen, or when its area is greater than 90% of the available area of its screen; see
    /// ``didMaximize()``. As ``isMinimized``, the property changes when the window is told, just before
    /// ``didMaximize()`` or ``didRestore()`` is called, a moment after ``maximize()`` returns. A window that isn't
    /// attached isn't maximised.
    public var isMaximized: Bool {
        displayState == .maximized
    }

    /// The size to use while the window is detached.
    private var storedSize: Size
    /// Where the window goes when it's attached. After it's attached, the point where it was, or the centre.
    private var placement: WindowPosition
    /// Whether the window is sized to fit its page when the page first loads, because no size was given.
    private var fitsPageOnFirstLoad: Bool
    /// Whether the window is placed again after it's sized to fit its page, because no point was given.
    private var placesAfterFitting: Bool
    /// Whether ``shouldClose()`` is being asked, for a close request or the application's termination, so that it isn't
    /// asked twice at once.
    private var isAskingToClose = false
    /// Whether ``menuBar`` is being read, so that updating it meanwhile is caught.
    private var isReadingMenuBar = false
    /// Whether ``page`` is being read, so that updating it meanwhile is caught.
    private var isReadingPage = false
    /// Whether ``shape(for:)`` is being called, so that invalidating the shape meanwhile is caught.
    private var isReadingShape = false
    /// Why the last shape that ``shape(for:)`` returned couldn't be drawn, so that it's reported once, not at every
    /// resize. The problem is kept rather than the shape, since a shape with a NaN is never equal to itself.
    private var reportedShapeProblem: String?
    /// The address of the page shown, while the window is attached.
    private var location: URL?
    /// The page loaded in the webview, while the window is attached, so that ``updatePage()`` loads only a new one.
    private var loadedPage: AnyHashable?
    /// Whether the page is loaded again when the window is shown, because the web engine's process that showed it ended
    /// while the window was hidden.
    private var reloadsWhenShown = false
    /// Whether the page was asked to load and hasn't finished, so that a process that ends meanwhile makes it load
    /// again at once, even in a hidden window: its ``didLoad()`` was coming anyway.
    private var isLoadingPage = false
    /// How many times the window asked its native window to load a page, so that a measurement of a page that another
    /// replaced is dropped.
    private var pageLoads = 0
    /// When the page was loaded again after its process ended, while the window is attached.
    private var contentProcessRestarts = ContentProcessRestarts()
    /// Whether the window is minimised, maximised or neither, as the native window last reported, while it's attached.
    private var displayState = WindowDisplayState.normal
    /// Shows the window's file, print and modal dialogs, one at a time.
    let dialogs = DialogPresenter()
    /// The identifiers of the items of the window's menu bar, while it's attached.
    let menuIdentities = MenuItemIdentities()
    /// The native window and webview, while the window is attached.
    private(set) var native: NativeWindow?
    /// The group whose web process the page shares, while the window is attached in one.
    var webProcessGroup: WebProcessGroup?
    /// The status item whose window this is, which shows it when its icon is clicked, or `nil` for an ordinary window.
    weak var statusItem: StatusItem?
    /// The bridge to the current page, when the page may talk to the backend.
    ///
    /// A bridge that is replaced or removed is closed, which cancels its questions.
    var bridge: Bridge? {
        didSet {
            if oldValue !== bridge {
                oldValue?.close()
            }
        }
    }

    /// Creates a window.
    ///
    /// The window does nothing until you attach it with ``Desktop/attach(_:)``. The page it shows isn't given here: a
    /// subclass overrides ``page``.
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
    ///   - title: The text shown in the title bar.
    ///   - size: The size of the content area, without the title bar, or `nil` to size the window to fit its page when
    /// the page first loads, as a best effort. A size outside the limits of `configuration` is clamped to them.
    ///   - position: Where the window appears when it's attached. The default, ``WindowPosition/cascade``, places it
    /// down and to the right of the last attached window, so windows don't appear on top of each other.
    ///   - configuration: The kind of window, described for each platform. The default is an ordinary window,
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

    /// Shows the window and makes it the key window.
    ///
    /// The window must be attached. By default, ``didLoad()`` calls this method when the page finishes loading, so you
    /// only need to call it if you change that, or to show a hidden window again. If the web engine's process that
    /// showed the page ended while the window was hidden, the page loads again.
    public func show() {
        guard let native else {
            programmingError("\(type(of: self)).show() was called on a window that is not attached")
            return
        }
        native.show()
        if reloadsWhenShown {
            reloadAfterContentProcessEnded()
        }
    }

    /// Makes the window active: brings it in front of the application's other windows and gives it the keyboard.
    ///
    /// ```swift
    /// override func mouseDidEnter() {
    ///     activate()
    /// }
    /// ```
    ///
    /// If the window is hidden or minimised, it's shown first. If another application is active, this method also asks
    /// the system to activate this one; unlike it, ``show()`` leaves the other application active. The system may
    /// refuse, usually when the user hasn't just interacted with this application, and the window then becomes active
    /// when the application does.
    ///
    /// On Linux, a desktop on Wayland gives the focus only with a token from a click or a key that the user pressed in
    /// the window that has it, and GNOME answers any other request, even between the application's own windows, by
    /// telling the user that the window is ready. So on Wayland, a window that is on the screen isn't activated: the
    /// request is refused quietly, as macOS refuses it, and the window becomes active when the user chooses it. A
    /// hidden or minimised window is still shown. On X11, a window on the screen is activated only while one of the
    /// application's windows has the focus.
    ///
    /// When the window starts receiving keyboard input, ``didGainFocus()`` is called. The window must be attached. As
    /// with ``show()``, if the web engine's process that showed the page ended while the window was hidden, the page
    /// loads again.
    public func activate() {
        guard let native else {
            programmingError("\(type(of: self)).activate() was called on a window that is not attached")
            return
        }
        native.activate()
        if reloadsWhenShown {
            reloadAfterContentProcessEnded()
        }
    }

    /// Asks for the user's attention, without activating the window.
    ///
    /// Use it when something happens in a window that the user isn't looking at, such as a long task that finished or a
    /// message that arrived:
    ///
    /// ```swift
    /// func exportDidFinish() {
    ///     status = "Exported"
    ///     requestAttention()
    /// }
    /// ```
    ///
    /// On macOS, the application's icon in the Dock bounces; on Windows, the window's button in the taskbar flashes, or
    /// the button of the window that owns it, since an owned window has none of its own. ``AttentionRequest`` says how
    /// insistently. GTK 4 has no way to ask, so on Linux nothing happens.
    ///
    /// The request ends when the user activates the application, on macOS, or the window, on Windows, or when you call
    /// ``cancelAttentionRequest()``, hide the window or close it. A new request replaces the window's last one.
    /// Nothing happens while the user is already in the application, on macOS, or in the window, on Windows, or while
    /// the window is hidden. A minimised window can ask.
    ///
    /// The window must be attached.
    ///
    /// - Parameter request: How insistently to ask. The default, ``AttentionRequest/informational``, asks once, for
    /// something that the user may want to know about.
    public func requestAttention(_ request: AttentionRequest = .informational) {
        guard let native else {
            programmingError("\(type(of: self)).requestAttention(_:) was called on a window that is not attached")
            return
        }
        guard native.isShown else {
            return
        }
        native.requestAttention(request)
    }

    /// Ends the window's request for the user's attention, if it hasn't ended yet.
    ///
    /// Use it when what the window asked for no longer needs the user, such as a call that was answered elsewhere. If
    /// the window has no request, or isn't attached, this method does nothing.
    public func cancelAttentionRequest() {
        native?.cancelAttentionRequest()
    }

    /// Hides the window without closing it.
    ///
    /// The window stays attached, keeps its page and state, and can be shown again with ``show()``. Its request for the
    /// user's attention, if any, ends. If the window isn't attached, this method does nothing.
    public func hide() {
        native?.cancelAttentionRequest()
        native?.hide()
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
    /// The window goes to the Dock on macOS, to the taskbar on Windows, and to wherever the desktop keeps minimised
    /// windows on Linux, where the desktop may refuse. When it's minimised, ``isMinimized`` becomes `true` and
    /// ``didMinimize()`` is called, a moment after this method returns.
    ///
    /// Nothing happens if the window is already minimised, if it's hidden, if it's a ``StatusItem``'s, or if its
    /// configuration takes away the button to minimise it, with ``WindowConfiguration/minimizable(_:)``; a window
    /// without a frame keeps it. The window must be attached.
    public func minimize() {
        guard let native else {
            programmingError("\(type(of: self)).minimize() was called on a window that is not attached")
            return
        }
        guard native.isShown, statusItem == nil else {
            return
        }
        native.minimize()
    }

    /// Maximises the window, so that it fills the screen's area that the menu bar, the Dock, the taskbar or the panels
    /// leave, as far as its largest size allows.
    ///
    /// A minimised window comes back maximised. When the window is maximised, ``isMaximized`` becomes `true` and
    /// ``didMaximize()`` is called, a moment after this method returns. ``restore()`` gives it back its earlier size
    /// and place.
    ///
    /// On macOS, the window is zoomed, as double-clicking its title bar does, and not put in full screen. It counts as
    /// maximised only if it then covers more than 90% of its screen's available area, which a window with a smaller
    /// largest size doesn't. On Linux, the desktop may refuse.
    ///
    /// Nothing happens if the window is already maximised, if it's hidden, if it's a ``StatusItem``'s, or if the user
    /// can't resize it, because of ``WindowConfiguration/resizable(_:)``. The window must be attached.
    public func maximize() {
        guard let native else {
            programmingError("\(type(of: self)).maximize() was called on a window that is not attached")
            return
        }
        guard native.isShown, statusItem == nil else {
            return
        }
        native.maximize()
    }

    /// Brings back a minimised window, or gives a maximised window back its earlier size and place.
    ///
    /// A minimised window comes back as it was before, maximised or not; the system may also make it the active window.
    /// A maximised window, or one in full screen, gets back the size and place it had before. Either way, when it's
    /// done, ``isMinimized`` or ``isMaximized`` becomes `false` and ``didRestore()`` is called, or
    /// ``didMaximize()`` for a window that comes back maximised, a moment after this method returns.
    ///
    /// On macOS, a window that counts as maximised because the user made it as large as the screen, without zooming it,
    /// has no earlier frame to go back to, and stays as it is. On Linux, the desktop may refuse.
    ///
    /// Nothing happens if the window is neither minimised nor maximised, if it's hidden, or if it's a ``StatusItem``'s.
    /// The window must be attached.
    public func restore() {
        guard let native else {
            programmingError("\(type(of: self)).restore() was called on a window that is not attached")
            return
        }
        guard native.isShown, statusItem == nil else {
            return
        }
        native.restore()
    }

    /// Closes the window without asking ``shouldClose()``.
    ///
    /// The native window and the webview are destroyed, ``didClose()`` is called, and ``Desktop`` releases the window.
    /// If this was the application's last window other than its tool windows, and
    /// ``Desktop/terminatesAfterLastWindowClosed`` is `true`, the application then asks to terminate. If the window
    /// isn't attached, this method does nothing.
    public func close() {
        Desktop.shared.detach(self)
    }

    // MARK: File dialogs

    /// Shows a system dialog in which the user chooses files or directories, and waits for the answer.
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
    /// The dialog belongs to the window, which doesn't receive the user's clicks and keys meanwhile: on macOS, it's a
    /// sheet. If the window is hidden or minimised, the dialog is shown on its own.
    ///
    /// A window shows one dialog at a time. If another is already shown, the new one is ignored, with a warning in the
    /// log. The dialog is dismissed if the window closes or if the task that waits for it is cancelled. In all these
    /// cases, the answer is the same as when the user cancels.
    ///
    /// The window must be attached. Presenting a dialog from a window that isn't attached is a programming error; in
    /// release builds, the answer is the same as when the user cancels. To show a dialog without a window, use
    /// ``Desktop/present(_:)``.
    ///
    /// - Parameter dialog: The dialog to show, such as ``FileDialog/openFile``.
    /// - Returns: The URL or URLs the user chose; `nil` or an empty array if the user cancelled.
    public func present<Answer>(_ dialog: FileDialog<Answer>) async -> Answer {
        guard let native else {
            programmingError("\(type(of: self)) can't present a file dialog: the window is not attached")
            return dialog.answer([])
        }
        let urls = await dialogs.present(dialog.request, on: native, owner: "\(type(of: self))")
        return dialog.answer(urls)
    }

    // MARK: Printing

    /// Shows the system's print dialog over the window, prints the dialog's document, and waits for the outcome.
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
    /// The document is prepared first: a ``PrintDocument/page(_:)`` is loaded by a hidden webview, and a PDF document
    /// is read. Then the dialog is shown, and it belongs to the window, which doesn't receive the user's clicks and
    /// keys meanwhile: on macOS, it's a sheet. With ``PrintDialog/showsDialog(_:)`` set to `false`, the document goes
    /// to the default printer without asking.
    ///
    /// The window shows one dialog at a time, whether it chooses files or prints. If another is already shown, the new
    /// one is ignored, with a warning in the log, and the outcome is ``PrintOutcome/cancelled``. So it is if the window
    /// closes, or if the task that waits is cancelled, which dismisses the dialog.
    ///
    /// The window must be attached and visible; a minimised window is restored first. Printing from a window that isn't
    /// is a programming error; in release builds, the outcome is ``PrintOutcome/cancelled``.
    ///
    /// - Parameter dialog: The dialog to show, such as `.print(.pdf(data))`.
    /// - Returns: Whether the document was printed, the user cancelled, or printing failed.
    @discardableResult
    public func present(_ dialog: PrintDialog) async -> PrintOutcome {
        guard let native, native.isShown else {
            let reason = isAttached ? "the window is hidden" : "the window is not attached"
            programmingError("\(type(of: self)) can't print: \(reason)")
            return .cancelled
        }
        return await dialogs.present(dialog, on: native, owner: self)
    }

    // MARK: Modal dialogs

    /// Shows a dialog that asks the user something over the window, waits for the user to choose a button, and runs its
    /// action.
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
    /// The dialog belongs to the window, which doesn't receive the user's clicks and keys meanwhile: on macOS, it's a
    /// sheet. When the user chooses a button, the dialog closes, and the dialog's ``ModalDialog/beforeAnyAction`` runs,
    /// then the button's action, with the texts of the dialog's fields; this method returns after both.
    ///
    /// A window shows one dialog at a time, whether it chooses files, prints or asks. If another is already shown, the
    /// new one is ignored, with a warning in the log. The dialog is dismissed if the window closes or if the task that
    /// waits for it is cancelled. In all these cases, the dialog's cancel action runs, if it has one (see
    /// ``ModalDialogAction/cancel(_:)``), and no action runs otherwise. The cancel action receives the texts the fields
    /// had when the dialog was dismissed, or their initial values if it wasn't shown.
    ///
    /// The window must be attached and visible; a minimised window is restored first. Presenting a dialog from a window
    /// that isn't is a programming error; in release builds, the cancel action runs, as if the dialog were dismissed.
    ///
    /// - Parameter dialog: The dialog to show, such as ``ModalDialog/acknowledgement(title:message:okButtonTitle:)``.
    public func present(_ dialog: ModalDialog) async {
        guard let native, native.isShown else {
            let reason = isAttached ? "the window is hidden" : "the window is not attached"
            programmingError("\(type(of: self)) can't present a modal dialog: \(reason)")
            await dialog.respond(to: .dismissed, cancelIndex: dialog.cancelIndex)
            return
        }
        await dialog.present(through: dialogs, on: native, owner: "\(type(of: self))")
    }

    // MARK: Page

    /// The page the window shows.
    ///
    /// Every subclass overrides this property to say which page it shows: a frontend bundled with the application, a
    /// cassette, a development server, a page generated in code, or a ``Page`` of its own. SwiftDuet reads it when the
    /// window is attached, and again each time ``updatePage()`` is called, so a page that depends on the window's state
    /// can change:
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
    /// SwiftDuet's own kinds of page are ``LocalPage``, for the directory of an index file, ``LiteralPage``, for a
    /// small page generated in code, ``ExternalPage``, for a development server, and ``WebSitePage``, for a page of
    /// another site, such as a service's login. The property is read on the main actor, so it should be quick and
    /// change nothing.
    ///
    /// The default implementation is a programming error, because a window without a page shows nothing; in release
    /// builds, it returns a small page that says which class doesn't override this property.
    open var page: any Page {
        programmingError("\(type(of: self)) doesn't override page, so it has no page to show")
        return Self.missingPage(of: "\(type(of: self))")
    }

    /// The page of a window whose class, named `className`, doesn't override ``page``: a diagnostic, in the system's
    /// light or dark appearance.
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

    /// Reads ``page`` again, and loads it if it's a different page.
    ///
    /// Call it after the state that ``page`` depends on changes. The new page is loaded only if it isn't equal to the
    /// one shown, so calling it when nothing changed costs nothing. The window's state is sent to the new page when the
    /// page's runtime starts. If the window isn't attached, this method does nothing: the page is read when it's
    /// attached. Calling it while ``page`` is being read is a programming error, and does nothing.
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
    /// The actions can capture `self`: SwiftDuet keeps them only while the window is attached.
    ///
    /// On macOS, a window's menu bar is the one at the top of the screen while the window is the main one; otherwise,
    /// it's the application's, ``DesktopDelegate/menuBar``. A panel, such as a ``WindowConfiguration/tool`` window,
    /// never becomes the main window, so its menu bar is never shown. On Windows, the menu bar is shown in the window,
    /// below its title bar, which grows to keep the content area's size. A window without a frame doesn't show it, but
    /// its shortcuts still work. A window without a menu bar of its own may show the application's, if it was attached
    /// when no other window was.
    ///
    /// The default implementation returns `nil`.
    open var menuBar: MenuBar? {
        nil
    }

    /// Reads ``menuBar`` again, and changes the menus to match it.
    ///
    /// Call it after the state that the menus show changes. Only what changed is redrawn, so calling it when nothing
    /// did costs little. If the window isn't attached, this method does nothing: the menu bar is read when it's
    /// attached. Calling it while ``menuBar`` is being read is a programming error, and does nothing.
    public func updateMenuBar() {
        guard !isReadingMenuBar else {
            programmingError("\(type(of: self)).updateMenuBar() was called while its menuBar was being read")
            return
        }
        guard let native else {
            return
        }
        native.setMenuBar(resolvedMenuBar())
    }

    // MARK: Shape

    /// Returns the shape of the window for a size of its content area.
    ///
    /// Override this method to give a window without a frame a shape other than a rectangle, such as rounded corners:
    /// what lies outside the shape isn't drawn, and clicks there reach what is behind the window. The window is cut to
    /// the shape, page and all, so the page keeps its opaque background, and no transparency, nor any of Apple's
    /// private APIs, is needed.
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
    /// SwiftDuet calls this method when the window is attached, each time the size of its content area changes, while
    /// the user resizes it too, and after ``invalidateShape()``. So the shape can depend on the size, such as a path
    /// drawn to fit it, and follows the window as it's resized. The method is called often, on the main actor, so it
    /// should be quick and change nothing. A shape equal to the last one costs nothing.
    ///
    /// A window that the user can resize keeps the clicks in a narrow margin along its rectangle, 4 points wide and 8
    /// at the corners, even outside the shape: AppKit resizes a window by the edges and corners of its rectangle, which
    /// large rounded corners leave out. The page doesn't receive them.
    ///
    /// In full screen, the window is a rectangle, as macOS's own windows are, and this method isn't called. Only a
    /// window without a frame, ``WindowConfiguration/frameless(_:)``, that isn't a ``StatusItem``'s can have another
    /// shape: for any other window, a shape other than ``WindowShape/rectangle`` is a programming error, and the window
    /// stays as it is. So is a shape that can't be drawn, such as a negative corner radius.
    ///
    /// Shapes are drawn on macOS. On Windows and Linux, windows stay rectangular for now, and this method isn't called.
    ///
    /// The default implementation returns ``WindowShape/rectangle``.
    ///
    /// - Parameter size: The size of the content area, in points.
    /// - Returns: The window's shape at that size.
    open func shape(for size: Size) -> WindowShape {
        .rectangle
    }

    /// Asks for the window's shape again, with ``shape(for:)``.
    ///
    /// Call it after the state that the shape depends on changes, other than the window's size, which SwiftDuet follows
    /// by itself:
    ///
    /// ```swift
    /// @Invocable func setRounded(_ isRounded: Bool) {
    ///     self.isRounded = isRounded
    ///     invalidateShape()
    /// }
    /// ```
    ///
    /// If the window isn't attached, this method does nothing: the shape is asked for when it's attached. Calling it
    /// while ``shape(for:)`` is being called is a programming error, and does nothing.
    public func invalidateShape() {
        guard !isReadingShape else {
            programmingError("\(type(of: self)).invalidateShape() was called while its shape was being read")
            return
        }
        native?.updateShape()
    }

    // MARK: Extension points

    /// Tells the window that its native window and webview have been created.
    ///
    /// When this method is called, the page has started loading, but the window isn't visible yet. The default
    /// implementation does nothing.
    open func didAttach() {
    }

    /// Tells the window that its page has finished loading.
    ///
    /// The default implementation shows the window with ``show()``, so the user never sees a blank page. Override this
    /// method to show the window at another time, or to keep it hidden; call `super.didLoad()` to keep showing it.
    ///
    /// This method is called again each time the page reloads, so, by default, a hidden window is shown again when its
    /// page reloads. A ``StatusItem``'s window isn't: it's shown when the item's icon is clicked.
    open func didLoad() {
        if statusItem == nil {
            show()
        }
    }

    /// Tells the window that the size of its content area has changed.
    ///
    /// The default implementation does nothing.
    ///
    /// - Parameter size: The new size of the content area, without the title bar.
    open func didResize(to size: Size) {
    }

    /// Tells the window that its position has changed.
    ///
    /// The default implementation does nothing.
    ///
    /// - Parameter position: The new position of the window's top-left corner, measured from the top-left corner of the
    /// main screen.
    open func didMove(to position: Point) {
    }

    /// Tells the window that it was minimised.
    ///
    /// ``isMinimized`` is already `true`. The default implementation does nothing.
    open func didMinimize() {
    }

    /// Tells the window that it became maximised.
    ///
    /// On macOS, a window counts as maximised when it's in full screen, or when its area is greater than 90% of the
    /// available area of its screen, excluding the menu bar and the Dock. The rule is evaluated when a resize ends and
    /// when the window moves to another screen, and this method is called only when the state changes. ``isMaximized``
    /// is already `true`. The default implementation does nothing.
    open func didMaximize() {
    }

    /// Tells the window that it's no longer minimised or maximised.
    ///
    /// ``isMinimized`` and ``isMaximized`` are already `false`. The default implementation does nothing.
    open func didRestore() {
    }

    /// Tells the window that it started receiving keyboard input.
    ///
    /// The default implementation does nothing.
    open func didGainFocus() {
    }

    /// Tells the window that it stopped receiving keyboard input.
    ///
    /// The default implementation does nothing.
    open func didLoseFocus() {
    }

    /// Tells the window that the mouse entered its content area, where the page is.
    ///
    /// This method is called even if the window, or the application, isn't active, when the page may not receive mouse
    /// events. The title bar isn't part of the content area.
    ///
    /// If the mouse enters with a button pressed, this method is called when the button is released. If the window
    /// appears under the mouse, it's called when the mouse moves. The default implementation does nothing.
    ///
    /// To make the window active when the mouse enters it, call ``activate()``.
    open func mouseDidEnter() {
    }

    /// Tells the window that the mouse left its content area, where the page is.
    ///
    /// This method is called only after ``mouseDidEnter()``, and also when the window disappears from under the mouse
    /// because it's hidden, minimised or completely covered. It isn't called when the window closes; see
    /// ``didClose()``. The default implementation does nothing.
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

    /// Registers the state and methods exposed to JavaScript.
    ///
    /// Overridden by the code that ``Exposed(_:)`` generates. Don't call or override this method yourself.
    ///
    /// - Parameter registry: The table to add to. Each override calls the superclass's first.
    open class func __swiftDuetRegister(_ registry: inout __SwiftDuetRegistry) {
    }

    /// Sends the new value of a ``Tell(_:emit:)`` property to the page.
    ///
    /// Called by the code that ``Tell(_:emit:)`` generates. Don't call this method yourself.
    ///
    /// - Parameters:
    ///   - name: The property's name in JavaScript.
    ///   - property: The property's name in Swift, for error messages.
    ///   - value: The property's new value.
    public final func __swiftDuetTell(_ name: String, property: String, _ value: some Encodable) {
        bridge?.tell(name: name, property: property, value: value)
    }

    /// Asks the page a question and waits for its answer.
    ///
    /// Called by the code that ``Ask(_:arguments:timeout:)`` generates. Don't call this method yourself.
    ///
    /// If the page hasn't started yet, the question waits for it, within the time limit. Asking a window that isn't
    /// attached, or whose page couldn't be loaded, is a programming error.
    ///
    /// - Parameters:
    ///   - name: The name the page's handler is registered under.
    ///   - arguments: The arguments passed to the handler. They must encode as a JSON object.
    ///   - type: The type of the answer. It can be left out when it can be inferred from the context.
    ///   - timeout: The longest time to wait for the answer, in seconds, or `nil` to wait without limit.
    /// - Returns: The page's answer, decoded as `Answer`.
    /// - Throws: An ``AskError`` when there's no usable answer.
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

    /// Asks the page a question and waits for its answer, with a time limit given as a `Duration`.
    ///
    /// Called by the code that ``Ask(_:arguments:timeout:)-(_,_,Duration)`` generates. Don't call this method yourself.
    /// It's ``__swiftDuetAsk(_:_:as:timeout:)-(_,_,_,TimeInterval?)``, with the time limit in seconds.
    ///
    /// - Parameters:
    ///   - name: The name the page's handler is registered under.
    ///   - arguments: The arguments passed to the handler. They must encode as a JSON object.
    ///   - type: The type of the answer. It can be left out when it can be inferred from the context.
    ///   - timeout: The longest time to wait for the answer.
    /// - Returns: The page's answer, decoded as `Answer`.
    /// - Throws: An ``AskError`` when there's no usable answer.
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

    /// The native window of another attached window of the window's group, whose web process the page shares, or `nil`
    /// if the window isn't in a group or is the only one of its group that is attached.
    private var webProcessPeer: NativeWindow? {
        guard let group = webProcessGroup else {
            return nil
        }
        return Desktop.shared.windows.first { $0 !== self && $0.webProcessGroup === group && $0.isAttached }?.native
    }

    /// Creates the native window and webview, gives the webview its opacity, loads the page, and calls ``didAttach()``.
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
        native.setWebViewOpacity(webViewOpacity)
        native.updateShape()
        load(readPage(), in: native)
        didAttach()
    }

    /// Where the window's top-left corner goes when it's attached. A cascade becomes a point, or the centre for the
    /// first window, so that fitting the page later keeps it.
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

    /// Where the top-left corner of `native` goes at `position`, or `nil` for a position beside a window that isn't
    /// attached. A cascade is centred: it's worked out once, when the window is attached.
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

    /// Dismisses the file dialog, keeps the native window's size and position, then destroys the native window and the
    /// bridge.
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
        reportedShapeProblem = nil
        menuIdentities.reset()
    }

    /// The native window reported that the window was minimised, maximised or restored: notes it, then calls
    /// ``didMinimize()``, ``didMaximize()`` or ``didRestore()``.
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

    /// The webview shows a page at another address, or none: calls ``didChangeLocation(to:)`` if it changed.
    ///
    /// An address that reaches the callback of the window's ``WebSitePage`` is left out: WebKit shows the address of a
    /// page that it was told to load before the navigation is decided, and goes back when it's cancelled.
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

    /// A navigation of the window's ``WebSitePage`` reached the page's callback, and was cancelled.
    func callbackReached(_ url: URL) {
        guard native != nil else {
            return
        }
        didReachCallback(url)
    }

    /// The web engine's process that showed the page ended, as it does when it crashes or when the system takes its
    /// memory back, and left the window blank.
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

    /// Loads the page again after the process that showed it ended, unless it was loaded again too often lately.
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

    /// Reads ``page``, noting meanwhile that it's being read.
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

    /// Reads ``menuBar`` and resolves it for this platform, or `nil` if the window has none.
    private func resolvedMenuBar() -> ResolvedMenuBar? {
        isReadingMenuBar = true
        let bar = menuBar
        isReadingMenuBar = false
        return bar.map { ResolvedMenuBar($0, identities: menuIdentities, owner: "\(type(of: self))") }
    }

    /// The page finished loading: sizes the window to fit it the first time, if needed, then calls ``didLoad()``.
    ///
    /// The window is fitted only once a measurement arrives: one that arrives after the window was closed, or another
    /// page loaded, is dropped, and the next load measures again; a size set meanwhile wins over the page's.
    func pageDidLoad() {
        isLoadingPage = false
        guard fitsPageOnFirstLoad, let native else {
            didLoad()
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
            didLoad()
        }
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

    /// The user pressed a file input of the page, an `<input type="file">`: asks for the files, or the directories.
    ///
    /// - Returns: The URLs the user chose; none if the user cancelled, if a dialog is already shown, or if the window
    /// closed meanwhile.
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

    /// Returns `size` kept within the limits of the ``configuration`` on this platform.
    private func clamped(_ size: Size) -> Size {
        Self.clamp(size, minimum: configuration.platformMinimumSize, maximum: configuration.platformMaximumSize)
    }

    /// Returns `size` kept within `minimum` and `maximum`; where they conflict, `minimum` wins.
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
