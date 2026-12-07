import Foundation
import WindowsLayerBindings

// MARK: - NativeStatusItem

/// The icon of a ``StatusItem`` in the notification area of the taskbar, with its menu.
///
/// The layer opens the menu itself, on the windows' thread, so that it opens at once: without a window, with either
/// button; with one, with the secondary button. A click that shows the window comes here, and the window, which
/// ``NativeWindow`` shows without a frame beside the icon, hides when it loses the focus.
@MainActor
final class NativeStatusItem {
    /// The status item this native item belongs to.
    private weak var owner: StatusItem?
    /// The item in the notification area, or `nil` if it couldn't be created.
    private let statusItem: Win32StatusItem?
    /// The settings whose images the icon shows.
    private var shownIcon = Win32StatusItemIcon()
    /// The tool tip given last.
    private var shownToolTip: String?
    /// The menu's items given last.
    private var shownMenu: [Win32Window.MenuItem] = []
    /// Whether a click showed the window, as given last.
    private var shownHasWindow = false
    /// The status item's menu, as it was given last.
    private var menu: ResolvedMenuBar?
    /// Until when a click on the icon is ignored, because the window hid as the click began, or `nil`.
    private var ignoresClicksUntil: ContinuousClock.Instant?

    /// Whether the system shows status items: Windows always does.
    static var isAvailable: Bool {
        true
    }

    /// Creates the item in the notification area, hidden until it has an icon.
    ///
    /// - Parameter owner: The status item.
    init(owner: StatusItem) {
        self.owner = owner
        do {
            statusItem = try Win32StatusItem { [weak owner] event in
                owner?.native?.receive(event)
            }
        }
        catch {
            SDLogger.swiftDuet.warning("\(type(of: owner)) isn't shown: the notification area refused it: \(error)")
            statusItem = nil
        }
    }

    /// Changes the icon, the tool tip, the menu and what a click does to match the status item's, giving the layer only
    /// what changed.
    func update(_ item: ResolvedStatusItem) {
        menu = item.menu
        guard let statusItem else {
            return
        }
        if item.icon.win32 != shownIcon {
            shownIcon = item.icon.win32
            statusItem.setIcon(
                shownIcon.image.map(Self.image),
                light: shownIcon.lightImage.map(Self.image),
                dark: shownIcon.darkImage.map(Self.image)
            )
        }
        if item.toolTip != shownToolTip {
            shownToolTip = item.toolTip
            statusItem.setToolTip(item.toolTip)
        }
        let items = item.menu?.menus.map { Win32Window.MenuItem($0, canClose: false) } ?? []
        if items != shownMenu {
            shownMenu = items
            statusItem.setMenu(items)
        }
        if item.hasWindow != shownHasWindow {
            shownHasWindow = item.hasWindow
            statusItem.setHasWindow(item.hasWindow)
        }
    }

    /// Removes the item from the notification area.
    func remove() {
        statusItem?.close()
    }

    /// Moves the item's window beside the icon.
    func place(_ window: Win32Window) {
        statusItem?.place(window)
    }

    /// The window hid because it lost the focus.
    ///
    /// A click on the icon while the window is shown takes the focus from it as the button goes down, before the click,
    /// which would then show it again; so, if the pointer is over the icon, the next click is ignored, unless it comes
    /// after the time a click takes.
    func windowDidHideOnLosingFocus() {
        if statusItem?.containsPointer == true {
            ignoresClicksUntil = .now + .seconds(1)
        }
    }

    /// Does what the user asked with the icon or its menu.
    private func receive(_ event: Win32StatusItem.Event) {
        switch event {
        case .clicked:
            if let until = ignoresClicksUntil {
                ignoresClicksUntil = nil
                if ContinuousClock.now < until {
                    return
                }
            }
            owner?.toggleWindow()
        case let .menuItemChosen(id):
            menuItemChosen(id)
        }
    }

    /// Does what an item of the menu does. An item that is no longer there does nothing.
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
            // The others act on a window or its page, and a status item's menu has neither.
            break
        }
    }

    /// The layer's form of an image.
    private static func image(_ image: Win32StatusItemIcon.Image) -> Win32StatusItem.Image {
        switch image {
        case let .ico(url): .ico(path: url.windowsPath)
        case let .png(data): .png(data)
        }
    }
}

// MARK: - StatusItemIcon + Win32

extension StatusItemIcon {
    /// Whether the icon has an image for Windows.
    var platformHasImage: Bool {
        win32.image != nil || win32.lightImage != nil || win32.darkImage != nil
    }
}
