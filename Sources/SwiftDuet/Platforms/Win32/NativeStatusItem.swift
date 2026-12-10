import Foundation
import WindowsLayer

// MARK: - NativeStatusItem

/// The icon of a ``StatusItem`` in the notification area of the taskbar, with its menu.
///
/// The layer opens the menu itself, on the windows' thread, so that it opens at once: without a window, with either
/// button; with one, with the secondary button, or with either if there's no menu. A click that shows the window comes
/// here, and the window, which ``NativeWindow`` shows without a frame beside the icon, hides when it loses the focus.
/// The icon comes back by itself after Explorer restarts.
@MainActor
final class NativeStatusItem {
    /// The status item this native item belongs to.
    private weak var owner: StatusItem?
    /// The layer's item, or `nil` if it couldn't be created or was removed.
    fileprivate var layerItem: OpaquePointer?
    /// The settings whose images the icon shows.
    private var shownIcon = Win32StatusItemIcon()
    /// The tool tip given last.
    private var shownToolTip: String?
    /// The menu's items given last.
    private var shownMenu: [ResolvedMenuItem] = []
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

    /// Changes the icon, the tool tip, the menu and what a click does to match the status item's, giving the layer only
    /// what changed.
    func update(_ item: ResolvedStatusItem) {
        menu = item.menu
        guard let layerItem else {
            return
        }
        if item.icon.win32 != shownIcon {
            shownIcon = item.icon.win32
            // The layer copies the images before it returns.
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
            // The layer copies the items and their texts before it returns.
            withExtendedLifetime(memory) {
                items.withUnsafeBufferPointer { WLStatusItemSetMenu(layerItem, $0.baseAddress, $0.count) }
            }
        }
        if item.hasWindow != shownHasWindow {
            shownHasWindow = item.hasWindow
            WLStatusItemSetHasWindow(layerItem, item.hasWindow)
        }
    }

    /// Removes the item from the notification area. Afterwards, it does nothing.
    func remove() {
        if let layerItem {
            self.layerItem = nil
            WLStatusItemDestroy(layerItem)
        }
    }

    /// Moves a window of the layer's, the item's, beside the icon, between the icon and the rest of the screen, within
    /// the area that the taskbar leaves; or, if the system doesn't say where the icon is, beside the pointer.
    func place(_ window: OpaquePointer) {
        if let layerItem {
            WLStatusItemPlaceWindow(layerItem, window)
        }
    }

    /// The window hid because it lost the focus.
    ///
    /// A click on the icon while the window is shown takes the focus from it as the button goes down, before the click,
    /// which would then show it again; so, if the pointer is over the icon, the next click is ignored, unless it comes
    /// after the time a click takes.
    func windowDidHideOnLosingFocus() {
        if let layerItem, WLStatusItemContainsPointer(layerItem) {
            ignoresClicksUntil = .now + .seconds(1)
        }
    }

    /// Does what the user asked with the icon or its menu.
    fileprivate func receive(_ event: WLStatusItemEvent) {
        switch event.kind {
        case .clicked:
            if let until = ignoresClicksUntil {
                ignoresClicksUntil = nil
                if ContinuousClock.now < until {
                    return
                }
            }
            owner?.toggleWindow()
        case .menuItemChosen:
            menuItemChosen(event.item)
        case .destroyed:
            break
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

    /// The layer's form of an image of the icon, with what it points to kept in `memory`.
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

/// What the events of a layer's status item pass through, which lives as long as that item.
private final class StatusItemContext: @unchecked Sendable {
    /// The native item the events are of.
    @MainActor weak var item: NativeStatusItem?
}

/// Receives the events of the layer's status items, on the windows' thread, and passes them on to their native items.
private func receiveStatusItemEvent(_ context: UnsafeMutableRawPointer, _ event: UnsafePointer<WLStatusItemEvent>) {
    let event = event.pointee
    let reference = Unmanaged<StatusItemContext>.fromOpaque(context)
    if event.kind == .destroyed {
        reference.release()
        return
    }
    let context = reference.takeUnretainedValue()
    onMainActor {
        // It may have been removed meanwhile.
        if let item = context.item, item.layerItem != nil {
            item.receive(event)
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
