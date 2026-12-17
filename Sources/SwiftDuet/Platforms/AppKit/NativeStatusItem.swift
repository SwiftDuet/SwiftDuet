import AppKit

// MARK: - NativeStatusItem

/// The `NSStatusItem` of a ``StatusItem``, in the system's menu bar, with its menu.
///
/// The menu is an `NSMenu` that a ``MenuBarRenderer`` changes in place, as it does the menu bar's, so a menu that is
/// open isn't replaced. Without a window, it's the item's menu, which AppKit opens when the icon is clicked. With one,
/// the button's action shows and hides the window, which ``NativeWindow`` shows in a popover, and opens the menu on a
/// secondary click or a click with Control.
@MainActor
final class NativeStatusItem: NSObject {
    /// The status item this native item belongs to.
    private weak var owner: StatusItem?
    /// The item in the system's menu bar.
    let statusItem: NSStatusItem
    /// The item's menu, whose items are the status item's menu's.
    private let menuBar = MenuBarRenderer()
    /// The status item's class name, for messages.
    private let ownerName: String
    /// The settings whose image the button shows.
    private var shownIcon = AppKitStatusItemIcon()
    /// The status item's properties, as they were given last.
    private var item: ResolvedStatusItem?
    /// When the window's popover last closed, in the time of the system's events.
    private var windowClosedAt: TimeInterval = -.infinity

    /// Whether the system shows status items: macOS always does.
    static var isAvailable: Bool {
        true
    }

    /// Creates the item in the system's menu bar, hidden until it has an icon.
    ///
    /// - Parameter owner: The status item.
    init(owner: StatusItem) {
        self.owner = owner
        ownerName = "\(type(of: owner))"
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.isVisible = false
        super.init()
        statusItem.button?.target = self
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
    }

    /// The button in the menu bar, under which the window's popover appears.
    var button: NSStatusBarButton? {
        statusItem.button
    }

    /// Changes the icon, the tool tip, the menu and what a click does to match the status item's.
    ///
    /// The image is made again only when the icon changes. The item is hidden while it has no image.
    func update(_ item: ResolvedStatusItem) {
        self.item = item
        guard let button = statusItem.button else {
            return
        }
        if item.icon.appKit != shownIcon {
            shownIcon = item.icon.appKit
            button.image = Self.image(shownIcon, ownerName: ownerName)
        }
        button.image?.accessibilityDescription = item.toolTip
        button.toolTip = item.toolTip
        statusItem.isVisible = button.image != nil
        menuBar.update(item.menu)
        // With a window, the button's action decides; an item's menu would open on every click.
        statusItem.menu = item.menu == nil || item.hasWindow ? nil : menuBar.menu
        button.action = item.hasWindow ? #selector(click(_:)) : nil
    }

    /// The window's popover closed.
    ///
    /// A click on the icon while the popover is shown closes it as the mouse goes down, before the button's action,
    /// which would then show it again; the time tells that click apart.
    func windowDidClose() {
        windowClosedAt = NSApp.currentEvent?.timestamp ?? ProcessInfo.processInfo.systemUptime
        button?.highlight(false)
    }

    /// Shows or hides the window, or opens the menu for a secondary click or one with Control.
    @objc(clickStatusItem:)
    private func click(_ sender: Any?) {
        guard let event = NSApp.currentEvent, let item else {
            return
        }
        let isSecondary = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
        if isSecondary, item.menu != nil {
            // The item's menu, only for this click, opens as it would on its own, highlighting the icon.
            statusItem.menu = menuBar.menu
            button?.performClick(nil)
            // The chosen action may have updated the item: without a window now, the menu stays, as update(_:) left it.
            if self.item?.hasWindow == true {
                statusItem.menu = nil
            }
            return
        }
        guard event.timestamp > windowClosedAt else {
            return
        }
        owner?.toggleWindow()
    }

    /// Removes the item from the system's menu bar.
    func remove() {
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    /// The image of an icon, or `nil` if it has none or, after a programming error, if macOS can't make one.
    ///
    /// An icon with different images for a light and a dark menu bar is drawn by a handler, which draws the one for the
    /// appearance it's drawn in, so that the image follows the menu bar's appearance without being made again.
    static func image(_ icon: AppKitStatusItemIcon, ownerName: String) -> NSImage? {
        guard let any = icon.image ?? icon.lightImage ?? icon.darkImage else {
            return nil
        }
        let light = icon.lightImage ?? icon.image ?? any
        let dark = icon.darkImage ?? icon.image ?? any
        guard let lightImage = Self.image(light, scale: icon.scale, ownerName: ownerName) else {
            return nil
        }
        let image: NSImage
        if light == dark {
            image = lightImage
        }
        else {
            guard let darkImage = Self.image(dark, scale: icon.scale, ownerName: ownerName) else {
                return nil
            }
            image = NSImage(size: lightImage.size, flipped: false) { rectangle in
                let isDark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                (isDark ? darkImage : lightImage).draw(in: rectangle)
                return true
            }
        }
        image.isTemplate = icon.isTemplate
        return image
    }

    /// The image from one source, or `nil`, after a programming error, if macOS can't make one.
    private static func image(_ source: AppKitStatusItemIcon.Image, scale: Double, ownerName: String) -> NSImage? {
        switch source {
        case let .sfSymbol(name):
            guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
                programmingError("\(ownerName) has the icon '\(name)', which isn't a symbol of SF Symbols")
                return nil
            }
            return symbol
        case let .png(data):
            guard scale.isFinite, scale > 0 else {
                programmingError("\(ownerName) has an icon whose scale, \(scale), isn't a finite number greater than 0")
                return nil
            }
            guard data.starts(with: [0x89, 0x50, 0x4E, 0x47]), let representation = NSBitmapImageRep(data: data) else {
                programmingError("\(ownerName) has an icon whose bytes aren't a PNG image")
                return nil
            }
            let size = NSSize(
                width: Double(representation.pixelsWide) / scale,
                height: Double(representation.pixelsHigh) / scale
            )
            representation.size = size
            let image = NSImage(size: size)
            image.addRepresentation(representation)
            return image
        }
    }
}

// MARK: - StatusItemIcon + AppKit

extension StatusItemIcon {
    /// Whether the icon has an image for macOS.
    var platformHasImage: Bool {
        appKit.image != nil || appKit.lightImage != nil || appKit.darkImage != nil
    }
}
