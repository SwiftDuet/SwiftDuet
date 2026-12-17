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
/// When ``window`` is `nil`, clicking the icon opens ``menu`` (if provided). When ``window`` is non-nil, primary clicks
/// toggle the window and secondary/Control clicks open ``menu``.
///
/// Status items do not keep the application alive on exit; apps without regular windows typically set
/// ``Desktop/terminatesAfterLastWindowClosed`` (and ``Desktop/showsDockIcon`` on macOS) to `false`.
///
/// On Windows, new icons appear in the notification overflow flyout until pinned by the user, and only menu mnemonics
/// operate while open. On Linux, items require a StatusNotifierItem-compatible panel (KDE, Xfce, Cinnamon, MATE, most
/// Wayland compositors, or GNOME with the AppIndicator extension); some panels omit shortcut labels. Check
/// ``isAvailable`` before relying on a status item as the sole UI.
@MainActor
open class StatusItem {
    /// Platform status item wrapper while attached.
    private(set) var native: NativeStatusItem?
    /// Identifier allocator for status menu items.
    private let menuIdentities = MenuItemIdentities()
    /// Re-entrancy guard set while evaluating ``icon``, ``toolTip``, ``menu``, and ``window``.
    private var isReading = false
    /// Prevents repeating missing-icon programming error logs on every update until resolved.
    private var hasReportedMissingIcon = false
    /// Window currently managed by this status item while attached.
    private(set) var shownWindow: Window?
    /// How many times the properties were read to be shown, so that a reading that another overtook isn't shown.
    private var readings = 0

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

    /// Popup menu displayed when the icon is clicked (or secondary-clicked when ``window`` is also set), or `nil` for
    /// none.
    ///
    /// Build with ``Menu/init(items:)`` (menu titles are not shown), and call ``update()`` when menu state changes.
    /// Strong captures of `self` are retained only while attached. Defaults to `nil`.
    open var menu: Menu? {
        nil
    }

    /// Popover or flyout window toggled by primary clicks on the status icon, or `nil` for none.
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
    /// SwiftDuet attaches it automatically while hidden so its page preloads, suppresses ``Window/didLoad()`` showing,
    /// toggles it via clicks (as well as ``Window/show()`` / ``Window/hide()``), hides it on focus loss, reattaches it
    /// if closed, and excludes it from ``Desktop/terminatesAfterLastWindowClosed``. Detaching the status item or
    /// returning a different window detaches the old window.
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

    /// Re-evaluates ``icon``, ``toolTip``, ``menu``, and ``window`` and updates the status item incrementally.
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
    func toggleWindow() {
        guard let shownWindow else {
            return
        }
        if !shownWindow.isAttached {
            Desktop.shared.attach(shownWindow)
        }
        if shownWindow.isVisible {
            shownWindow.hide()
        }
        else {
            shownWindow.show()
        }
    }

    /// Makes a window the one that a click shows, attaching it, hidden, and closes the one before.
    ///
    /// The one before is no longer the item's before it's closed, since its ``Window/didClose()`` may update the item,
    /// which adopts the window that the item gives then, or detach it; either way, that call has the last word.
    private func adopt(_ window: Window?) {
        guard window !== shownWindow else {
            return
        }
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
        Desktop.shared.attach(window)
    }

    /// Reads status item properties and resolves them for the current platform.
    private func resolved() -> ResolvedStatusItem {
        isReading = true
        let icon = icon
        let toolTip = toolTip
        let menu = menu
        let window = window
        isReading = false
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
        }
        return .init(
            icon: icon,
            toolTip: toolTip,
            menu: menu.map { ResolvedMenuBar(items: $0, identities: menuIdentities, owner: "\(type(of: self))") },
            hasWindow: shownWindow != nil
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
    /// Whether clicking the icon toggles a window instead of opening the menu on primary click.
    let hasWindow: Bool
}
