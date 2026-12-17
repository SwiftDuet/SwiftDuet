// MARK: - StatusItem

/// An icon of the application's in the menu bar on macOS, or in the notification area of the taskbar on Windows, or in
/// the panel on Linux, with a menu, a window, or both.
///
/// Subclass `StatusItem` and override its properties, built from the application's state, as a window builds its menu
/// bar: ``icon``, ``toolTip``, ``menu`` and ``window``. ``Desktop`` shows the item from when it's attached, with
/// ``Desktop/attach(_:)-(StatusItem)``, until it's detached, and reads the properties again each time ``update()`` is
/// called:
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
/// A click on the icon opens its menu. An item with a window shows the window instead, under the icon, and a secondary
/// click, or a click with Control, opens the menu, if it has one, or else shows the window too. An item with neither
/// only informs, by its icon and its tool tip, and clicks do nothing.
///
/// A status item doesn't keep the application running: an application that has one and no windows usually sets
/// ``Desktop/terminatesAfterLastWindowClosed`` to `false`, and on macOS ``Desktop/showsDockIcon`` too.
///
/// On Windows, a new icon is in the window of the icons that don't fit in the notification area until the user moves it
/// beside the others. The menu's shortcuts are shown, but only its mnemonics work while it's open.
///
/// On Linux, the item is shown by the desktop's panel, which must support StatusNotifierItems, as those of KDE, Xfce,
/// Cinnamon, MATE and most of Wayland's compositors do; GNOME's does only with the AppIndicator extension. The panel
/// draws the menu itself, and some don't show its shortcuts. ``isAvailable`` says whether the session has such a panel;
/// if it hasn't, the item is kept as if it were shown.
@MainActor
open class StatusItem {
    /// The platform's status item, while the item is attached.
    private(set) var native: NativeStatusItem?
    /// The identifiers of the items of the menu.
    private let menuIdentities = MenuItemIdentities()
    /// Whether the properties are being read, so that updating meanwhile is caught.
    private var isReading = false
    /// Whether the missing icon was reported, so that it's reported once until there's one.
    private var hasReportedMissingIcon = false
    /// The window that a click shows, as ``window`` gave it last, while the item is attached.
    private(set) var shownWindow: Window?
    /// How many times the properties were read to be shown, so that a reading that another overtook isn't shown.
    private var readings = 0

    /// Creates a status item, which isn't shown until it's attached.
    public init() {
    }

    /// A Boolean value that indicates whether the item is attached, and so shown.
    public var isAttached: Bool {
        native != nil
    }

    /// A Boolean value that indicates whether the desktop shows status items.
    ///
    /// It's always `true` on macOS and Windows. On Linux, it's `true` when the session has a panel that shows
    /// StatusNotifierItems, which a `StatusNotifierWatcher` on D-Bus says: KDE's, Xfce's, Cinnamon's, MATE's and those
    /// of most of Wayland's compositors, or GNOME's with the AppIndicator extension. An application whose only window
    /// is a status item's can check it before attaching one, and open an ordinary window instead:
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
    /// The answer can change while the application runs, as when the user enables the extension; an item attached
    /// meanwhile appears when the panel does. On Linux, reading it asks D-Bus, and waits for the answer for a second at
    /// most.
    public static var isAvailable: Bool {
        NativeStatusItem.isAvailable
    }

    /// The icon, with an image for each platform.
    ///
    /// Override this property to give the item its icon, which can change with the application's state; call
    /// ``update()`` after it does. An icon without an image for the platform the application runs on is a programming
    /// error, reported once until it has one; in release builds, the item takes no room until it has one.
    ///
    /// The default implementation returns an icon without images.
    open var icon: StatusItemIcon {
        .init()
    }

    /// The text shown when the pointer rests on the icon, or `nil` for none.
    ///
    /// It's also the icon's label for accessibility, which screen readers read, so give one that names what the icon
    /// shows, such as "Syncing is paused".
    ///
    /// The default implementation returns `nil`.
    open var toolTip: String? {
        nil
    }

    /// The menu that a click on the icon opens, or `nil` for none.
    ///
    /// Override this property to give the item a menu, built from the application's state, and call ``update()`` after
    /// the state that the menu shows changes. The menu's title isn't shown, so build it with
    /// ``Menu/init(items:)``. The actions can capture `self`: SwiftDuet keeps them only while the item is attached.
    /// Shortcuts are shown beside the items, and work while the menu is open.
    ///
    /// The default implementation returns `nil`.
    open var menu: Menu? {
        nil
    }

    /// The window that a click on the icon shows and hides, or `nil` for none.
    ///
    /// Override this property to show a page when the icon is clicked, with a ``Window`` that the item keeps:
    ///
    /// ```swift
    /// lazy var panel = QuickPanel()
    ///
    /// override var window: Window? {
    ///     panel
    /// }
    /// ```
    ///
    /// The window is an ordinary `Window`, with its page and its bridge, but the application doesn't attach it:
    /// SwiftDuet attaches it with the item, hidden, so that its page is ready, and shows it under the icon when the
    /// icon is clicked, until the user clicks elsewhere or the icon again. Its ``Window/didLoad()`` doesn't show it.
    /// ``Window/show()`` and ``Window/hide()`` show and hide it from code too. If it's closed, the next click attaches
    /// it again. It doesn't count for ``Desktop/terminatesAfterLastWindowClosed``. When the item is detached, or gives
    /// another window, the window is closed.
    ///
    /// On macOS, it's shown in a popover, with an arrow that points at the icon: its size is the popover's, and its
    /// title, its position and the settings of its configuration, other than its webview's, are ignored. On Windows,
    /// it's shown without a frame beside the icon, between the icon and the rest of the screen, above the other windows
    /// and without a button in the taskbar, as the notification area's own windows are, and hidden when it loses the
    /// focus; its title, its position and the settings of its configuration, other than its webview's, are ignored
    /// there too. On Linux, it's shown without a frame where the desktop chooses, since GTK 4 can't place windows, and
    /// hidden when it loses the focus; its position and the settings of its configuration, other than its webview's,
    /// are ignored.
    ///
    /// Giving a window that the application has attached is a programming error; the item then behaves as if it had
    /// none.
    ///
    /// The default implementation returns `nil`.
    open var window: Window? {
        nil
    }

    /// Reads ``icon``, ``toolTip``, ``menu`` and ``window`` again, and changes the item to match them.
    ///
    /// Call it after the state that they show changes. Only what changed is redrawn, so calling it when nothing did
    /// costs little. If the item isn't attached, this method does nothing: the properties are read when it's attached.
    /// Calling it while they're being read is a programming error, and does nothing.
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

    /// Creates the platform's status item, and shows the item.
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

    /// Removes the platform's status item, and closes its window.
    func detachNative() {
        native?.remove()
        native = nil
        menuIdentities.reset()
        hasReportedMissingIcon = false
        adopt(nil)
    }

    /// The user clicked the icon of an item with a window: shows the window, attaching it if it was closed, or hides
    /// it.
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

    /// Reads the properties and resolves them for the platform.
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

/// A status item's properties, as the platform shows them.
struct ResolvedStatusItem: Sendable {
    /// The icon, from which the platform takes its own.
    let icon: StatusItemIcon
    /// The text shown when the pointer rests on the icon, and its label for accessibility.
    let toolTip: String?
    /// The menu, resolved as a menu bar whose menus are its items, or `nil` for none.
    let menu: ResolvedMenuBar?
    /// Whether a click shows a window, so that the menu opens with a secondary click.
    let hasWindow: Bool
}
