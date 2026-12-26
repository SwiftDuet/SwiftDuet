// MARK: - StatusItem

/// System tray/menu-bar status item (macOS menu bar, Windows taskbar notification area, or Linux desktop panel) with an
/// optional menu and/or popover window.
///
/// Subclass `StatusItem`, override ``icon``, ``toolTip``, ``menu``, and ``window``, attach with
/// ``Desktop/attach(_:)-(StatusItem)``, and call ``update()`` whenever state changes:
///
/// ```swift
/// final class SyncStatus: StatusItem {
///     var isPaused = false {
///         didSet { update() }
///     }
///
///     override var icon: StatusItemIcon {
///         .png(isPaused ? pausedPNG : syncingPNG)
///             .appleSFSymbol(isPaused ? "pause.circle" : "arrow.triangle.2.circlepath")
///     }
///
///     override var toolTip: String? {
///         isPaused ? "Syncing is paused" : "Syncing"
///     }
///
///     override var menu: Menu? {
///         Menu {
///             MenuItem(isPaused ? "&Resume Syncing" : "&Pause Syncing") { self.isPaused.toggle() }
///             MenuItem.separator
///             MenuItem.quit
///         }
///     }
/// }
///
/// Desktop.shared.attach(SyncStatus())
/// ```
///
/// Clicking the icon opens ``menu`` when the item has a menu and no ``window``, unless ``opensMenuOnClick`` is
/// `false`. Otherwise primary clicks call ``didClick()``, which toggles ``window`` by default, and secondary/Control
/// clicks open ``menu``, or call ``didClick()`` when there is no menu.
///
/// Status items do not keep the application alive on exit; apps without regular windows typically set
/// ``Desktop/terminatesAfterLastWindowClosed`` (and ``Desktop/showsDockIcon`` on macOS) to `false`.
///
/// On Windows, new icons appear in the notification overflow flyout until pinned by the user, and only menu mnemonics
/// operate while open. On Linux, items require a StatusNotifierItem-compatible panel (KDE, Xfce, Cinnamon, MATE, most
/// Wayland compositors, or GNOME with the AppIndicator extension); some panels omit shortcut labels. In a Flatpak, they
/// also require the sandbox to let the application talk to `org.kde.StatusNotifierWatcher`. Check ``isAvailable``
/// before relying on a status item as the sole UI.
@MainActor
open class StatusItem {
    /// Platform status item wrapper while attached.
    private(set) var native: NativeStatusItem?
    /// Identifier allocator for status menu items.
    private let menuIdentities = MenuItemIdentities()
    /// Re-entrancy guard set while evaluating the properties that ``update()`` reads.
    private var isReading = false
    /// Prevents repeating missing-icon programming error logs on every update until resolved.
    private var hasReportedMissingIcon = false
    /// Window currently managed by this status item while attached.
    private(set) var shownWindow: Window?
    /// How many times the properties were read to be shown, so that a reading that another overtook isn't shown.
    private var readings = 0
    /// The value of ``keepsWindowLoaded`` read last.
    private var keepsShownWindowLoaded = true
    /// The value of ``showsWindowBeforeLoading`` read last.
    private var showsShownWindowBeforeLoading = false
    /// The native window of the attachment that a click made to show the window once its page loads, so that a click
    /// for an attachment that was closed since doesn't show another.
    private weak var nativeToShowWhenLoaded: NativeWindow?

    /// Creates a detached status item (not shown until attached to ``Desktop``).
    public init() {
    }

    /// Whether the status item is currently attached and active.
    public var isAttached: Bool {
        native != nil
    }

    /// Whether the current desktop session can display status items.
    ///
    /// Always `true` on macOS and Windows. On Linux, queries D-Bus (blocking up to 1 second) for an active
    /// `StatusNotifierWatcher` with a registered host (KDE, Xfce, Cinnamon, MATE, most Wayland panels, or GNOME with
    /// AppIndicator):
    ///
    /// ```swift
    /// if StatusItem.isAvailable {
    ///     Desktop.shared.attach(QuickStatus())
    /// }
    /// else {
    ///     Desktop.shared.attach(QuickWindow())
    /// }
    /// ```
    ///
    /// Availability on Linux can change dynamically if the user enables/disables extensions; attached items appear as
    /// soon as a panel registers.
    public static var isAvailable: Bool {
        NativeStatusItem.isAvailable
    }

    /// Status item icon configured per platform.
    ///
    /// Override and call ``update()`` when state changes. Returning an icon with no image for the current platform logs
    /// a programming error once and hides the item in release builds. Defaults to an empty icon.
    open var icon: StatusItemIcon {
        .init()
    }

    /// Hover tooltip text and screen-reader accessibility label, or `nil` for none (defaults to `nil`).
    open var toolTip: String? {
        nil
    }

    /// Popup menu displayed when the icon is clicked (or secondary-clicked when ``window`` is also set, or
    /// ``opensMenuOnClick`` is `false`), or `nil` for none.
    ///
    /// Build with ``Menu/init(items:)`` (menu titles are not shown), and call ``update()`` when menu state changes.
    /// Strong captures of `self` are retained only while attached. Defaults to `nil`.
    open var menu: Menu? {
        nil
    }

    /// A Boolean value that indicates whether a click on the icon opens ``menu`` when the item has no ``window``.
    ///
    /// When `true`, the default, any click on the icon of an item with a menu and no window opens the menu. When
    /// `false`, the primary click calls ``didClick()`` instead, and the secondary or Control click opens the menu, as
    /// for an item with a window. SwiftDuet can't tell whether ``didClick()`` is overridden, and whether a click opens
    /// the menu is decided before the click (on Linux, the panel opens the menu itself), so an item with a menu and no
    /// window that overrides ``didClick()`` says so here:
    ///
    /// ```swift
    /// override var opensMenuOnClick: Bool {
    ///     false
    /// }
    /// ```
    ///
    /// Ignored when the item has a window, whose primary click always calls ``didClick()``, or has no menu. Read with
    /// the other properties when the item is attached and at every ``update()``.
    open var opensMenuOnClick: Bool {
        true
    }

    /// Popover or flyout window shown and hidden by primary clicks on the status icon, through ``didClick()``, or `nil`
    /// for none.
    ///
    /// Store the window lazily on the status item without attaching it manually to ``Desktop``:
    ///
    /// ```swift
    /// lazy var panel = QuickPanel()
    ///
    /// override var window: Window? {
    ///     panel
    /// }
    /// ```
    ///
    /// SwiftDuet attaches it automatically while hidden so its page preloads (or only when a click opens it, if
    /// ``keepsWindowLoaded`` is `false`), suppresses ``Window/didLoad()`` showing, toggles it via clicks (with the
    /// default implementation of ``didClick()``, as well as ``Window/show()`` / ``Window/hide()``), hides it on focus
    /// loss (closing it if it isn't kept loaded), reattaches it if closed, and excludes it from
    /// ``Desktop/terminatesAfterLastWindowClosed``. Detaching the status item or returning a different window detaches
    /// the old window.
    ///
    /// Platform presentation ignores window title, position, and non-webview configuration properties:
    /// - **macOS**: Displays inside an arrow popover anchored beneath the status icon using popover sizing.
    /// - **Windows**: Displays borderless near the notification area above other windows with no taskbar button.
    /// - **Linux**: Displays borderless where the desktop compositor places it.
    ///
    /// Returning an already-attached window logs a programming error and behaves as `nil`. Defaults to `nil`.
    open var window: Window? {
        nil
    }

    /// A Boolean value that indicates whether ``window`` stays attached, with its page loaded, while it's hidden.
    ///
    /// When `true`, the default, SwiftDuet attaches the window, hidden, as soon as the item is attached, so that its
    /// page is ready by the first click, and afterwards only hides it: the window opens at once and its page keeps its
    /// state, but the web process that shows the page runs for as long as the item is attached.
    ///
    /// When `false`, SwiftDuet attaches the window only when a click opens it, and closes it whenever it hides, on a
    /// click, when it loses the focus or with ``Window/hide()``. The webview is destroyed, and the web engine ends the
    /// process that showed the page, so that the application takes no memory for it while the window is hidden. The
    /// page loads again at every opening, without the state it had, while the `Window` and its properties stay. Each
    /// opening calls the window's ``Window/didAttach()`` and ``Window/didLoad()``, and each closing its
    /// ``Window/didClose()``. The window appears once its page has loaded, unless ``showsWindowBeforeLoading`` is
    /// `true`; a second click before then closes it unseen. While it's closed, a click is what opens it:
    /// ``Window/show()`` needs an attached window.
    ///
    /// ```swift
    /// final class ClockStatus: StatusItem {
    ///     lazy var panel = ClockPanel()
    ///
    ///     override var window: Window? {
    ///         panel
    ///     }
    ///
    ///     // Opened a few times a day: no web process the rest of the time.
    ///     override var keepsWindowLoaded: Bool {
    ///         false
    ///     }
    /// }
    /// ```
    ///
    /// Read with the other properties when the item is attached and at every ``update()``. Changing it to `false`
    /// closes the window if it's hidden, or else when it next hides; changing it to `true` attaches the window, hidden,
    /// if it isn't attached.
    open var keepsWindowLoaded: Bool {
        true
    }

    /// A Boolean value that indicates whether a click shows ``window`` at once, before its page has loaded, when the
    /// window isn't kept loaded.
    ///
    /// When ``keepsWindowLoaded`` is `false`, a click attaches the window and its page starts loading. When this
    /// property is `false`, the default, the window appears once the page has loaded: drawn, and at its size if it
    /// takes its size from the page, after the time that the page takes to load. When `true`, the window appears at
    /// the click, and the page draws itself in it as it loads; a window that takes its size from the page changes size
    /// once the page has loaded, the first time.
    ///
    /// ```swift
    /// override var showsWindowBeforeLoading: Bool {
    ///     true
    /// }
    /// ```
    ///
    /// Ignored while ``keepsWindowLoaded`` is `true`, since the page has then loaded before the click. Read with the
    /// other properties when the item is attached and at every ``update()``.
    open var showsWindowBeforeLoading: Bool {
        false
    }

    /// Tells the item that the user clicked its icon, with a click that doesn't open the menu.
    ///
    /// SwiftDuet calls this method for the primary click when the item has a ``window``, has no ``menu``, or has
    /// ``opensMenuOnClick`` set to `false`, and for the secondary or Control click too when it has no menu. The click
    /// that hides the window by taking its focus isn't passed on, so that the window doesn't open again at once.
    ///
    /// The default implementation shows ``window`` if it's hidden, attaching it first if it's closed, and hides it if
    /// it's shown; without a window, it does nothing. Override it to do something else, such as opening an ordinary
    /// window, with a frame, for a document, and call `super.didClick()` to toggle the window as well:
    ///
    /// ```swift
    /// final class NotesStatus: StatusItem {
    ///     lazy var document = DocumentWindow()
    ///
    ///     override var menu: Menu? {
    ///         Menu {
    ///             MenuItem.quit
    ///         }
    ///     }
    ///
    ///     // The menu opens with a secondary click.
    ///     override var opensMenuOnClick: Bool {
    ///         false
    ///     }
    ///
    ///     override func didClick() {
    ///         if document.isAttached {
    ///             document.activate()
    ///         }
    ///         else {
    ///             Desktop.shared.attach(document)
    ///         }
    ///     }
    /// }
    ///
    /// final class DocumentWindow: Window {
    ///     override func didLoad() {
    ///         activate()
    ///     }
    /// }
    /// ```
    ///
    /// The click doesn't activate the application, so that a click that opens nothing leaves the keyboard to the
    /// application in front. A window that this method opens should call ``Window/activate()`` once its page has
    /// loaded, as `DocumentWindow` does, rather than ``Window/show()``, which ``Window/didLoad()`` calls by default and
    /// which doesn't activate the application. On macOS 12 and 13, and on Linux with Wayland, the system may still
    /// refuse to bring it in front of the active application.
    open func didClick() {
        toggleWindow()
    }

    /// Re-evaluates ``icon``, ``toolTip``, ``menu``, ``opensMenuOnClick``, ``window``, ``keepsWindowLoaded``, and
    /// ``showsWindowBeforeLoading`` and updates the status item incrementally.
    ///
    /// Does nothing if detached; calling re-entrantly while reading properties logs a programming error and is ignored.
    public func update() {
        guard !isReading else {
            programmingError("\(type(of: self)).update() was called while its properties were being read")
            return
        }
        guard let native else {
            return
        }
        show(in: native)
    }

    /// Creates the platform status item wrapper and applies initial content.
    func attachNative() {
        let native = NativeStatusItem(owner: self)
        self.native = native
        show(in: native)
    }

    /// Reads the properties and shows them in `native`, unless reading them detached the item, or updated it again with
    /// newer ones: closing the window that the item gave before calls its ``Window/didClose()``.
    private func show(in native: NativeStatusItem) {
        readings += 1
        let reading = readings
        let resolved = resolved()
        guard self.native === native, readings == reading else {
            return
        }
        native.update(resolved)
    }

    /// Removes the status item from the desktop and detaches any owned window.
    func detachNative() {
        native?.remove()
        native = nil
        menuIdentities.reset()
        hasReportedMissingIcon = false
        adopt(nil)
    }

    /// Toggles visibility of ``shownWindow`` when the status icon is clicked, reattaching if previously closed.
    ///
    /// A window that isn't kept loaded and was closed is attached and, unless it's shown before loading, shown once its
    /// page has loaded; a click before then closes it again.
    func toggleWindow() {
        guard let shownWindow else {
            return
        }
        if let opening = nativeToShowWhenLoaded, opening === shownWindow.native {
            nativeToShowWhenLoaded = nil
            if !keepsShownWindowLoaded {
                Desktop.shared.detach(shownWindow)
            }
            return
        }
        if !shownWindow.isAttached {
            Desktop.shared.attach(shownWindow)
            if !keepsShownWindowLoaded, !showsShownWindowBeforeLoading {
                nativeToShowWhenLoaded = shownWindow.native
                return
            }
        }
        if shownWindow.isVisible {
            shownWindow.hide()
        }
        else {
            shownWindow.show()
        }
    }

    /// Tells the item that `window` hid: unless the item keeps its window loaded, the window closes, on the main
    /// actor's
    /// next turn, if it's still the same attachment and still hidden.
    ///
    /// Closing it later keeps the popover's delegate on macOS, and the focus handlers on Windows and Linux, from
    /// tearing
    /// down the window that calls them, and keeps a window that is shown again in the same turn.
    func windowDidHide(_ window: Window) {
        guard window === shownWindow, !keepsShownWindowLoaded, let hidden = window.native else {
            return
        }
        Task { [weak self] in
            guard let self, isAttached, window === shownWindow, !keepsShownWindowLoaded, window.native === hidden,
                  !window.isVisible else {
                return
            }
            Desktop.shared.detach(window)
        }
    }

    /// Tells the item that the page of `window` has loaded, so that the window shows if a click is waiting for it.
    func windowDidLoad(_ window: Window) {
        guard let opening = nativeToShowWhenLoaded, window === shownWindow, window.native === opening else {
            return
        }
        nativeToShowWhenLoaded = nil
        window.show()
    }

    /// Makes a window the one that a click shows, attaching it, hidden, if it's kept loaded, and closes the one before.
    ///
    /// The one before is no longer the item's before it's closed, since its ``Window/didClose()`` may update the item,
    /// which adopts the window that the item gives then, or detach it; either way, that call has the last word.
    private func adopt(_ window: Window?) {
        guard window !== shownWindow else {
            return
        }
        nativeToShowWhenLoaded = nil
        if let previous = shownWindow {
            shownWindow = nil
            // Detached while it's still the item's, so closing it doesn't terminate the application.
            Desktop.shared.detach(previous)
            if previous.statusItem === self, shownWindow !== previous {
                previous.statusItem = nil
            }
            guard native != nil, shownWindow == nil else {
                return
            }
        }
        guard let window else {
            return
        }
        // A window whose item is still this one is the one before, being closed, which its didClose() gave again.
        if window.isAttached || (window.statusItem != nil && window.statusItem !== self) {
            programmingError(
                "\(type(of: self)) gave the window \(type(of: window)), which is attached or another status item's"
            )
            return
        }
        window.statusItem = self
        shownWindow = window
        if keepsShownWindowLoaded {
            Desktop.shared.attach(window)
        }
    }

    /// Attaches the window, hidden, now that it's kept loaded, or closes it, if it's hidden, now that it isn't.
    private func windowLoadingDidChange() {
        guard let shownWindow else {
            return
        }
        if keepsShownWindowLoaded {
            if !shownWindow.isAttached {
                Desktop.shared.attach(shownWindow)
            }
        }
        else if shownWindow.isAttached, !shownWindow.isVisible {
            nativeToShowWhenLoaded = nil
            Desktop.shared.detach(shownWindow)
        }
    }

    /// Reads status item properties and resolves them for the current platform.
    ///
    /// The window loading properties are kept before the window is adopted, which attaches it or not by them; a change
    /// of ``keepsWindowLoaded`` is applied to the window afterwards, by the newest values if adopting it updated the
    /// item again.
    private func resolved() -> ResolvedStatusItem {
        isReading = true
        let icon = icon
        let toolTip = toolTip
        let menu = menu
        let opensMenuOnClick = opensMenuOnClick
        let window = window
        let keepsWindowLoaded = keepsWindowLoaded
        let showsWindowBeforeLoading = showsWindowBeforeLoading
        isReading = false
        let keptWindowLoaded = keepsShownWindowLoaded
        keepsShownWindowLoaded = keepsWindowLoaded
        showsShownWindowBeforeLoading = showsWindowBeforeLoading
        if !icon.platformHasImage {
            if !hasReportedMissingIcon {
                hasReportedMissingIcon = true
                programmingError("\(type(of: self)) has no icon for this platform")
            }
        }
        else {
            hasReportedMissingIcon = false
        }
        if native != nil {
            adopt(window)
            if keepsShownWindowLoaded != keptWindowLoaded {
                windowLoadingDidChange()
            }
        }
        return .init(
            icon: icon,
            toolTip: toolTip,
            menu: menu.map { ResolvedMenuBar(items: $0, identities: menuIdentities, owner: "\(type(of: self))") },
            takesClicks: shownWindow != nil || menu == nil || !opensMenuOnClick
        )
    }
}

// MARK: - ResolvedStatusItem

/// Resolved snapshot of a ``StatusItem`` passed to platform backends.
struct ResolvedStatusItem: Sendable {
    /// Icon specification.
    let icon: StatusItemIcon
    /// Tooltip and accessibility label text, or `nil`.
    let toolTip: String?
    /// Flattened popup menu, or `nil` when absent.
    let menu: ResolvedMenuBar?
    /// Whether the primary click, and the secondary click when there is no menu, call ``StatusItem/didClick()`` rather
    /// than open the menu.
    let takesClicks: Bool
}
