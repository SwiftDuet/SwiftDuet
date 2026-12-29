import AppKit

// MARK: - NativeStatusItem

/// macOS menu bar ``StatusItem`` backed by `NSStatusItem` and its menu.
///
/// The menu is rendered by ``MenuBarRenderer`` so open menus update in place. When no window is attached, clicking the
/// icon opens the menu directly via AppKit; when a window is attached, primary clicks toggle the ``NativeWindow``
/// popover while secondary or Control clicks open the menu.
@MainActor
final class NativeStatusItem: NSObject {
    /// Owning status item.
    private weak var owner: StatusItem?
    /// Backing AppKit status item in the system menu bar.
    let statusItem: NSStatusItem
    /// Renderer maintaining the status item's `NSMenu` in place.
    private let menuBar = MenuBarRenderer()
    /// Type name of the owning status item, used in error messages.
    private let ownerName: String
    /// Last applied icon configuration.
    private var shownIcon = AppKitStatusItemIcon()
    /// Most recent resolved status item state.
    private var item: ResolvedStatusItem?
    /// Timestamp when the status item's window popover last closed.
    private var windowClosedAt: TimeInterval = -.infinity

    /// Whether the system supports status items (always `true` on macOS).
    static var isAvailable: Bool {
        true
    }

    /// Creates the status item in the system menu bar, remaining hidden until given an icon.
    ///
    /// - Parameter owner: The owning status item.
    init(owner: StatusItem) {
        // Before run(), nothing else may have created it, and AppKit needs it.
        _ = NSApplication.shared
        self.owner = owner
        ownerName = "\(type(of: owner))"
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.isVisible = false
        super.init()
        statusItem.button?.target = self
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
    }

    /// Status bar button anchoring the window popover.
    var button: NSStatusBarButton? {
        statusItem.button
    }

    /// Updates the status item's icon, tooltip, menu, and click behaviour; regenerates the image only if the icon
    /// configuration changed and hides the item when no image is set.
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
        // When the item takes clicks, route them through click(_:) instead of always opening the menu.
        statusItem.menu = item.menu == nil || item.takesClicks ? nil : menuBar.menu
        button.action = item.takesClicks ? #selector(click(_:)) : nil
    }

    /// Records that the popover closed so a mouse-down click on the icon does not immediately reopen it.
    func windowDidClose() {
        windowClosedAt = NSApp.currentEvent?.timestamp ?? ProcessInfo.processInfo.systemUptime
        button?.highlight(false)
    }

    /// Toggles the window on primary click, or opens the menu on secondary or Control-click.
    @objc(clickStatusItem:)
    private func click(_ sender: Any?) {
        guard let event = NSApp.currentEvent, let item else {
            return
        }
        let isSecondary = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
        if isSecondary, item.menu != nil {
            // Temporarily attach the menu for this click so AppKit opens and highlights it naturally.
            statusItem.menu = menuBar.menu
            button?.performClick(nil)
            // The chosen action may have updated the item: if it no longer takes clicks, the menu stays, as update(_:)
            // left it.
            if self.item?.takesClicks == true {
                statusItem.menu = nil
            }
            return
        }
        guard event.timestamp > windowClosedAt else {
            return
        }
        owner?.didClick()
    }

    /// Removes the status item from the system menu bar.
    func remove() {
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    /// Builds an `NSImage` from `icon`, returning `nil` if empty or invalid.
    ///
    /// Icons with separate light and dark variants use a dynamic drawing handler so appearance switches automatically
    /// without rebuilding the image.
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

    /// Decodes a single icon image source (SF Symbol or scaled PNG), logging a programming error if invalid.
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
            guard data.starts(with: Clipboard.pngSignature), let representation = NSBitmapImageRep(data: data) else {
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
    /// Whether this icon specifies an image for macOS.
    var platformHasImage: Bool {
        appKit.image != nil || appKit.lightImage != nil || appKit.darkImage != nil
    }
}
