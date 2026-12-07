import Foundation

// MARK: - NativeStatusItem

/// The icon of a ``StatusItem`` in the panel of a Linux desktop, with its menu.
///
/// The item is a ``GTKStatusItem`` on GTK's thread, a StatusNotifierItem that the panel draws, with its menu. This
/// object gives it what changed, and turns its events, which arrive a moment after they happen, into the owner's. The
/// panel opens the menu itself: with any click when there's no window, and with the secondary click when there's one,
/// while the primary click shows or hides the window, which ``NativeWindow`` shows without a frame, and hides when it
/// loses the focus.
@MainActor
final class NativeStatusItem {
    /// How long after a window hid because it lost the focus a click that would show it again is ignored: a click on
    /// the icon takes the focus from the window before the panel reports it.
    private static let clickAfterHiding: Duration = .milliseconds(500)

    /// The status item this native item belongs to.
    private weak var owner: StatusItem?
    /// The item on GTK's thread, or `nil` if it couldn't be created.
    let statusItem: GTKStatusItem?
    /// Passes on the item's events.
    private let events = EventRelay<GTKStatusItem.Event>()
    /// What the item shows, as it was given last.
    private var shownContent = GTKStatusItem.Content()
    /// The status item's menu, as it was given last.
    private var menu: ResolvedMenuBar?
    /// When the window hid last because it lost the focus, or `nil`.
    private var windowHidAt: ContinuousClock.Instant?

    /// Whether the session has a panel that shows status items: a `StatusNotifierWatcher` on D-Bus with a host.
    static var isAvailable: Bool {
        GTKThread.sync {
            GTKStatusItem.isAvailable
        }
    }

    /// Creates the item on GTK's thread, without an icon until it's updated.
    ///
    /// - Parameter owner: The status item.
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

    /// Changes the icon, the tool tip, the menu and what a click does to match the status item's, giving GTK's thread
    /// only what changed.
    func update(_ item: ResolvedStatusItem) {
        menu = item.menu
        let content = GTKStatusItem.Content(
            themeName: item.icon.gtk.themeName,
            png: item.icon.gtk.png,
            toolTip: item.toolTip,
            menu: item.menu.map { $0.menus.map { GTKMenuItem($0, canClose: false) } },
            hasWindow: item.hasWindow
        )
        guard let statusItem, content != shownContent else {
            return
        }
        shownContent = content
        GTKThread.post {
            statusItem.update(content)
        }
    }

    /// Takes the item from the panel.
    func remove() {
        events.handle = nil
        guard let statusItem else {
            return
        }
        GTKThread.post {
            statusItem.remove()
        }
    }

    /// The window hid because it lost the focus, which a click on the icon may have taken.
    func windowDidHideOnLosingFocus() {
        windowHidAt = .now
    }

    /// Does what the user asked with the icon or its menu.
    private func receive(_ event: GTKStatusItem.Event) {
        switch event {
        case .activated, .contextMenuRequested:
            // The panel asks for the menu only when there's none, so both clicks show the window, if there's one.
            guard let owner, owner.shownWindow != nil else {
                return
            }
            if let hidAt = windowHidAt {
                windowHidAt = nil
                if ContinuousClock.now - hidAt < Self.clickAfterHiding {
                    return
                }
            }
            owner.toggleWindow()
        case let .menuItemChosen(id):
            menuItemChosen(id)
        }
    }

    /// Does what an item of the menu does. An item that is no longer there does nothing.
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
            // The others act on a window or its page, and a status item's menu has neither.
            break
        }
    }
}

// MARK: - StatusItemIcon + GTK

extension StatusItemIcon {
    /// Whether the icon has an image for Linux: a name in the icon theme, or a PNG image.
    var platformHasImage: Bool {
        gtk.themeName != nil || gtk.png != nil
    }
}
