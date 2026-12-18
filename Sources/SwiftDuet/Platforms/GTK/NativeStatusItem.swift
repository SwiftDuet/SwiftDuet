import Foundation

// MARK: - NativeStatusItem

/// Linux panel icon and menu backing a ``StatusItem``.
///
/// Wraps a ``GTKStatusItem`` on the GTK thread to expose a StatusNotifierItem and its D-Bus menu, forwarding diffs and
/// translating asynchronous item events back to the owner. When no window is attached, any click opens the panel menu;
/// when a window is attached, secondary clicks open the menu and primary clicks toggle the borderless ``NativeWindow``
/// (which hides on focus loss).
@MainActor
final class NativeStatusItem {
    /// Grace period after focus-loss hiding during which a click is ignored, because clicking the panel icon steals
    /// focus from the window before the panel notifies us.
    private static let clickAfterHiding: Duration = .milliseconds(500)

    /// Owning status item.
    private weak var owner: StatusItem?
    /// Underlying D-Bus status item on the GTK thread, or `nil` if creation failed.
    let statusItem: GTKStatusItem?
    /// Relays events from the GTK thread to the main actor.
    private let events = EventRelay<GTKStatusItem.Event>()
    /// Most recent content snapshot sent to the GTK thread.
    private var shownContent = GTKStatusItem.Content()
    /// Most recent resolved menu bar.
    private var menu: ResolvedMenuBar?
    /// Timestamp when the associated window last hid due to focus loss.
    private var windowHidAt: ContinuousClock.Instant?

    /// Whether a desktop panel supporting StatusNotifierItem (`StatusNotifierWatcher` with a registered host) is
    /// available on D-Bus.
    static var isAvailable: Bool {
        GTKThread.sync {
            GTKStatusItem.isAvailable
        }
    }

    /// Creates the status item on the GTK thread without an icon until updated.
    ///
    /// - Parameter owner: The owning status item.
    init(owner: StatusItem) {
        self.owner = owner
        let send = events.sink()
        statusItem = GTKThread.sync {
            GTKStatusItem(GTKStatusItem.Content(), send: send)
        }
        if statusItem == nil {
            SDLogger.swiftDuet.warning("\(type(of: owner)) isn't shown: the session has no D-Bus to show it on")
        }
        events.handle = { [weak self] event in
            self?.receive(event)
        }
    }

    /// Pushes changed icon, tooltip, menu, and click-mode updates to the GTK thread.
    func update(_ item: ResolvedStatusItem) {
        menu = item.menu
        let content = GTKStatusItem.Content(
            themeName: item.icon.gtk.themeName,
            png: item.icon.gtk.png,
            toolTip: item.toolTip,
            menu: item.menu.map { $0.menus.map { GTKMenuItem($0, canClose: false) } },
            takesClicks: item.takesClicks
        )
        guard let statusItem, content != shownContent else {
            return
        }
        shownContent = content
        GTKThread.post {
            statusItem.update(content)
        }
    }

    /// Removes the status item from the desktop panel.
    func remove() {
        events.handle = nil
        guard let statusItem else {
            return
        }
        GTKThread.post {
            statusItem.remove()
        }
    }

    /// Records that the associated window hid due to losing focus (which may have been caused by clicking this icon).
    func windowDidHideOnLosingFocus() {
        windowHidAt = .now
    }

    /// Dispatches a panel or menu interaction event to the owning status item.
    private func receive(_ event: GTKStatusItem.Event) {
        switch event {
        case .activated, .contextMenuRequested:
            // Panels only send ContextMenu when no D-Bus menu is present; when the item takes clicks, both click types
            // call didClick().
            guard let owner, shownContent.takesClicks else {
                return
            }
            if let hidAt = windowHidAt {
                windowHidAt = nil
                if ContinuousClock.now - hidAt < Self.clickAfterHiding {
                    return
                }
            }
            owner.didClick()
        case let .menuItemChosen(id):
            menuItemChosen(id)
        }
    }

    /// Executes the chosen menu item, ignoring stale IDs if the menu has since updated.
    private func menuItemChosen(_ id: MenuItemID) {
        guard let menu, let item = menu.item(id), item.isEnabled else {
            return
        }
        switch item.kind {
        case .action:
            menu.performAction(of: id)
        case .standard(.quit):
            Desktop.shared.terminate()
        case .standard, .submenu, .separator:
            // Remaining standard commands target a window or page, neither of which applies to a status item menu.
            break
        }
    }
}

// MARK: - StatusItemIcon + GTK

extension StatusItemIcon {
    /// Whether this icon specifies a Linux image (an icon theme name or PNG data).
    var platformHasImage: Bool {
        gtk.themeName != nil || gtk.png != nil
    }
}
