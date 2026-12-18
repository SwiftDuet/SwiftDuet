import Foundation
import WindowsLayer

// MARK: - NativeStatusItem

/// Windows notification-area (system tray) icon and context menu backing a ``StatusItem``.
///
/// The C layer presents the context menu directly on the windows thread so it appears without delay: either mouse
/// button opens the menu when there is no attached window; with a window, secondary clicks open the menu (or either
/// button toggles the window if there is no menu). Primary clicks toggle the frameless popup window positioned beside
/// the icon by ``NativeWindow``, which hides automatically on focus loss. The tray icon is automatically re-added if
/// Explorer restarts.
@MainActor
final class NativeStatusItem {
    /// Owning status item.
    private weak var owner: StatusItem?
    /// Underlying `WLStatusItem` pointer, or `nil` if creation failed or removed.
    fileprivate var layerItem: OpaquePointer?
    /// Last applied icon configuration.
    private var shownIcon = Win32StatusItemIcon()
    /// Last applied tooltip text.
    private var shownToolTip: String?
    /// Last applied menu items.
    private var shownMenu: [ResolvedMenuItem] = []
    /// Last applied `takesClicks` state.
    private var shownTakesClicks = false
    /// Most recent resolved menu bar, used to dispatch chosen item actions.
    private var menu: ResolvedMenuBar?
    /// Deadline until which icon clicks are suppressed after the popup window closed on focus loss.
    private var ignoresClicksUntil: ContinuousClock.Instant?

    /// Whether the platform supports status items (`true` on Windows).
    static var isAvailable: Bool {
        true
    }

    /// Creates the tray item (hidden until an icon image is set).
    ///
    /// - Parameter owner: Owning status item.
    init(owner: StatusItem) {
        self.owner = owner
        let context = StatusItemContext()
        let reference = Unmanaged.passRetained(context)
        var item: OpaquePointer?
        let result = WLStatusItemCreate(receiveStatusItemEvent, reference.toOpaque(), &item)
        guard result >= 0, let item else {
            reference.release()
            SDLogger.swiftDuet.warning(
                "\(type(of: owner)) isn't shown: the notification area refused it: \(WindowsError(result: result))"
            )
            return
        }
        layerItem = item
        context.item = self
    }

    isolated deinit {
        remove()
    }

    /// Synchronises changed icon, tooltip, menu, and window-toggle settings with the underlying `WLStatusItem`.
    func update(_ item: ResolvedStatusItem) {
        menu = item.menu
        guard let layerItem else {
            return
        }
        if item.icon.win32 != shownIcon {
            shownIcon = item.icon.win32
            // WindowsLayer copies the image buffers before returning.
            let memory = LayerMemory()
            var images = [shownIcon.image, shownIcon.lightImage, shownIcon.darkImage].map {
                Self.layerImage($0, memory: memory)
            }
            withExtendedLifetime(memory) {
                WLStatusItemSetIcon(layerItem, &images[0], &images[1], &images[2])
            }
        }
        if item.toolTip != shownToolTip {
            shownToolTip = item.toolTip
            if let toolTip = item.toolTip {
                toolTip.withUTF16Text { WLStatusItemSetToolTip(layerItem, $0) }
            }
            else {
                WLStatusItemSetToolTip(layerItem, nil)
            }
        }
        let menus = item.menu?.menus ?? []
        if menus != shownMenu {
            shownMenu = menus
            let memory = LayerMemory()
            let items = ResolvedMenuItem.layerItems(menus, canClose: false, memory: memory)
            // WindowsLayer copies the menu items and their strings before returning.
            withExtendedLifetime(memory) {
                items.withUnsafeBufferPointer { WLStatusItemSetMenu(layerItem, $0.baseAddress, $0.count) }
            }
        }
        if item.takesClicks != shownTakesClicks {
            shownTakesClicks = item.takesClicks
            WLStatusItemSetTakesClicks(layerItem, item.takesClicks)
        }
    }

    /// Removes the icon from the notification area and destroys the underlying `WLStatusItem`.
    func remove() {
        if let layerItem {
            self.layerItem = nil
            WLStatusItemDestroy(layerItem)
        }
    }

    /// Positions `window` (`WLWindow`) adjacent to the tray icon within the monitor's work area (or near the cursor if
    /// the icon bounds are unavailable).
    func place(_ window: OpaquePointer) {
        if let layerItem {
            WLStatusItemPlaceWindow(layerItem, window)
        }
    }

    /// Suppresses an immediate re-open click when the popup window hides because the user clicked the tray icon.
    ///
    /// Clicking the tray icon while the popup is open steals focus on mouse-down (hiding the window) just before the
    /// click event arrives; ignoring clicks briefly while the cursor is over the icon avoids toggling it straight back
    /// open.
    func windowDidHideOnLosingFocus() {
        if let layerItem, WLStatusItemContainsPointer(layerItem) {
            ignoresClicksUntil = .now + .seconds(1)
        }
    }

    /// Dispatches a `WLStatusItemEvent` from the windows thread.
    fileprivate func receive(_ event: WLStatusItemEvent) {
        switch event.kind {
        case .clicked:
            if let until = ignoresClicksUntil {
                ignoresClicksUntil = nil
                if ContinuousClock.now < until {
                    return
                }
            }
            owner?.didClick()
        case .menuItemChosen:
            menuItemChosen(event.item)
        case .destroyed:
            break
        }
    }

    /// Executes the action for menu item `id` if it is still present and enabled.
    private func menuItemChosen(_ id: UInt16) {
        guard let menu, let item = menu.item(id), item.isEnabled else {
            return
        }
        switch item.kind {
        case .action:
            menu.performAction(of: id)
        case .standard(.quit):
            Desktop.shared.terminate()
        case .standard, .submenu, .separator:
            // Standard window/page commands do not apply to a status item's standalone menu.
            break
        }
    }

    /// Converts a `Win32StatusItemIcon.Image` into a `WLIconImage` backed by `memory`.
    private static func layerImage(_ image: Win32StatusItemIcon.Image?, memory: LayerMemory) -> WLIconImage {
        switch image {
        case nil:
            WLIconImage(kind: .none, path: nil, png: nil, pngLength: 0)
        case let .ico(url):
            WLIconImage(kind: .icoFile, path: memory.text(url.windowsPath), png: nil, pngLength: 0)
        case let .png(data):
            WLIconImage(kind: .PNG, path: nil, png: memory.bytes(data), pngLength: data.count)
        }
    }
}

// MARK: - StatusItemContext

/// Retained callback context linking a `WLStatusItem` to its ``NativeStatusItem``.
private final class StatusItemContext: @unchecked Sendable {
    /// Native status item receiving events.
    @MainActor weak var item: NativeStatusItem?
}

/// C callback invoked on the windows thread to forward status item events to the main actor.
private func receiveStatusItemEvent(_ context: UnsafeMutableRawPointer, _ event: UnsafePointer<WLStatusItemEvent>) {
    let event = event.pointee
    let reference = Unmanaged<StatusItemContext>.fromOpaque(context)
    if event.kind == .destroyed {
        reference.release()
        return
    }
    let context = reference.takeUnretainedValue()
    onMainActor {
        // Ignore events arriving after `remove()` cleared `layerItem`.
        if let item = context.item, item.layerItem != nil {
            item.receive(event)
        }
    }
}

// MARK: - StatusItemIcon + Win32

extension StatusItemIcon {
    /// Whether this icon provides at least one image variant for Windows.
    var platformHasImage: Bool {
        win32.image != nil || win32.lightImage != nil || win32.darkImage != nil
    }
}
